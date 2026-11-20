// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {RMRKNestable} from "@rmrk/nestable/RMRKNestable.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

/// @title NestableComponent (variant B)
/// @notice Component token for the design comparison (ERC-7401). A holder proposes a component to a property
///         with nestTransferFrom; the property's owner accepts it. While nested, the property token owns it.
contract NestableComponent is RMRKNestable, AccessControl {
    bytes32 public constant MINTER_ROLE = keccak256("MINTER_ROLE");

    mapping(uint256 => string) private _cid;                            // metadata pointer, as in ComponentToken

    constructor(address admin) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    function name() external pure returns (string memory) { return "Building Component (nestable)"; }
    function symbol() external pure returns (string memory) { return "BCOMP7401"; }

    function componentId(string calldata uid) public pure returns (uint256) {
        return uint256(keccak256(abi.encodePacked("COMP:", uid)));
    }

    function mint(address to, string calldata uid, string calldata cid)
        external onlyRole(MINTER_ROLE) returns (uint256 id)
    {
        id = componentId(uid);
        _cid[id] = cid;
        _mint(to, id, "");
    }

    function tokenURI(uint256 tokenId) external view returns (string memory) {
        _requireMinted(tokenId);
        return string.concat("ipfs://", _cid[tokenId]);
    }

    /// @notice For existing buildings: mints a component as a proposed child of a property (the owner accepts it).
    function mintInto(address property, uint256 propertyId, string calldata uid, string calldata cid)
        external onlyRole(MINTER_ROLE) returns (uint256 id)
    {
        id = componentId(uid);
        _cid[id] = cid;
        _nestMint(property, id, propertyId, "");
    }

    function supportsInterface(bytes4 interfaceId) public view override(RMRKNestable, AccessControl) returns (bool) {
        return RMRKNestable.supportsInterface(interfaceId) || AccessControl.supportsInterface(interfaceId);
    }
}
