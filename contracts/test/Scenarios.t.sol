// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PropertyRegistry} from "../src/PropertyRegistry.sol";
import {AttestationHub} from "../src/AttestationHub.sol";
import {ComponentToken} from "../src/ComponentToken.sol";
import {Composition} from "../src/Composition.sol";
import {GovernanceModule} from "../src/GovernanceModule.sol";
import {IPropertyRegistry} from "../src/interfaces/IPropertyRegistry.sol";
import {IAttestationHub} from "../src/interfaces/IAttestationHub.sol";
import {IComponentToken} from "../src/interfaces/IComponentToken.sol";
import {IComposition} from "../src/interfaces/IComposition.sol";
import {IGovernanceModule} from "../src/interfaces/IGovernanceModule.sol";

/// Scenarios S1 (ownership change) and S2 (change of governance rights), end to end with all five contracts.
contract ScenariosTest is Test {
    PropertyRegistry reg;
    AttestationHub hub;
    ComponentToken comp;
    Composition cmp;
    GovernanceModule gov;

    address admin    = makeAddr("admin");
    address oracle   = makeAddr("registry oracle");
    address notary   = makeAddr("notary");
    address assessor = makeAddr("assessor");
    address surveyor = makeAddr("surveyor");
    address vve      = makeAddr("owners association");
    address ha       = makeAddr("housing association");
    address alice    = makeAddr("alice");
    address bob      = makeAddr("bob");
    address dave     = makeAddr("dave");

    bytes32 EPC;
    bytes32 SHARED;

    function setUp() public {
        vm.warp(1_790_000_000);
        reg  = new PropertyRegistry(admin);
        hub  = new AttestationHub(admin, IPropertyRegistry(address(reg)));
        comp = new ComponentToken(admin);
        cmp  = new Composition(admin, IPropertyRegistry(address(reg)), IComponentToken(address(comp)));
        gov  = new GovernanceModule(admin, IPropertyRegistry(address(reg)), IAttestationHub(address(hub)));
        EPC = hub.KIND_ENERGY_LABEL();
        SHARED = gov.ACTION_SHARED_PARTS();

        vm.startPrank(admin);
        reg.setLinks(address(gov), address(hub), address(cmp));
        reg.grantRole(reg.ORACLE_ROLE(), oracle);
        reg.grantRole(reg.NOTARY_ROLE(), notary);
        reg.grantRole(reg.UPDATER_ROLE(), address(hub));
        hub.grantRole(hub.ASSESSOR_ROLE(), assessor);
        comp.setComposition(address(cmp));
        comp.grantRole(comp.MINTER_ROLE(), address(cmp));
        cmp.grantRole(cmp.INVENTORY_ROLE(), surveyor);
        gov.grantRole(gov.EXECUTOR_ROLE(), address(reg));
        vm.stopPrank();
    }

    function _sell(uint256 tokenId, address seller, address buyer) internal {
        vm.prank(notary);
        reg.openEscrow(tokenId, buyer, keccak256(abi.encode("deed", tokenId, buyer)));
        vm.prank(seller);
        reg.transferFrom(seller, buyer, tokenId);
    }

    // ================================================================ S1: ownership change of one unit
    function test_S1_SaleOfAUnit() public {
        // a building with two units; Alice owns unit 1, which has a window and an energy label
        vm.startPrank(oracle);
        uint256 b  = reg.mintBuilding(vve, "0363100012061551", "bafyB");
        uint256 u1 = reg.mintUnit(alice, "0363010000876128", b, 50, "bafyU1");
        uint256 u2 = reg.mintUnit(ha, "0363010000876143", b, 50, "bafyU2");
        vm.stopPrank();

        vm.prank(alice);
        cmp.approveInstaller(u1, surveyor, uint64(block.timestamp + 365 days));
        vm.prank(surveyor);
        uint256 window = cmp.mintInstalled(u1, "window-W03", "bafyWindow");
        vm.prank(assessor);
        bytes32 label = hub.attest(u1, EPC, keccak256("A"), uint64(block.timestamp + 3650 days), "bafyU1v2", "bafyU1");

        // a vote on shared parts is open while the sale happens
        uint256[] memory us = new uint256[](2);
        us[0] = u1; us[1] = u2;
        vm.prank(ha);
        uint256 pid = gov.propose(b, SHARED, keccak256("new roof"), us, 30 days);

        // the sale: notary escrow, then transfer. Nobody else has a veto
        _sell(u1, alice, bob);

        assertEq(reg.ownerOf(u1), bob);
        assertEq(reg.ownerOf(b), vve);                                 // building token untouched
        assertEq(reg.ownerOf(u2), ha);                                 // neighbour untouched
        assertEq(comp.ownerOf(window), address(cmp));                  // component did not move...
        assertEq(cmp.parentOf(window), u1);                            // ...and is still in unit 1
        assertEq(hub.currentOf(u1, EPC), label);                       // the record travels with the unit
        assertTrue(hub.isCurrentValid(u1, EPC));
        assertEq(reg.tokenURI(u1), "ipfs://bafyU1v2");

        // control follows ownership: Bob controls the window, Alice no longer
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NotPropertyOwner.selector, u1, alice));
        cmp.detach(window, alice);

        // Alice's old installer approval lapsed with the sale
        vm.prank(surveyor);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NotAuthorisedToInstall.selector, u1, surveyor));
        cmp.mintInstalled(u1, "door-D01", "bafyDoor");

        // the vote passes to the buyer, with the unit's weight
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.NotOwnerOfUnit.selector, u1, alice));
        gov.consent(pid, u1);
        vm.prank(bob);
        gov.consent(pid, u1);
        assertEq(gov.getProposal(pid).consentedShares, 50);
    }

    function test_S1_NeitherAssociationNorMajorityOwnerCanBlockOrForceASale() public {
        vm.startPrank(oracle);
        uint256 b  = reg.mintBuilding(vve, "0363100012061551", "bafyB");
        uint256 u1 = reg.mintUnit(alice, "0363010000876128", b, 20, "bafyU1");
        reg.mintUnit(ha, "0363010000876143", b, 80, "bafyU2");
        vm.stopPrank();

        vm.prank(ha);                                                  // the 80 % owner cannot sell Alice's unit
        vm.expectRevert();
        reg.transferFrom(alice, ha, u1);
        vm.prank(vve);                                                 // nor can the association
        vm.expectRevert();
        reg.transferFrom(alice, vve, u1);

        _sell(u1, alice, bob);                                         // Alice sells without anyone's vote
        assertEq(reg.ownerOf(u1), bob);
    }

    // ================================================================ S2: change of governance rights
    /// A housing association owns a whole building, splits it into units and sells them one by one.
    function test_S2_SplitAndSellShiftsVotingWeight() public {
        // 1. one owner, no units: the housing association decides alone
        vm.prank(oracle);
        uint256 b = reg.mintBuilding(ha, "0363100012061551", "bafyB");
        vm.startPrank(ha);
        uint256 p0 = gov.propose(b, SHARED, keccak256("facade"), new uint256[](0), 7 days);
        gov.consent(p0, b);
        vm.stopPrank();
        assertTrue(gov.isApproved(p0));

        // 2. division into apartment rights (notarial deed off-chain): the oracle mints four units with shares
        //    to the housing association, and the building token goes to the new owners' association
        vm.startPrank(oracle);
        uint256[] memory us = new uint256[](4);
        us[0] = reg.mintUnit(ha, "0363010000000001", b, 25, "bafy1");
        us[1] = reg.mintUnit(ha, "0363010000000002", b, 25, "bafy2");
        us[2] = reg.mintUnit(ha, "0363010000000003", b, 25, "bafy3");
        us[3] = reg.mintUnit(ha, "0363010000000004", b, 25, "bafy4");
        vm.stopPrank();
        assertEq(reg.totalSharesOf(b), 100);
        _sell(b, ha, vve);

        // a split building can no longer be decided by the building token alone
        vm.prank(vve);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.IncompleteUnits.selector, uint64(0), uint64(100)));
        gov.propose(b, SHARED, keccak256("facade"), new uint256[](0), 7 days);

        // 3. still 100 % with the housing association: it decides shared parts alone
        vm.prank(ha);
        uint256 p1 = gov.propose(b, SHARED, keccak256("roof"), us, 30 days);
        _consentAs(ha, p1, us, 4);
        assertTrue(gov.isApproved(p1));

        // 4. it sells two units (uitponding): its weight drops to 50 %, no longer a majority
        _sell(us[0], ha, alice);
        _sell(us[1], ha, bob);
        vm.prank(ha);
        uint256 p2 = gov.propose(b, SHARED, keccak256("solar panels"), us, 30 days);
        vm.startPrank(ha);
        gov.consent(p2, us[2]);
        gov.consent(p2, us[3]);
        vm.stopPrank();
        assertFalse(gov.isApproved(p2));                               // 50 % is not more than half

        // 5. one new owner agrees: 75 %, approved
        vm.prank(alice);
        gov.consent(p2, us[0]);
        assertTrue(gov.isApproved(p2));

        // 6. the earlier proposal kept the weights of its time (snapshot): still approved
        assertTrue(gov.isApproved(p1));
    }

    function test_S2_SaleOfLastUnitsHandsOverControl() public {
        vm.prank(oracle);
        uint256 b = reg.mintBuilding(ha, "0363100012061551", "bafyB");
        vm.startPrank(oracle);
        uint256[] memory us = new uint256[](2);
        us[0] = reg.mintUnit(ha, "0363010000000001", b, 60, "bafy1");
        us[1] = reg.mintUnit(ha, "0363010000000002", b, 40, "bafy2");
        vm.stopPrank();
        _sell(us[0], ha, dave);                                        // the 60 % unit goes to Dave

        vm.prank(dave);
        uint256 p = gov.propose(b, SHARED, keccak256("lift"), us, 30 days);
        vm.prank(dave);
        gov.consent(p, us[0]);
        assertTrue(gov.isApproved(p));                                 // Dave now holds the majority
        vm.prank(ha);
        gov.object(p, us[1]);
        assertTrue(gov.isApproved(p));                                 // the former sole owner is outvoted
    }

    function _consentAs(address who, uint256 pid, uint256[] memory us, uint256 n) internal {
        vm.startPrank(who);
        for (uint256 i = 0; i < n; i++) gov.consent(pid, us[i]);
        vm.stopPrank();
    }
}
