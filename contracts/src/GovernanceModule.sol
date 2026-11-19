// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IGovernanceModule} from "./interfaces/IGovernanceModule.sol";
import {IPropertyRegistry} from "./interfaces/IPropertyRegistry.sol";
import {IAttestationHub} from "./interfaces/IAttestationHub.sol";

/// @title GovernanceModule
/// @notice Collective decisions over a building, weighted by unit shares.
///         - Individual rights stay with the unit owner (e.g. selling one's unit needs no vote; see PropertyRegistry).
///         - Collective actions follow the rule table: weighted majority or all owners, optionally occupant consent.
///         - A refusal can only be overridden by the authority named in the rule (e.g. a court), via an attestation.
///         - Rules are configurable per jurisdiction; the defaults are illustrative, not legal advice.
contract GovernanceModule is AccessControl, IGovernanceModule {
    // actions (illustrative rule set)
    bytes32 public constant ACTION_START_DECONSTRUCTION = keccak256("START_DECONSTRUCTION");
    bytes32 public constant ACTION_SHARED_PARTS         = keccak256("SHARED_PARTS");
    bytes32 public constant ACTION_RENOVATE_OCCUPIED    = keccak256("RENOVATE_OCCUPIED");

    // roles
    bytes32 public constant LEGAL_AUTHORITY_ROLE = keccak256("LEGAL_AUTHORITY_ROLE");   // court, expropriation authority
    bytes32 public constant EXECUTOR_ROLE        = keccak256("EXECUTOR_ROLE");          // the PropertyRegistry

    bytes32 public constant KIND_OCCUPANT_CONSENT = keccak256("OCCUPANT_CONSENT");      // attested in the AttestationHub

    IPropertyRegistry public immutable registry;
    IAttestationHub public immutable hub;

    mapping(bytes32 => RuleConfig) private _rules;
    mapping(uint256 => Proposal) private _proposals;
    mapping(uint256 => mapping(uint256 => uint32)) private _share;    // proposal => voter token => share (snapshot)
    mapping(uint256 => mapping(uint256 => Vote)) private _votes;      // proposal => voter token => vote
    uint256 public proposalCount;
    /// @notice How long after the voting deadline (or after an override) an approval can still be carried out.
    uint64 public executionWindow = 180 days;

    constructor(address admin, IPropertyRegistry registry_, IAttestationHub hub_) {
        registry = registry_;
        hub = hub_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _setRule(ACTION_START_DECONSTRUCTION, RuleConfig(Rule.ALL_OWNERS, 0, LEGAL_AUTHORITY_ROLE, bytes32(0)));
        _setRule(ACTION_SHARED_PARTS,         RuleConfig(Rule.WEIGHTED_MAJORITY, 5000, bytes32(0), bytes32(0)));
        _setRule(ACTION_RENOVATE_OCCUPIED,    RuleConfig(Rule.WEIGHTED_MAJORITY, 5000, LEGAL_AUTHORITY_ROLE,
                                                         KIND_OCCUPANT_CONSENT));
    }

    // ------------------------------------------------------------------ rule table
    function setRule(bytes32 action, RuleConfig calldata config) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setRule(action, config);
    }

    function _setRule(bytes32 action, RuleConfig memory c) internal {
        _rules[action] = c;
        emit RuleSet(action, c.rule, c.thresholdBps, c.overrideRole, c.occupantConsentKind);
    }

    function ruleOf(bytes32 action) external view returns (RuleConfig memory) {
        return _rules[action];
    }

    /// @notice Applies to proposals created (and overrides given) from now on.
    function setExecutionWindow(uint64 window) external onlyRole(DEFAULT_ADMIN_ROLE) {
        executionWindow = window;
        emit ExecutionWindowSet(window);
    }

    // ------------------------------------------------------------------ proposals
    /// @param unitIds all units of the building (checked for completeness against the registry's total shares);
    ///        empty for a building without units, whose owner is then the single voter.
    function propose(uint256 buildingId, bytes32 action, bytes32 payloadHash, uint256[] calldata unitIds,
                     uint64 votingPeriod) external returns (uint256 id)
    {
        RuleConfig memory rule = _rules[action];
        if (rule.rule == Rule.NONE) revert UnknownAction(action);
        IPropertyRegistry.Property memory b = registry.propertyOf(buildingId);
        if (b.kind != IPropertyRegistry.Kind.BUILDING) revert NotABuilding(buildingId);
        if (b.status != IPropertyRegistry.Status.ACTIVE) revert BuildingNotActive(buildingId);

        id = ++proposalCount;
        Proposal storage p = _proposals[id];
        bool eligible = _owner(buildingId) == msg.sender;
        uint64 total;

        if (unitIds.length == 0) {                                    // single-owner building
            uint64 unitShares = registry.totalSharesOf(buildingId);
            if (unitShares != 0) revert IncompleteUnits(0, unitShares); // a split building must list its units
            _share[id][buildingId] = 1;
            total = 1;
        } else {
            for (uint256 i = 0; i < unitIds.length; i++) {
                uint256 u = unitIds[i];
                IPropertyRegistry.Property memory up = registry.propertyOf(u);
                if (up.kind != IPropertyRegistry.Kind.UNIT || up.parent != buildingId) revert UnitNotInBuilding(u, buildingId);
                if (_share[id][u] != 0) revert DuplicateUnit(u);
                _share[id][u] = up.share;
                total += up.share;
                if (!eligible && _owner(u) == msg.sender) eligible = true;
            }
            uint64 expected = registry.totalSharesOf(buildingId);
            if (total != expected) revert IncompleteUnits(total, expected);
        }
        if (!eligible) revert NotEligibleProposer(msg.sender);

        p.buildingId = buildingId;
        p.action = action;
        p.payloadHash = payloadHash;
        p.proposer = msg.sender;
        p.createdAt = uint64(block.timestamp);
        p.deadline = uint64(block.timestamp) + votingPeriod;
        p.expiresAt = p.deadline + executionWindow;
        p.totalShares = total;
        p.voterCount = unitIds.length == 0 ? 1 : uint32(unitIds.length);
        p.rule = rule;
        emit Proposed(id, buildingId, action, msg.sender, payloadHash, p.deadline, p.voterCount);
    }

    /// @notice Cast or change the vote of a unit (or, for a single-owner building, of the building).
    ///         The current owner of the unit votes; the unit's weight was fixed when the proposal was created.
    function consent(uint256 proposalId, uint256 unitId) external { _vote(proposalId, unitId, Vote.CONSENT); }
    function object(uint256 proposalId, uint256 unitId) external { _vote(proposalId, unitId, Vote.OBJECT); }

    function _vote(uint256 id, uint256 unitId, Vote v) internal {
        Proposal storage p = _existing(id);
        uint32 share = _share[id][unitId];
        if (share == 0) revert NotVoter(id, unitId);
        if (block.timestamp >= p.deadline || p.overridden || p.executed) revert VotingClosed(id);
        if (_owner(unitId) != msg.sender) revert NotOwnerOfUnit(unitId, msg.sender);

        Vote old = _votes[id][unitId];
        if (old == Vote.CONSENT && v != Vote.CONSENT) { p.consentedShares -= share; p.consentCount--; }
        if (old != Vote.CONSENT && v == Vote.CONSENT) { p.consentedShares += share; p.consentCount++; }
        _votes[id][unitId] = v;
        emit Voted(id, unitId, msg.sender, v, share);
    }

    /// @notice A recognised authority overrides missing consents, after an off-chain legal process.
    function overrideApprove(uint256 proposalId, bytes32 evidenceHash) external {
        Proposal storage p = _existing(proposalId);
        if (p.executed) revert AlreadyExecuted(proposalId);
        if (p.rule.overrideRole == bytes32(0)) revert NoOverridePossible(proposalId);
        if (!hasRole(p.rule.overrideRole, msg.sender)) revert NotOverrideAuthority(proposalId, msg.sender);
        p.overridden = true;
        p.expiresAt = uint64(block.timestamp) + executionWindow;       // the court's decision starts its own window
        emit Overridden(proposalId, msg.sender, evidenceHash);
    }

    /// @notice Called by the PropertyRegistry when it carries out the approved action; an approval is used once.
    function markExecuted(uint256 proposalId) external onlyRole(EXECUTOR_ROLE) {
        Proposal storage p = _existing(proposalId);
        if (p.executed) revert AlreadyExecuted(proposalId);
        if (!isApproved(proposalId)) revert NotApproved(proposalId);
        p.executed = true;
        emit Executed(proposalId, msg.sender);
    }

    // ------------------------------------------------------------------ views
    function isApproved(uint256 proposalId) public view returns (bool) {
        Proposal storage p = _proposals[proposalId];
        if (p.createdAt == 0 || p.executed) return false;
        if (block.timestamp >= p.expiresAt) return false;              // approvals do not stay usable for ever
        if (p.overridden) return true;

        bool ownersOk = p.rule.rule == Rule.ALL_OWNERS
            ? p.consentCount == p.voterCount
            : uint256(p.consentedShares) * 10_000 > uint256(p.totalShares) * p.rule.thresholdBps;
        if (!ownersOk) return false;

        if (p.rule.occupantConsentKind != bytes32(0)) {
            bytes32 uid = hub.currentOf(p.buildingId, p.rule.occupantConsentKind);
            if (!hub.isValid(uid)) return false;
            if (hub.getAttestation(uid).dataHash != occupantConsentHash(proposalId)) return false;
        }
        return true;
    }

    /// @notice What an occupant-consent attestation must contain to count for this proposal.
    function occupantConsentHash(uint256 proposalId) public pure returns (bytes32) {
        return keccak256(abi.encode("OCCUPANT_CONSENT", proposalId));
    }

    function getProposal(uint256 proposalId) external view returns (Proposal memory) {
        return _existing(proposalId);
    }

    function voteOf(uint256 proposalId, uint256 unitId) external view returns (Vote) {
        return _votes[proposalId][unitId];
    }

    // ------------------------------------------------------------------ internals
    function _existing(uint256 id) internal view returns (Proposal storage p) {
        p = _proposals[id];
        if (p.createdAt == 0) revert UnknownProposal(id);
    }

    function _owner(uint256 tokenId) internal view returns (address) {
        return IERC721(address(registry)).ownerOf(tokenId);
    }
}
