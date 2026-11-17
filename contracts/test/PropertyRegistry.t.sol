// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PropertyRegistry} from "../src/PropertyRegistry.sol";
import {IPropertyRegistry} from "../src/interfaces/IPropertyRegistry.sol";

contract PropertyRegistryTest is Test {
    PropertyRegistry reg;

    address admin   = makeAddr("admin");
    address oracle  = makeAddr("oracle");
    address hub     = makeAddr("attestationHub");
    address notary  = makeAddr("notary");
    address vve     = makeAddr("owners association");
    address alice   = makeAddr("alice");
    address bob     = makeAddr("bob");
    address mallory = makeAddr("mallory");

    // real IDs from Zuidwestkwadrant-Zuid
    string constant PAND = "0363100012061551";
    string constant VBO  = "0363010000876128";

    uint256 b;
    uint256 u;

    function setUp() public {
        reg = new PropertyRegistry(admin);
        vm.startPrank(admin);
        reg.grantRole(reg.ORACLE_ROLE(), oracle);
        reg.grantRole(reg.UPDATER_ROLE(), hub);
        reg.grantRole(reg.NOTARY_ROLE(), notary);
        vm.stopPrank();

        vm.startPrank(oracle);
        b = reg.mintBuilding(vve, PAND, "bafyBuildingV1");
        u = reg.mintUnit(alice, VBO, b, 102, "bafyUnitV1");
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- minting
    function test_MintBuildingAndUnit() public view {
        assertEq(reg.ownerOf(b), vve);
        assertEq(reg.ownerOf(u), alice);
        assertEq(b, reg.buildingId(PAND));
        IPropertyRegistry.Property memory p = reg.propertyOf(u);
        assertEq(uint8(p.kind), uint8(IPropertyRegistry.Kind.UNIT));
        assertEq(p.parent, b);
        assertEq(p.share, 102);
        assertEq(reg.tokenURI(b), "ipfs://bafyBuildingV1");
    }

    function test_RevertWhen_SameBuildingMintedTwice() public {
        vm.prank(oracle);
        vm.expectRevert();                       // ERC721InvalidSender: token already exists
        reg.mintBuilding(vve, PAND, "bafyOther");
    }

    function test_RevertWhen_NonOracleMints() public {
        vm.prank(mallory);
        vm.expectRevert();
        reg.mintBuilding(mallory, "0363100099999999", "bafyX");
    }

    function test_RevertWhen_UnitUnderUnit() public {
        vm.prank(oracle);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.NotABuilding.selector, u));
        reg.mintUnit(bob, "0363010000000001", u, 50, "bafyX");
    }

    // ---------------------------------------------------------------- metadata
    function test_MetadataUpdate() public {
        vm.prank(hub);
        reg.setMetadata(b, "bafyBuildingV2", "bafyBuildingV1");
        assertEq(reg.tokenURI(b), "ipfs://bafyBuildingV2");
    }

    function test_RevertWhen_MetadataUpdateIsStale() public {
        vm.prank(hub);
        reg.setMetadata(b, "bafyBuildingV2", "bafyBuildingV1");
        vm.prank(hub);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.StaleVersion.selector, b));
        reg.setMetadata(b, "bafyBuildingV3", "bafyBuildingV1");      // built on an old version
    }

    // ---------------------------------------------------------------- sale (scenario S1)
    function test_SaleOfUnitThroughNotary() public {
        vm.prank(notary);
        reg.openEscrow(u, bob, keccak256("deed"));
        assertEq(uint8(reg.statusOf(u)), uint8(IPropertyRegistry.Status.IN_ESCROW));

        vm.prank(alice);
        reg.transferFrom(alice, bob, u);

        assertEq(reg.ownerOf(u), bob);
        assertEq(uint8(reg.statusOf(u)), uint8(IPropertyRegistry.Status.ACTIVE));
        assertEq(reg.ownerOf(b), vve);           // the building token is untouched
    }

    function test_RevertWhen_TransferWithoutNotary() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.TransferNotAuthorised.selector, u, bob));
        reg.transferFrom(alice, bob, u);
    }

    function test_RevertWhen_TransferToSomeoneElseThanBuyer() public {
        vm.prank(notary);
        reg.openEscrow(u, bob, keccak256("deed"));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.TransferNotAuthorised.selector, u, mallory));
        reg.transferFrom(alice, mallory, u);
    }

    function test_RevertWhen_OwnersAssociationTriesToSellAUnit() public {
        // the VvE owns the building token, but has no right over Alice's unit
        vm.prank(vve);
        vm.expectRevert();                       // not owner or approved
        reg.transferFrom(alice, vve, u);
    }

    function test_CancelEscrow() public {
        vm.prank(notary);
        reg.openEscrow(u, bob, keccak256("deed"));
        vm.prank(notary);
        reg.cancelEscrow(u);
        assertEq(uint8(reg.statusOf(u)), uint8(IPropertyRegistry.Status.ACTIVE));
        vm.prank(alice);
        vm.expectRevert();
        reg.transferFrom(alice, bob, u);
    }
}
