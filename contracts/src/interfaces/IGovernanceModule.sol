// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IGovernanceModule
/// @notice Collective decisions about a building. A configurable rule table says, per action, which consents
///         are needed and which authority may override a refusal. The contract does not resolve disputes:
///         it blocks the action until the consents exist or a recognised authority attests an override.
interface IGovernanceModule {
    enum Rule { NONE, WEIGHTED_MAJORITY, ALL_OWNERS }
    enum Vote { NONE, CONSENT, OBJECT }

    struct RuleConfig {
        Rule rule;
        uint16 thresholdBps;          // WEIGHTED_MAJORITY: consented shares must EXCEED this share (5000 = more than half)
        bytes32 overrideRole;         // role allowed to override a refusal (e.g. a court); 0 = no override possible
        bytes32 occupantConsentKind;  // attestation kind for occupant consent; 0 = not required
    }

    struct Proposal {
        uint256 buildingId;
        bytes32 action;
        bytes32 payloadHash;          // what exactly is proposed (e.g. hash of the plan), stored off-chain
        address proposer;
        uint64 createdAt;
        uint64 deadline;              // consents only before this time
        uint64 totalShares;           // snapshot at creation
        uint64 consentedShares;
        uint32 voterCount;
        uint32 consentCount;
        bool overridden;
        bool executed;
        RuleConfig rule;              // snapshot of the rule at creation
        uint64 expiresAt;             // an approval (or override) can only be carried out before this time
    }

    // ---- events ----
    event RuleSet(bytes32 indexed action, Rule rule, uint16 thresholdBps, bytes32 overrideRole, bytes32 occupantConsentKind);
    event Proposed(uint256 indexed proposalId, uint256 indexed buildingId, bytes32 indexed action,
                   address proposer, bytes32 payloadHash, uint64 deadline, uint32 voterCount);
    event Voted(uint256 indexed proposalId, uint256 indexed unitId, address indexed owner, Vote vote, uint32 share);
    event Overridden(uint256 indexed proposalId, address indexed authority, bytes32 evidenceHash);
    event Executed(uint256 indexed proposalId, address indexed executor);
    event ExecutionWindowSet(uint64 window);

    // ---- errors ----
    error UnknownAction(bytes32 action);
    error UnknownProposal(uint256 proposalId);
    error NotABuilding(uint256 tokenId);
    error BuildingNotActive(uint256 buildingId);
    error NotEligibleProposer(address account);
    error UnitNotInBuilding(uint256 unitId, uint256 buildingId);
    error DuplicateUnit(uint256 unitId);
    error IncompleteUnits(uint64 listedShares, uint64 totalShares);
    error NotVoter(uint256 proposalId, uint256 unitId);
    error NotOwnerOfUnit(uint256 unitId, address account);
    error VotingClosed(uint256 proposalId);
    error NoOverridePossible(uint256 proposalId);
    error NotOverrideAuthority(uint256 proposalId, address account);
    error NotApproved(uint256 proposalId);
    error AlreadyExecuted(uint256 proposalId);

    // ---- rule table (protocol governance) ----
    function setRule(bytes32 action, RuleConfig calldata config) external;
    function ruleOf(bytes32 action) external view returns (RuleConfig memory);

    // ---- proposals ----
    function propose(uint256 buildingId, bytes32 action, bytes32 payloadHash, uint256[] calldata unitIds,
                     uint64 votingPeriod) external returns (uint256 proposalId);
    function consent(uint256 proposalId, uint256 unitId) external;
    function object(uint256 proposalId, uint256 unitId) external;
    function overrideApprove(uint256 proposalId, bytes32 evidenceHash) external;
    function markExecuted(uint256 proposalId) external;

    // ---- views ----
    function getProposal(uint256 proposalId) external view returns (Proposal memory);
    function voteOf(uint256 proposalId, uint256 unitId) external view returns (Vote);
    function isApproved(uint256 proposalId) external view returns (bool);
    function occupantConsentHash(uint256 proposalId) external pure returns (bytes32);
}
