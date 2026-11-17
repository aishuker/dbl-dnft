// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PropertyRegistry} from "../src/PropertyRegistry.sol";
import {ComponentToken} from "../src/ComponentToken.sol";
import {Composition} from "../src/Composition.sol";
import {IPropertyRegistry} from "../src/interfaces/IPropertyRegistry.sol";
import {IComponentToken} from "../src/interfaces/IComponentToken.sol";
import {IComposition} from "../src/interfaces/IComposition.sol";

contract CompositionTest is Test {
    PropertyRegistry reg;
    ComponentToken comp;
    Composition cmp;

    address admin        = makeAddr("admin");
    address oracle       = makeAddr("oracle");
    address notary       = makeAddr("notary");
    address manufacturer = makeAddr("manufacturer");
    address contractor   = makeAddr("contractor");
    address surveyor     = makeAddr("surveyor");
    address reclaimer    = makeAddr("reclaim company");
    address vve          = makeAddr("owners association");
    address alice        = makeAddr("alice");
    address bob          = makeAddr("bob");
    address carol        = makeAddr("carol");          // owns building B
    address mallory      = makeAddr("mallory");

    uint256 buildingA;
    uint256 unitA1;                                    // Alice's dwelling in building A
    uint256 unitA2;
    uint256 buildingB;                                 // single-family house, Carol
    uint256 window;

    function setUp() public {
        vm.warp(1_790_000_000);
        reg  = new PropertyRegistry(admin);
        comp = new ComponentToken(admin);
        cmp  = new Composition(admin, IPropertyRegistry(address(reg)), IComponentToken(address(comp)));

        vm.startPrank(admin);
        reg.grantRole(reg.ORACLE_ROLE(), oracle);
        reg.grantRole(reg.NOTARY_ROLE(), notary);
        comp.setComposition(address(cmp));
        comp.grantRole(comp.MINTER_ROLE(), manufacturer);
        comp.grantRole(comp.MINTER_ROLE(), address(cmp));          // for mintInstalled
        cmp.grantRole(cmp.INVENTORY_ROLE(), surveyor);
        vm.stopPrank();

        vm.startPrank(oracle);
        buildingA = reg.mintBuilding(vve, "0363100012061551", "bafyA");
        unitA1    = reg.mintUnit(alice, "0363010000876128", buildingA, 102, "bafyA1");
        unitA2    = reg.mintUnit(alice, "0363010000876143", buildingA, 85, "bafyA2");
        buildingB = reg.mintBuilding(carol, "0363100012099999", "bafyB");
        vm.stopPrank();

        vm.prank(manufacturer);
        window = comp.mint(contractor, "window-W03", "bafyWindow");    // delivered to the contractor
    }

    /// Contractor installs the window in Alice's unit with Alice's consent.
    function _install(uint256 componentId, uint256 propertyId, address owner, address holder) internal {
        vm.prank(owner);
        cmp.approveInstaller(propertyId, holder, uint64(block.timestamp + 30 days));
        vm.startPrank(holder);
        comp.approve(address(cmp), componentId);
        cmp.attach(componentId, propertyId);
        vm.stopPrank();
    }

    function _sell(uint256 propertyId, address seller, address buyer) internal {
        vm.prank(notary);
        reg.openEscrow(propertyId, buyer, keccak256("deed"));
        vm.prank(seller);
        reg.transferFrom(seller, buyer, propertyId);
    }

    // ---------------------------------------------------------------- attach
    function test_InstallWithBothConsents() public {
        _install(window, unitA1, alice, contractor);
        assertEq(cmp.parentOf(window), unitA1);
        assertEq(comp.ownerOf(window), address(cmp));                  // held in custody
        assertEq(cmp.childCount(unitA1), 1);
        assertEq(cmp.childrenOf(unitA1)[0], window);
    }

    function test_SharedPartsBelongToTheBuilding() public {
        vm.prank(manufacturer);
        uint256 beam = comp.mint(vve, "roof-beam-B12", "bafyBeam");
        vm.startPrank(vve);                                            // the owners' association owns the building token
        comp.approve(address(cmp), beam);
        cmp.attach(beam, buildingA);
        vm.stopPrank();
        assertEq(cmp.parentOf(beam), buildingA);
    }

    function test_RevertWhen_NoOwnerConsent() public {
        vm.startPrank(contractor);
        comp.approve(address(cmp), window);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NotAuthorisedToInstall.selector, unitA1, contractor));
        cmp.attach(window, unitA1);
        vm.stopPrank();
    }

    function test_RevertWhen_NoHolderConsent() public {
        vm.prank(alice);
        cmp.approveInstaller(unitA1, alice, 0);                       // irrelevant: Alice is owner anyway
        vm.prank(alice);                                               // owner tries to pull the contractor's window
        vm.expectRevert();                                             // ERC721InsufficientApproval
        cmp.attach(window, unitA1);
    }

    function test_RevertWhen_StrangerPushesComponentIntoSomeonesUnit() public {
        vm.prank(manufacturer);
        uint256 junk = comp.mint(mallory, "junk-1", "bafyJunk");
        vm.startPrank(mallory);
        comp.approve(address(cmp), junk);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NotAuthorisedToInstall.selector, unitA1, mallory));
        cmp.attach(junk, unitA1);
        vm.stopPrank();
    }

    function test_RevertWhen_AttachedTwice() public {
        _install(window, unitA1, alice, contractor);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IComposition.AlreadyAttached.selector, window, unitA1));
        cmp.attach(window, unitA2);
    }

    function test_RevertWhen_ApprovalExpired() public {
        vm.prank(alice);
        cmp.approveInstaller(unitA1, contractor, uint64(block.timestamp + 1 days));
        vm.warp(block.timestamp + 2 days);
        vm.startPrank(contractor);
        comp.approve(address(cmp), window);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NotAuthorisedToInstall.selector, unitA1, contractor));
        cmp.attach(window, unitA1);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- custody
    function test_RevertWhen_InstalledComponentSoldSeparately() public {
        _install(window, unitA1, alice, contractor);
        vm.prank(alice);
        vm.expectRevert();                                             // Alice does not hold the token; the contract does
        comp.transferFrom(address(cmp), mallory, window);
    }

    function test_RevertWhen_DirectTransferIntoCustody() public {
        vm.prank(contractor);
        vm.expectRevert(IComponentToken.UseCompositionToInstall.selector);
        comp.transferFrom(contractor, address(cmp), window);           // would leave an orphan in custody
    }

    // ---------------------------------------------------------------- control follows ownership (scenario S1)
    function test_SaleTransfersControlWithoutMovingComponents() public {
        _install(window, unitA1, alice, contractor);
        _sell(unitA1, alice, bob);

        assertEq(comp.ownerOf(window), address(cmp));                  // untouched by the sale
        vm.prank(alice);                                               // former owner has no control any more
        vm.expectRevert(abi.encodeWithSelector(IComposition.NotPropertyOwner.selector, unitA1, alice));
        cmp.detach(window, alice);

        vm.prank(bob);                                                 // new owner does
        cmp.detach(window, bob);
        assertEq(comp.ownerOf(window), bob);
    }

    function test_FormerOwnersInstallerApprovalLapses() public {
        vm.prank(alice);
        cmp.approveInstaller(unitA1, contractor, uint64(block.timestamp + 365 days));
        _sell(unitA1, alice, bob);
        vm.startPrank(contractor);
        comp.approve(address(cmp), window);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NotAuthorisedToInstall.selector, unitA1, contractor));
        cmp.attach(window, unitA1);
        vm.stopPrank();
    }

    function test_RevertWhen_DetachDuringEscrow() public {
        _install(window, unitA1, alice, contractor);
        vm.prank(notary);
        reg.openEscrow(unitA1, bob, keccak256("deed"));
        vm.prank(alice);                                               // no stripping between signing and transfer
        vm.expectRevert(abi.encodeWithSelector(
            IComposition.PropertyNotAvailable.selector, unitA1, IPropertyRegistry.Status.IN_ESCROW));
        cmp.detach(window, alice);
    }

    function test_RevertWhen_AttachDuringEscrow() public {
        vm.prank(alice);
        cmp.approveInstaller(unitA1, contractor, uint64(block.timestamp + 30 days));
        vm.prank(notary);
        reg.openEscrow(unitA1, bob, keccak256("deed"));
        vm.startPrank(contractor);
        comp.approve(address(cmp), window);
        vm.expectRevert(abi.encodeWithSelector(
            IComposition.PropertyNotAvailable.selector, unitA1, IPropertyRegistry.Status.IN_ESCROW));
        cmp.attach(window, unitA1);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- existing buildings
    function test_SurveyorMintsInstalledComponent() public {
        vm.prank(alice);
        cmp.approveInstaller(unitA2, surveyor, uint64(block.timestamp + 30 days));
        vm.prank(surveyor);
        uint256 door = cmp.mintInstalled(unitA2, "door-D01", "bafyDoor");
        assertEq(cmp.parentOf(door), unitA2);
        assertEq(comp.ownerOf(door), address(cmp));
    }

    function test_RevertWhen_SurveyorWithoutOwnerApproval() public {
        vm.prank(surveyor);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NotAuthorisedToInstall.selector, unitA2, surveyor));
        cmp.mintInstalled(unitA2, "door-D01", "bafyDoor");
    }

    function test_RevertWhen_MintInstalledWithoutInventoryRole() public {
        vm.prank(alice);                                               // even the owner needs a surveyor's role
        vm.expectRevert();
        cmp.mintInstalled(unitA2, "door-D01", "bafyDoor");
    }

    // ---------------------------------------------------------------- reuse: building A -> reclaim -> building B
    function test_ComponentMovesToAnotherBuilding() public {
        _install(window, unitA1, alice, contractor);

        vm.prank(alice);                                               // deconstruction: to the reclaim company
        cmp.detach(window, reclaimer);
        assertEq(cmp.parentOf(window), 0);
        assertEq(cmp.childCount(unitA1), 0);

        _install(window, buildingB, carol, reclaimer);                 // second life in Carol's house
        assertEq(cmp.parentOf(window), buildingB);
        assertEq(comp.ownerOf(window), address(cmp));
    }

    function test_RevertWhen_DetachToBadReceiver() public {
        _install(window, unitA1, alice, contractor);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(IComposition.BadReceiver.selector, address(0)));
        cmp.detach(window, address(0));
        vm.expectRevert(abi.encodeWithSelector(IComposition.BadReceiver.selector, address(cmp)));
        cmp.detach(window, address(cmp));
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- cost of a sale does not depend on components
    /// Within one test all calls share warm storage; reset it so both measurements start cold.
    function _coolAll() internal {
        vm.cool(address(reg));
        vm.cool(address(cmp));
        vm.cool(address(comp));
    }

    function test_SaleCostIndependentOfComponentCount() public {
        address dave = makeAddr("dave");
        uint256 base = vm.snapshotState();                             // same starting state for both sales

        // sale of a unit without components
        vm.prank(notary);
        reg.openEscrow(unitA1, dave, keccak256("deed"));
        _coolAll();
        vm.prank(alice);
        uint256 g0 = gasleft();
        reg.transferFrom(alice, dave, unitA1);
        uint256 withoutParts = g0 - gasleft();

        vm.revertToState(base);

        // the same sale after 25 components were installed
        vm.prank(alice);
        cmp.approveInstaller(unitA1, surveyor, uint64(block.timestamp + 30 days));
        vm.startPrank(surveyor);
        for (uint256 i = 0; i < 25; i++) {
            cmp.mintInstalled(unitA1, string.concat("part-", vm.toString(i)), "bafyPart");
        }
        vm.stopPrank();
        assertEq(cmp.childCount(unitA1), 25);
        vm.prank(notary);
        reg.openEscrow(unitA1, dave, keccak256("deed"));
        _coolAll();
        vm.prank(alice);
        g0 = gasleft();
        reg.transferFrom(alice, dave, unitA1);
        uint256 withParts = g0 - gasleft();

        emit log_named_uint("sale gas,  0 components", withoutParts);
        emit log_named_uint("sale gas, 25 components", withParts);
        assertEq(withParts, withoutParts);                             // identical: no component token moves
        assertEq(comp.balanceOf(address(cmp)), 25);                    // all still in custody, now controlled by dave
    }
}
