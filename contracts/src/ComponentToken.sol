// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IComponentToken} from "./interfaces/IComponentToken.sol";

/// @title ComponentToken
/// @notice Building components as ERC-721 tokens. Installed components are held by the Composition contract;
///         only that contract can put a token into custody.
contract ComponentToken is ERC721, AccessControl, IERC4906, IComponentToken {
    bytes32 public constant MINTER_ROLE  = keccak256("MINTER_ROLE");    // manufacturers, and the Composition contract
    bytes32 public constant UPDATER_ROLE = keccak256("UPDATER_ROLE");   // later: an attestation hub for inspections

    address public composition;
    mapping(uint256 => string) private _cid;

    constructor(address admin) ERC721("Building Component", "BCOMP") {
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    /// @notice Set once at deployment.
    function setComposition(address composition_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (composition != address(0)) revert CompositionAlreadySet();
        if (composition_ == address(0)) revert ZeroAddress();
        composition = composition_;
        emit CompositionSet(composition_);
    }

    function componentId(string calldata uid) public pure returns (uint256) {
        return uint256(keccak256(abi.encodePacked("COMP:", uid)));
    }

    function mint(address to, string calldata uid, string calldata cid)
        external onlyRole(MINTER_ROLE) returns (uint256 id)
    {
        id = componentId(uid);
        _cid[id] = cid;
        _mint(to, id);                                   // reverts if this component already exists
        emit ComponentMinted(id, uid, to);
    }

    function setMetadata(uint256 tokenId, string calldata newCid, string calldata expectedCid)
        external onlyRole(UPDATER_ROLE)
    {
        if (_ownerOf(tokenId) == address(0)) revert UnknownComponent(tokenId);
        if (keccak256(bytes(_cid[tokenId])) != keccak256(bytes(expectedCid))) revert StaleVersion(tokenId);
        _cid[tokenId] = newCid;
        emit MetadataUpdate(tokenId);
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        if (_ownerOf(tokenId) == address(0)) revert UnknownComponent(tokenId);
        return string.concat("ipfs://", _cid[tokenId]);
    }

    /// @dev Only the Composition contract may move a token into custody; otherwise a component
    ///      could end up held by the composition contract without a parent.
    function _update(address to, uint256 tokenId, address auth) internal override returns (address) {
        if (to == composition && to != address(0) && msg.sender != composition) revert UseCompositionToInstall();
        return super._update(to, tokenId, auth);
    }

    function supportsInterface(bytes4 interfaceId)
        public view override(ERC721, AccessControl, IERC165) returns (bool)
    {
        return interfaceId == bytes4(0x49064906) || super.supportsInterface(interfaceId);
    }
}
