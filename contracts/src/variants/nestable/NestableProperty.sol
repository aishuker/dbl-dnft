// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {RMRKNestable} from "@rmrk/nestable/RMRKNestable.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

/// @title NestableProperty (variant B)
/// @notice Property token for the design comparison: the building–component tree is kept by the token standard
///         itself (ERC-7401, RMRK reference implementation) instead of a separate Composition contract.
///         Only what the comparison needs is carried over from PropertyRegistry: minting by the registry oracle
///         and the notary-gated sale. Components may only be accepted or released while the property is ACTIVE.
contract NestableProperty is RMRKNestable, AccessControl {
    bytes32 public constant ORACLE_ROLE = keccak256("ORACLE_ROLE");
    bytes32 public constant NOTARY_ROLE = keccak256("NOTARY_ROLE");

    enum Status { ACTIVE, IN_ESCROW }

    mapping(uint256 => Status) public statusOf;
    mapping(uint256 => address) public pendingBuyer;
    mapping(uint256 => string) private _cid;                            // metadata pointer, as in PropertyRegistry

    error TransferNotAuthorised(uint256 tokenId, address to);
    error WrongStatus(uint256 tokenId, Status status);

    event EscrowOpened(uint256 indexed tokenId, address indexed buyer, bytes32 deedHash, address indexed notary);
    event EscrowClosed(uint256 indexed tokenId, bool completed);

    constructor(address admin) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    function name() external pure returns (string memory) { return "Building Logbook (nestable)"; }
    function symbol() external pure returns (string memory) { return "BLOG7401"; }

    function buildingId(string calldata bagPandId) public pure returns (uint256) {
        return uint256(keccak256(abi.encodePacked("BAG:pand:", bagPandId)));
    }

    function mintBuilding(address to, string calldata bagPandId, string calldata cid)
        external onlyRole(ORACLE_ROLE) returns (uint256 id)
    {
        id = buildingId(bagPandId);
        _cid[id] = cid;
        _safeMint(to, id, "");
    }

    function tokenURI(uint256 tokenId) external view returns (string memory) {
        _requireMinted(tokenId);
        return string.concat("ipfs://", _cid[tokenId]);
    }

    function openEscrow(uint256 tokenId, address buyer, bytes32 deedHash) external onlyRole(NOTARY_ROLE) {
        _requireMinted(tokenId);
        if (statusOf[tokenId] != Status.ACTIVE) revert WrongStatus(tokenId, statusOf[tokenId]);
        pendingBuyer[tokenId] = buyer;
        statusOf[tokenId] = Status.IN_ESCROW;
        emit EscrowOpened(tokenId, buyer, deedHash, msg.sender);
    }

    function cancelEscrow(uint256 tokenId) external onlyRole(NOTARY_ROLE) {
        if (statusOf[tokenId] != Status.IN_ESCROW) revert WrongStatus(tokenId, statusOf[tokenId]);
        delete pendingBuyer[tokenId];
        statusOf[tokenId] = Status.ACTIVE;
        emit EscrowClosed(tokenId, false);
    }

    /// @dev Every transfer passes here: only to the buyer of an open escrow. Mints are free.
    function _beforeTokenTransfer(address from, address to, uint256 tokenId) internal override {
        if (from == address(0)) return;
        if (statusOf[tokenId] != Status.IN_ESCROW || to != pendingBuyer[tokenId]) {
            revert TransferNotAuthorised(tokenId, to);
        }
        delete pendingBuyer[tokenId];
        statusOf[tokenId] = Status.ACTIVE;
        emit EscrowClosed(tokenId, true);
    }

    /// @dev A property cannot be nested into another token: its owner is always an account.
    function _beforeNestedTokenTransfer(address, address, uint256, uint256 toTokenId, uint256 tokenId, bytes memory)
        internal pure override
    {
        if (toTokenId != 0) revert TransferNotAuthorised(tokenId, address(0));
    }

    function _beforeAcceptChild(uint256 parentId, uint256, address, uint256) internal view override {
        if (statusOf[parentId] != Status.ACTIVE) revert WrongStatus(parentId, statusOf[parentId]);
    }

    function _beforeTransferChild(uint256 tokenId, uint256, address, uint256, bool, bytes memory) internal view override {
        if (statusOf[tokenId] != Status.ACTIVE) revert WrongStatus(tokenId, statusOf[tokenId]);
    }

    function supportsInterface(bytes4 interfaceId) public view override(RMRKNestable, AccessControl) returns (bool) {
        return RMRKNestable.supportsInterface(interfaceId) || AccessControl.supportsInterface(interfaceId);
    }
}
