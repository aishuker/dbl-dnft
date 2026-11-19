// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IPropertyRegistry} from "./IPropertyRegistry.sol";

/// @title IComposition
/// @notice Links component tokens to building or unit tokens. Installed components are held in custody;
///         control always follows the owner of the parent property.
interface IComposition {
    event InstallerApproved(uint256 indexed propertyId, address indexed owner, address indexed installer, uint64 until);
    event Attached(uint256 indexed componentId, uint256 indexed propertyId, address indexed by);
    event Detached(uint256 indexed componentId, uint256 indexed propertyId, address indexed to);

    error NotPropertyOwner(uint256 propertyId, address account);
    error NotAuthorisedToInstall(uint256 propertyId, address account);
    error PropertyNotAvailable(uint256 propertyId, IPropertyRegistry.Status status);
    error AlreadyAttached(uint256 componentId, uint256 propertyId);
    error NotAttached(uint256 componentId);
    error BadReceiver(address to);
    error NotComponentHolder(uint256 componentId, address account);
    error NoHolderConsent(uint256 componentId, uint256 propertyId);

    event ComponentOffered(uint256 indexed componentId, uint256 indexed propertyId, address indexed holder);

    function approveInstaller(uint256 propertyId, address installer, uint64 until) external;
    function offerComponent(uint256 componentId, uint256 propertyId) external;
    function attach(uint256 componentId, uint256 propertyId) external;
    function mintInstalled(uint256 propertyId, string calldata uid, string calldata cid) external returns (uint256);
    function detach(uint256 componentId, address to) external;

    function parentOf(uint256 componentId) external view returns (uint256);
    function childrenOf(uint256 propertyId) external view returns (uint256[] memory);
    function childCount(uint256 propertyId) external view returns (uint256);
}
