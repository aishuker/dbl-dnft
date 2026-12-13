// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IPropertyRegistry} from "./interfaces/IPropertyRegistry.sol";
import {IGovernanceModule} from "./interfaces/IGovernanceModule.sol";
import {IAttestationHub} from "./interfaces/IAttestationHub.sol";
import {IComposition} from "./interfaces/IComposition.sol";

/// @title PropertyRegistry
/// @notice Buildings and units as ERC-721 tokens, bound to BAG identifiers.
///         - Metadata pointer moved only by the AttestationHub (UPDATER_ROLE).
///         - Transfers only to the buyer of a notary escrow.
///         - Lifecycle: ACTIVE -> DECONSTRUCTION (governance approval + demolition permit)
///                             -> DEMOLISHED (no components left; confirmed by the registry oracle), then frozen.
///         - Units follow their building: when it is under deconstruction or demolished, so are they.
contract PropertyRegistry is ERC721, AccessControl, IERC4906, IPropertyRegistry {
    bytes32 public constant ORACLE_ROLE  = keccak256("ORACLE_ROLE");    // registry oracle: mints from BAG, confirms demolition
    bytes32 public constant UPDATER_ROLE = keccak256("UPDATER_ROLE");   // the AttestationHub: moves metadata pointers
    bytes32 public constant NOTARY_ROLE  = keccak256("NOTARY_ROLE");    // authorises sales

    bytes32 public constant ACTION_START_DECONSTRUCTION = keccak256("START_DECONSTRUCTION");
    bytes32 public constant KIND_DEMOLITION_PERMIT      = keccak256("DEMOLITION_PERMIT");

    mapping(uint256 => Property) private _props;
    mapping(uint256 => address) public pendingBuyer;                   // set while IN_ESCROW
    mapping(uint256 => uint64) private _totalShares;                    // building => sum of its units' shares

    IGovernanceModule public governance;                                // set once after deployment
    IAttestationHub public hub;
    IComposition public composition;

    constructor(address admin) ERC721("Building Logbook", "BLOG") {
        _grantRole(DEFAULT_ADMIN_ROLE, admin);                           // in deployment: a multisig
    }

    /// @notice Connects the other contracts (they need the registry's address first, so this is set afterwards).
    function setLinks(address governance_, address hub_, address composition_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (address(governance) != address(0)) revert LinksAlreadySet();
        if (governance_ == address(0) || hub_ == address(0) || composition_ == address(0)) revert ZeroAddress();
        governance = IGovernanceModule(governance_);
        hub = IAttestationHub(hub_);
        composition = IComposition(composition_);
        emit LinksSet(governance_, hub_, composition_);
    }

    // ------------------------------------------------------------------ identity
    function buildingId(string calldata bagPandId) public pure returns (uint256) {
        return uint256(keccak256(abi.encodePacked("BAG:pand:", bagPandId)));
    }

    function unitId(string calldata bagVboId) public pure returns (uint256) {
        return uint256(keccak256(abi.encodePacked("BAG:vbo:", bagVboId)));
    }

    // ------------------------------------------------------------------ minting
    function mintBuilding(address to, string calldata bagPandId, string calldata cid)
        external onlyRole(ORACLE_ROLE) returns (uint256 id)
    {
        id = buildingId(bagPandId);
        _props[id] = Property(Kind.BUILDING, Status.ACTIVE, 0, 0, cid);
        _safeMint(to, id);                       // reverts if this BAG pand was already minted
        emit BuildingMinted(id, bagPandId, to);
    }

    function mintUnit(address to, string calldata bagVboId, uint256 buildingId_, uint32 share, string calldata cid)
        external onlyRole(ORACLE_ROLE) returns (uint256 id)
    {
        if (_ownerOf(buildingId_) == address(0)) revert UnknownToken(buildingId_);
        if (_props[buildingId_].kind != Kind.BUILDING) revert NotABuilding(buildingId_);
        if (_props[buildingId_].status != Status.ACTIVE) revert WrongStatus(buildingId_, _props[buildingId_].status);
        if (share == 0) revert ZeroShare();      // a unit without a share could neither vote nor be checked at demolition
        id = unitId(bagVboId);
        _props[id] = Property(Kind.UNIT, Status.ACTIVE, buildingId_, share, cid);
        _totalShares[buildingId_] += share;      // lets governance check that a vote covers all units
        _safeMint(to, id);
        emit UnitMinted(id, buildingId_, bagVboId, share, to);
    }

    // ------------------------------------------------------------------ metadata
    /// @dev expectedCid makes concurrent updates fail instead of overwriting each other.
    function setMetadata(uint256 tokenId, string calldata newCid, string calldata expectedCid)
        external onlyRole(UPDATER_ROLE)
    {
        Property storage p = _existing(tokenId);
        Status s = _effectiveStatus(tokenId);
        if (s == Status.DEMOLISHED) revert WrongStatus(tokenId, s);
        _move(tokenId, p, newCid, expectedCid);
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        return string.concat("ipfs://", _existing(tokenId).cid);
    }

    // ------------------------------------------------------------------ sale
    function openEscrow(uint256 tokenId, address buyer, bytes32 deedHash) external onlyRole(NOTARY_ROLE) {
        _existing(tokenId);
        Status s = _effectiveStatus(tokenId);
        if (s != Status.ACTIVE) revert WrongStatus(tokenId, s);
        pendingBuyer[tokenId] = buyer;
        _setStatus(tokenId, Status.IN_ESCROW);
        emit EscrowOpened(tokenId, buyer, deedHash, msg.sender);
    }

    function cancelEscrow(uint256 tokenId) external onlyRole(NOTARY_ROLE) {
        Property storage p = _existing(tokenId);
        if (p.status != Status.IN_ESCROW) revert WrongStatus(tokenId, p.status);
        delete pendingBuyer[tokenId];
        _setStatus(tokenId, Status.ACTIVE);
        emit EscrowClosed(tokenId, false);
    }

    /// @dev Every transfer passes here. Mints are free; transfers only to the buyer of an open escrow,
    ///      and never once the (parent) building is under deconstruction or demolished.
    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        from = _ownerOf(tokenId);
        if (from != address(0)) {                                   // not a mint
            Property storage p = _props[tokenId];
            if (_effectiveStatus(tokenId) != Status.IN_ESCROW || to != pendingBuyer[tokenId]) {
                revert TransferNotAuthorised(tokenId, to);
            }
            delete pendingBuyer[tokenId];
            p.status = Status.ACTIVE;
            emit StatusChanged(tokenId, Status.IN_ESCROW, Status.ACTIVE);
            emit EscrowClosed(tokenId, true);
        }
        return super._update(to, tokenId, auth);
    }

    // ------------------------------------------------------------------ lifecycle
    /// @notice Building owner or the proposer starts deconstruction with an approved governance proposal
    ///         and a valid demolition permit. From now on: no sales, no new components; detaching is allowed.
    function startDeconstruction(uint256 buildingId_, uint256 proposalId) external {
        Property storage b = _existing(buildingId_);
        if (b.kind != Kind.BUILDING) revert NotABuilding(buildingId_);
        if (b.status != Status.ACTIVE) revert WrongStatus(buildingId_, b.status);
        if (address(governance) == address(0)) revert LinksNotSet();

        IGovernanceModule.Proposal memory prop = governance.getProposal(proposalId);
        if (prop.buildingId != buildingId_ || prop.action != ACTION_START_DECONSTRUCTION) {
            revert ProposalMismatch(proposalId, buildingId_);
        }
        if (msg.sender != _ownerOf(buildingId_) && msg.sender != prop.proposer) {
            revert NotOwnerOrProposer(buildingId_, msg.sender);
        }
        if (!hub.isCurrentValid(buildingId_, KIND_DEMOLITION_PERMIT)) revert MissingDemolitionPermit(buildingId_);

        _setStatus(buildingId_, Status.DECONSTRUCTION);
        governance.markExecuted(proposalId);                             // reverts unless approved; used once
        emit DeconstructionStarted(buildingId_, proposalId, msg.sender);
    }

    /// @notice The registry oracle confirms the demolition (e.g. BAG status "Pand gesloopt").
    /// @param unitIds all units of the building, in strictly ascending order (checked against total shares)
    /// @param finalCid last metadata version (e.g. with the reuse outcome); empty = keep the current one
    function demolish(uint256 buildingId_, uint256[] calldata unitIds, string calldata finalCid,
                      string calldata expectedCid) external onlyRole(ORACLE_ROLE)
    {
        Property storage b = _existing(buildingId_);
        if (b.kind != Kind.BUILDING) revert NotABuilding(buildingId_);
        if (b.status != Status.DECONSTRUCTION) revert WrongStatus(buildingId_, b.status);
        _requireEmpty(buildingId_);

        uint64 shares;
        uint256 previous;
        for (uint256 i = 0; i < unitIds.length; i++) {
            uint256 u = unitIds[i];
            if (u <= previous) revert UnitsNotSorted();                  // ascending order rules out duplicates
            previous = u;
            Property storage up = _existing(u);
            if (up.kind != Kind.UNIT || up.parent != buildingId_) revert UnitNotInBuilding(u, buildingId_);
            _requireEmpty(u);
            shares += up.share;
            _setStatus(u, Status.DEMOLISHED);                            // retired with the building
        }
        if (shares != _totalShares[buildingId_]) revert IncompleteUnits(shares, _totalShares[buildingId_]);

        if (bytes(finalCid).length != 0) _move(buildingId_, b, finalCid, expectedCid);
        _setStatus(buildingId_, Status.DEMOLISHED);                      // frozen: no transfers, no updates
        emit Demolished(buildingId_, unitIds.length, msg.sender);
    }

    // ------------------------------------------------------------------ views
    function propertyOf(uint256 tokenId) external view returns (Property memory) {
        return _existing(tokenId);
    }

    /// @notice Effective status: a unit takes its building's status once that is DECONSTRUCTION or DEMOLISHED.
    function statusOf(uint256 tokenId) external view returns (Status) {
        _existing(tokenId);
        return _effectiveStatus(tokenId);
    }

    function totalSharesOf(uint256 buildingId_) external view returns (uint64) {
        return _totalShares[buildingId_];
    }

    // ------------------------------------------------------------------ internals
    function _existing(uint256 tokenId) internal view returns (Property storage) {
        if (_ownerOf(tokenId) == address(0)) revert UnknownToken(tokenId);
        return _props[tokenId];
    }

    function _effectiveStatus(uint256 tokenId) internal view returns (Status) {
        Property storage p = _props[tokenId];
        if (p.kind == Kind.UNIT && p.status != Status.DEMOLISHED) {
            Status ps = _props[p.parent].status;
            if (ps == Status.DECONSTRUCTION || ps == Status.DEMOLISHED) return ps;
        }
        return p.status;
    }

    function _move(uint256 tokenId, Property storage p, string calldata newCid, string calldata expectedCid) internal {
        if (keccak256(bytes(p.cid)) != keccak256(bytes(expectedCid))) revert StaleVersion(tokenId);
        p.cid = newCid;
        emit MetadataUpdate(tokenId);
    }

    function _requireEmpty(uint256 tokenId) internal view {
        uint256 n = composition.childCount(tokenId);
        if (n != 0) revert ComponentsRemaining(tokenId, n);
    }

    function _setStatus(uint256 tokenId, Status to) internal {
        Status from = _props[tokenId].status;
        _props[tokenId].status = to;
        emit StatusChanged(tokenId, from, to);
    }

    function supportsInterface(bytes4 interfaceId)
        public view override(ERC721, AccessControl, IERC165) returns (bool)
    {
        return interfaceId == bytes4(0x49064906)          // ERC-4906
            || super.supportsInterface(interfaceId);
    }
}
