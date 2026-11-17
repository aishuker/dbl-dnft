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

/// Scenario S3: demolition of a mixed-ownership building with a refusing owner, end to end, all five contracts.
contract LifecycleTest is Test {
    PropertyRegistry reg;
    AttestationHub hub;
    ComponentToken comp;
    Composition cmp;
    GovernanceModule gov;

    address admin     = makeAddr("admin");
    address oracle    = makeAddr("registry oracle");
    address notary    = makeAddr("notary");
    address city      = makeAddr("municipality");
    address court     = makeAddr("court");
    address surveyor  = makeAddr("surveyor");
    address reclaimer = makeAddr("reclaim company");
    address vve       = makeAddr("owners association");
    address ha        = makeAddr("housing association");
    address po        = makeAddr("private owner");
    address carol     = makeAddr("carol");
    address mallory   = makeAddr("mallory");

    uint256 bA;
    uint256 u1;
    uint256 u2;
    uint256 u3;
    uint256 bB;           // Carol's house (receives a reclaimed window)
    uint256 beam;         // shared part, held by the building
    uint256 window;       // in the private owner's unit

    function setUp() public {
        vm.warp(1_790_000_000);
        reg  = new PropertyRegistry(admin);
        hub  = new AttestationHub(admin, IPropertyRegistry(address(reg)));
        comp = new ComponentToken(admin);
        cmp  = new Composition(admin, IPropertyRegistry(address(reg)), IComponentToken(address(comp)));
        gov  = new GovernanceModule(admin, IPropertyRegistry(address(reg)), IAttestationHub(address(hub)));

        vm.startPrank(admin);
        reg.setLinks(address(gov), address(hub), address(cmp));
        reg.grantRole(reg.ORACLE_ROLE(), oracle);
        reg.grantRole(reg.NOTARY_ROLE(), notary);
        reg.grantRole(reg.UPDATER_ROLE(), address(hub));
        hub.grantRole(hub.MUNICIPALITY_ROLE(), city);
        comp.setComposition(address(cmp));
        comp.grantRole(comp.MINTER_ROLE(), address(cmp));
        cmp.grantRole(cmp.INVENTORY_ROLE(), surveyor);
        gov.grantRole(gov.LEGAL_AUTHORITY_ROLE(), court);
        gov.grantRole(gov.EXECUTOR_ROLE(), address(reg));
        vm.stopPrank();

        vm.startPrank(oracle);
        bA = reg.mintBuilding(vve, "0363100012061551", "bafyA-v1");
        u1 = reg.mintUnit(ha, "0363010000876128", bA, 40, "bafy1");
        u2 = reg.mintUnit(ha, "0363010000876143", bA, 40, "bafy2");
        u3 = reg.mintUnit(po, "0363010000876150", bA, 20, "bafy3");
        bB = reg.mintBuilding(carol, "0363100012099999", "bafyB");
        vm.stopPrank();

        // survey of the existing building: a roof beam (shared) and a window in the private owner's unit
        vm.prank(vve);
        cmp.approveInstaller(bA, surveyor, uint64(block.timestamp + 30 days));
        vm.prank(po);
        cmp.approveInstaller(u3, surveyor, uint64(block.timestamp + 30 days));
        vm.startPrank(surveyor);
        beam   = cmp.mintInstalled(bA, "roof-beam-B12", "bafyBeam");
        window = cmp.mintInstalled(u3, "window-W03", "bafyWindow");
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- helpers
    function _sortedUnits() internal view returns (uint256[] memory us) {
        us = new uint256[](3);
        us[0] = u1; us[1] = u2; us[2] = u3;
        for (uint256 i = 0; i < 3; i++)                                // demolish() wants ascending order
            for (uint256 j = i + 1; j < 3; j++)
                if (us[j] < us[i]) (us[i], us[j]) = (us[j], us[i]);
    }

    function _proposeDeconstruction() internal returns (uint256 id) {
        uint256[] memory us = new uint256[](3);
        us[0] = u1; us[1] = u2; us[2] = u3;
        bytes32 action = gov.ACTION_START_DECONSTRUCTION();
        vm.prank(ha);
        id = gov.propose(bA, action, keccak256("redevelopment plan"), us, 30 days);
    }

    function _permit() internal {
        bytes32 kind = hub.KIND_DEMOLITION_PERMIT();
        vm.prank(city);
        hub.attest(bA, kind, keccak256("demolition permit 2026-123"), 0, "", "");
    }

    function _approvedWithOverride() internal returns (uint256 id) {
        id = _proposeDeconstruction();
        vm.startPrank(ha);
        gov.consent(id, u1);
        gov.consent(id, u2);
        vm.stopPrank();
        vm.prank(po);
        gov.object(id, u3);
        vm.prank(court);
        gov.overrideApprove(id, keccak256("ruling"));
    }

    function _empty() internal {
        vm.prank(vve);
        cmp.detach(beam, reclaimer);
        vm.prank(po);
        cmp.detach(window, reclaimer);
    }

    // ---------------------------------------------------------------- the full scenario
    function test_S3_DemolitionWithRefusingOwner() public {
        // 1. proposal: housing association consents (80 %), private owner objects
        uint256 id = _proposeDeconstruction();
        vm.startPrank(ha);
        gov.consent(id, u1);
        gov.consent(id, u2);
        vm.stopPrank();
        vm.prank(po);
        gov.object(id, u3);

        // 2. blocked: no approval
        _permit();
        vm.prank(ha);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.NotApproved.selector, id));
        reg.startDeconstruction(bA, id);

        // 3. off-chain legal procedure; the court attests the outcome
        vm.prank(court);
        gov.overrideApprove(id, keccak256("ruling"));

        // 4. deconstruction starts: building and its units are locked for sales and new components
        vm.prank(ha);
        reg.startDeconstruction(bA, id);
        assertEq(uint8(reg.statusOf(bA)), uint8(IPropertyRegistry.Status.DECONSTRUCTION));
        assertEq(uint8(reg.statusOf(u3)), uint8(IPropertyRegistry.Status.DECONSTRUCTION));

        // 5. components leave the building: shared beam by the owners' association, window by its unit owner
        _empty();
        assertEq(cmp.childCount(bA), 0);
        assertEq(cmp.childCount(u3), 0);

        // 6. the registry oracle confirms demolition with a final metadata version
        vm.prank(oracle);
        reg.demolish(bA, _sortedUnits(), "bafyA-final", "bafyA-v1");
        assertEq(uint8(reg.statusOf(bA)), uint8(IPropertyRegistry.Status.DEMOLISHED));
        assertEq(uint8(reg.statusOf(u1)), uint8(IPropertyRegistry.Status.DEMOLISHED));
        assertEq(reg.tokenURI(bA), "ipfs://bafyA-final");
        assertEq(reg.ownerOf(bA), vve);                                // tokens are kept, not burned

        // 7. the components live on: the window is installed in Carol's house
        vm.prank(carol);
        cmp.approveInstaller(bB, reclaimer, uint64(block.timestamp + 30 days));
        vm.startPrank(reclaimer);
        comp.approve(address(cmp), window);
        cmp.attach(window, bB);
        vm.stopPrank();
        assertEq(cmp.parentOf(window), bB);
    }

    // ---------------------------------------------------------------- deconstruction preconditions
    function test_RevertWhen_NoDemolitionPermit() public {
        uint256 id = _approvedWithOverride();
        vm.prank(ha);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.MissingDemolitionPermit.selector, bA));
        reg.startDeconstruction(bA, id);
    }

    function test_RevertWhen_ProposalIsForAnotherAction() public {
        uint256[] memory us = new uint256[](3);
        us[0] = u1; us[1] = u2; us[2] = u3;
        bytes32 shared = gov.ACTION_SHARED_PARTS();
        vm.prank(ha);
        uint256 id = gov.propose(bA, shared, keccak256("new roof"), us, 30 days);
        vm.startPrank(ha);
        gov.consent(id, u1);
        gov.consent(id, u2);                                           // approved, but for shared parts
        vm.stopPrank();
        _permit();
        vm.prank(ha);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.ProposalMismatch.selector, id, bA));
        reg.startDeconstruction(bA, id);
    }

    function test_RevertWhen_OutsiderStartsDeconstruction() public {
        uint256 id = _approvedWithOverride();
        _permit();
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.NotOwnerOrProposer.selector, bA, mallory));
        reg.startDeconstruction(bA, id);
    }

    // ---------------------------------------------------------------- locked during deconstruction
    function test_NoSalesOrNewComponentsDuringDeconstruction() public {
        uint256 id = _approvedWithOverride();
        _permit();
        vm.prank(ha);
        reg.startDeconstruction(bA, id);

        vm.prank(notary);                                              // no new sale of a unit
        vm.expectRevert(abi.encodeWithSelector(
            IPropertyRegistry.WrongStatus.selector, u1, IPropertyRegistry.Status.DECONSTRUCTION));
        reg.openEscrow(u1, carol, keccak256("deed"));

        vm.prank(surveyor);                                            // no new component
        vm.expectRevert(abi.encodeWithSelector(
            IComposition.PropertyNotAvailable.selector, u1, IPropertyRegistry.Status.DECONSTRUCTION));
        cmp.mintInstalled(u1, "kitchen-K1", "bafyK");
    }

    function test_SaleStartedBeforeDeconstructionCannotComplete() public {
        vm.prank(notary);
        reg.openEscrow(u3, carol, keccak256("deed"));                  // escrow opened while still active
        uint256 id = _approvedWithOverride();
        _permit();
        vm.prank(ha);
        reg.startDeconstruction(bA, id);
        vm.prank(po);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.TransferNotAuthorised.selector, u3, carol));
        reg.transferFrom(po, carol, u3);
    }

    // ---------------------------------------------------------------- demolition preconditions
    function test_RevertWhen_ComponentsRemain() public {
        uint256 id = _approvedWithOverride();
        _permit();
        vm.prank(ha);
        reg.startDeconstruction(bA, id);
        vm.prank(vve);
        cmp.detach(beam, reclaimer);                                   // the window is still in unit 3
        vm.prank(oracle);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.ComponentsRemaining.selector, u3, 1));
        reg.demolish(bA, _sortedUnits(), "", "");
    }

    function test_RevertWhen_DemolishWithoutDeconstruction() public {
        vm.prank(oracle);
        vm.expectRevert(abi.encodeWithSelector(
            IPropertyRegistry.WrongStatus.selector, bA, IPropertyRegistry.Status.ACTIVE));
        reg.demolish(bA, _sortedUnits(), "", "");
    }

    function test_RevertWhen_UnitListIncompleteOrUnsorted() public {
        uint256 id = _approvedWithOverride();
        _permit();
        vm.prank(ha);
        reg.startDeconstruction(bA, id);
        _empty();
        uint256[] memory all = _sortedUnits();

        uint256[] memory two = new uint256[](2);
        two[0] = all[0]; two[1] = all[1];
        vm.prank(oracle);
        vm.expectRevert();                                             // IncompleteUnits
        reg.demolish(bA, two, "", "");

        uint256[] memory unsorted = new uint256[](3);
        unsorted[0] = all[2]; unsorted[1] = all[1]; unsorted[2] = all[0];
        vm.prank(oracle);
        vm.expectRevert(IPropertyRegistry.UnitsNotSorted.selector);
        reg.demolish(bA, unsorted, "", "");
    }

    function test_RevertWhen_NonOracleDemolishes() public {
        uint256 id = _approvedWithOverride();
        _permit();
        vm.prank(ha);
        reg.startDeconstruction(bA, id);
        _empty();
        vm.prank(ha);
        vm.expectRevert();                                             // missing ORACLE_ROLE
        reg.demolish(bA, _sortedUnits(), "", "");
    }

    // ---------------------------------------------------------------- frozen after demolition
    function test_DemolishedRecordIsFrozen() public {
        uint256 id = _approvedWithOverride();
        _permit();
        vm.prank(ha);
        reg.startDeconstruction(bA, id);
        _empty();
        vm.prank(oracle);
        reg.demolish(bA, _sortedUnits(), "", "");

        bytes32 permitKind = hub.KIND_PERMIT();
        vm.prank(city);                                                // no new attestations
        vm.expectRevert(abi.encodeWithSelector(
            IPropertyRegistry.WrongStatus.selector, bA, IPropertyRegistry.Status.DEMOLISHED));
        hub.attest(bA, permitKind, keccak256("x"), 0, "", "");

        vm.prank(notary);                                              // no sales
        vm.expectRevert(abi.encodeWithSelector(
            IPropertyRegistry.WrongStatus.selector, u2, IPropertyRegistry.Status.DEMOLISHED));
        reg.openEscrow(u2, carol, keccak256("deed"));

        assertTrue(hub.isCurrentValid(bA, hub.KIND_DEMOLITION_PERMIT()));   // history stays readable
    }

    // ---------------------------------------------------------------- single-owner house
    function test_SingleOwnerHouseDemolition() public {
        bytes32 action = gov.ACTION_START_DECONSTRUCTION();
        vm.startPrank(carol);
        uint256 id = gov.propose(bB, action, keccak256("plan"), new uint256[](0), 7 days);
        gov.consent(id, bB);
        vm.stopPrank();
        bytes32 kind = hub.KIND_DEMOLITION_PERMIT();
        vm.prank(city);
        hub.attest(bB, kind, keccak256("permit"), 0, "", "");
        vm.prank(carol);
        reg.startDeconstruction(bB, id);
        vm.prank(oracle);
        reg.demolish(bB, new uint256[](0), "", "");
        assertEq(uint8(reg.statusOf(bB)), uint8(IPropertyRegistry.Status.DEMOLISHED));
    }
}
