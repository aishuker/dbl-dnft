// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";
import {IComposition} from "./interfaces/IComposition.sol";
import {IComponentToken} from "./interfaces/IComponentToken.sol";
import {IPropertyRegistry} from "./interfaces/IPropertyRegistry.sol";

/// @title Composition
/// @notice The link between properties (buildings, units) and their components.
///         - Installed components are held by this contract (custody): they cannot be sold separately.
///         - Control is derived from the property owner at every call: a sale moves no component token.
///         - Attaching needs two consents: the property owner (or an installer they approved) and the component holder.
///         - Approvals are keyed by the owner who gave them, so they lapse automatically when the property is sold.
contract Composition is AccessControl, IComposition {
    using EnumerableSet for EnumerableSet.UintSet;

    bytes32 public constant INVENTORY_ROLE = keccak256("INVENTORY_ROLE");   // surveyors of existing buildings

    IPropertyRegistry public immutable registry;
    IComponentToken public immutable components;

    mapping(uint256 => uint256) private _parent;                              // component => property (0 = none)
    mapping(uint256 => EnumerableSet.UintSet) private _children;              // property => components
    // property => owner who approved => installer => valid until
    mapping(uint256 => mapping(address => mapping(address => uint64))) public installerUntil;
    // component => holder who offered it => property (0 = none); lapses when the component changes hands
    mapping(uint256 => mapping(address => uint256)) public offeredTo;

    constructor(address admin, IPropertyRegistry registry_, IComponentToken components_) {
        registry = registry_;
        components = components_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    // ------------------------------------------------------------------ consent
    function approveInstaller(uint256 propertyId, address installer, uint64 until) external {
        address owner = _ownerOfProperty(propertyId);
        if (msg.sender != owner) revert NotPropertyOwner(propertyId, msg.sender);
        installerUntil[propertyId][owner][installer] = until;
        emit InstallerApproved(propertyId, owner, installer, until);
    }

    /// @notice The holder of a component names the one property it may be installed in (0 = withdraw the offer).
    ///         Needed when somebody else (the property owner or their installer) calls attach.
    function offerComponent(uint256 componentId, uint256 propertyId) external {
        address holder = IERC721(address(components)).ownerOf(componentId);
        if (msg.sender != holder) revert NotComponentHolder(componentId, msg.sender);
        offeredTo[componentId][holder] = propertyId;
        emit ComponentOffered(componentId, propertyId, holder);
    }

    // ------------------------------------------------------------------ attach (installation)
    /// @notice The component holder must first approve this contract (ERC-721 approve / setApprovalForAll).
    ///         That approval alone is not consent to any particular property: either the holder calls attach,
    ///         or the holder has offered the component to exactly this property.
    function attach(uint256 componentId, uint256 propertyId) external {
        _requireStatus(propertyId, false);
        if (!_canInstall(propertyId, msg.sender)) revert NotAuthorisedToInstall(propertyId, msg.sender);
        if (_parent[componentId] != 0) revert AlreadyAttached(componentId, _parent[componentId]);

        address holder = IERC721(address(components)).ownerOf(componentId);
        if (msg.sender != holder && offeredTo[componentId][holder] != propertyId) {
            revert NoHolderConsent(componentId, propertyId);
        }
        delete offeredTo[componentId][holder];
        _link(componentId, propertyId);
        IERC721(address(components)).transferFrom(holder, address(this), componentId);   // reverts without approval
        emit Attached(componentId, propertyId, msg.sender);
    }

    /// @notice For existing buildings: a surveyor records a component that is already installed.
    function mintInstalled(uint256 propertyId, string calldata uid, string calldata cid)
        external onlyRole(INVENTORY_ROLE) returns (uint256 componentId)
    {
        _requireStatus(propertyId, false);
        if (!_canInstall(propertyId, msg.sender)) revert NotAuthorisedToInstall(propertyId, msg.sender);
        componentId = components.mint(address(this), uid, cid);
        _link(componentId, propertyId);
        emit Attached(componentId, propertyId, msg.sender);
    }

    // ------------------------------------------------------------------ detach (deconstruction, replacement)
    function detach(uint256 componentId, address to) external {
        uint256 propertyId = _parent[componentId];
        if (propertyId == 0) revert NotAttached(componentId);
        if (msg.sender != _ownerOfProperty(propertyId)) revert NotPropertyOwner(propertyId, msg.sender);
        _requireStatus(propertyId, true);
        if (to == address(0) || to == address(this)) revert BadReceiver(to);

        _parent[componentId] = 0;
        _children[propertyId].remove(componentId);
        IERC721(address(components)).transferFrom(address(this), to, componentId);
        emit Detached(componentId, propertyId, to);
    }

    // ------------------------------------------------------------------ views
    function parentOf(uint256 componentId) external view returns (uint256) {
        return _parent[componentId];
    }

    function childrenOf(uint256 propertyId) external view returns (uint256[] memory) {
        return _children[propertyId].values();
    }

    function childCount(uint256 propertyId) external view returns (uint256) {
        return _children[propertyId].length();
    }

    // ------------------------------------------------------------------ internals
    function _link(uint256 componentId, uint256 propertyId) internal {
        _parent[componentId] = propertyId;
        _children[propertyId].add(componentId);
    }

    function _ownerOfProperty(uint256 propertyId) internal view returns (address) {
        return IERC721(address(registry)).ownerOf(propertyId);    // reverts for unknown properties
    }

    function _canInstall(uint256 propertyId, address who) internal view returns (bool) {
        address owner = _ownerOfProperty(propertyId);
        return who == owner || installerUntil[propertyId][owner][who] >= block.timestamp;
    }

    /// @param forDetach attach needs ACTIVE; detach is also allowed during DECONSTRUCTION.
    function _requireStatus(uint256 propertyId, bool forDetach) internal view {
        IPropertyRegistry.Status s = registry.statusOf(propertyId);
        bool ok = s == IPropertyRegistry.Status.ACTIVE
            || (forDetach && s == IPropertyRegistry.Status.DECONSTRUCTION);
        if (!ok) revert PropertyNotAvailable(propertyId, s);
    }
}
