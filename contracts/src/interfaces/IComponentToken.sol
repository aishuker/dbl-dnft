// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IComponentToken
/// @notice One ERC-721 token per reclaimable building component (window, beam, door, ...).
interface IComponentToken {
    event ComponentMinted(uint256 indexed tokenId, string uid, address indexed to);
    event CompositionSet(address composition);

    error CompositionAlreadySet();
    error ZeroAddress();
    error UseCompositionToInstall();
    error UnknownComponent(uint256 tokenId);
    error StaleVersion(uint256 tokenId);

    function componentId(string calldata uid) external pure returns (uint256);
    function mint(address to, string calldata uid, string calldata cid) external returns (uint256);
    function setMetadata(uint256 tokenId, string calldata newCid, string calldata expectedCid) external;
    function setComposition(address composition_) external;
    function composition() external view returns (address);
}
