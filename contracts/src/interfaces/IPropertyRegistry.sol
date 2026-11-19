// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IPropertyRegistry
/// @notice Building and unit tokens (ERC-721), bound to BAG identifiers.
///         One building (BAG pand) = one BUILDING token; one dwelling (BAG verblijfsobject) = one UNIT token.
interface IPropertyRegistry {
    enum Kind { BUILDING, UNIT }
    enum Status { ACTIVE, IN_ESCROW, DECONSTRUCTION, DEMOLISHED }

    struct Property {
        Kind kind;
        Status status;      // stored status; statusOf() returns the effective one (units follow their building)
        uint256 parent;     // UNIT: its building token; BUILDING: 0
        uint32 share;       // UNIT: share in the building (e.g. from the deed of division); BUILDING: 0
        string cid;         // current metadata version on IPFS (without the ipfs:// prefix)
    }

    // ---- events ----
    event BuildingMinted(uint256 indexed tokenId, string bagPandId, address indexed owner);
    event UnitMinted(uint256 indexed tokenId, uint256 indexed buildingId, string bagVboId, uint32 share, address indexed owner);
    event StatusChanged(uint256 indexed tokenId, Status from, Status to);
    event EscrowOpened(uint256 indexed tokenId, address indexed buyer, bytes32 deedHash, address indexed notary);
    event EscrowClosed(uint256 indexed tokenId, bool completed);
    event LinksSet(address governance, address hub, address composition);
    event DeconstructionStarted(uint256 indexed buildingId, uint256 indexed proposalId, address indexed by);
    event Demolished(uint256 indexed buildingId, uint256 unitCount, address indexed by);

    // ---- errors ----
    error UnknownToken(uint256 tokenId);
    error NotABuilding(uint256 tokenId);
    error WrongStatus(uint256 tokenId, Status actual);
    error StaleVersion(uint256 tokenId);
    error TransferNotAuthorised(uint256 tokenId, address to);
    error LinksAlreadySet();
    error LinksNotSet();
    error ZeroAddress();
    error ZeroShare();
    error ProposalMismatch(uint256 proposalId, uint256 buildingId);
    error NotOwnerOrProposer(uint256 buildingId, address account);
    error MissingDemolitionPermit(uint256 buildingId);
    error ComponentsRemaining(uint256 tokenId, uint256 count);
    error UnitsNotSorted();
    error UnitNotInBuilding(uint256 unitId, uint256 buildingId);
    error IncompleteUnits(uint64 listedShares, uint64 totalShares);

    // ---- identity ----
    function buildingId(string calldata bagPandId) external pure returns (uint256);
    function unitId(string calldata bagVboId) external pure returns (uint256);

    // ---- minting (registry oracle) ----
    function mintBuilding(address to, string calldata bagPandId, string calldata cid) external returns (uint256);
    function mintUnit(address to, string calldata bagVboId, uint256 buildingId_, uint32 share, string calldata cid)
        external returns (uint256);

    // ---- metadata (attestation hub) ----
    function setMetadata(uint256 tokenId, string calldata newCid, string calldata expectedCid) external;

    // ---- sale (notary) ----
    function openEscrow(uint256 tokenId, address buyer, bytes32 deedHash) external;
    function cancelEscrow(uint256 tokenId) external;

    // ---- lifecycle ----
    function setLinks(address governance_, address hub_, address composition_) external;
    function startDeconstruction(uint256 buildingId_, uint256 proposalId) external;
    function demolish(uint256 buildingId_, uint256[] calldata unitIds, string calldata finalCid,
                      string calldata expectedCid) external;

    // ---- views ----
    function propertyOf(uint256 tokenId) external view returns (Property memory);
    function statusOf(uint256 tokenId) external view returns (Status);
    function totalSharesOf(uint256 buildingId_) external view returns (uint64);
}
