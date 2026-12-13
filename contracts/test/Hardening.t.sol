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

/// Regression tests for the flaws found in the November 2026 review: component theft through attach,
/// zero-share units, approvals that never expire, and batch attestations that could not become current.
contract HardeningTest is Test {
    PropertyRegistry reg;
    AttestationHub hub;
    ComponentToken comp;
    Composition cmp;
    GovernanceModule gov;

    address admin        = makeAddr("admin");
    address oracle       = makeAddr("oracle");
    address notary       = makeAddr("notary");
    address municipality = makeAddr("municipality");
    address assessor     = makeAddr("assessor");
    address court        = makeAddr("court");
    address manufacturer = makeAddr("manufacturer");
    address contractor   = makeAddr("contractor");
    address alice        = makeAddr("alice");
    address bob          = makeAddr("bob");
    address mallory      = makeAddr("mallory");

    uint256 houseA;          // Alice
    uint256 houseM;          // Mallory
    uint256 window;          // held by the contractor
    bytes32 kindLabel;
    bytes32 kindDemolition;
    bytes32 actionDeconstruct;

    function setUp() public {
        vm.warp(1_790_000_000);
        reg  = new PropertyRegistry(admin);
        hub  = new AttestationHub(admin, IPropertyRegistry(address(reg)));
        comp = new ComponentToken(admin);
        cmp  = new Composition(admin, IPropertyRegistry(address(reg)), IComponentToken(address(comp)));
        gov  = new GovernanceModule(admin, IPropertyRegistry(address(reg)), IAttestationHub(address(hub)));
        kindLabel = hub.KIND_ENERGY_LABEL();
        kindDemolition = hub.KIND_DEMOLITION_PERMIT();
        actionDeconstruct = gov.ACTION_START_DECONSTRUCTION();

        vm.startPrank(admin);
        reg.setLinks(address(gov), address(hub), address(cmp));
        reg.grantRole(reg.ORACLE_ROLE(), oracle);
        reg.grantRole(reg.NOTARY_ROLE(), notary);
        reg.grantRole(reg.UPDATER_ROLE(), address(hub));
        hub.grantRole(hub.MUNICIPALITY_ROLE(), municipality);
        hub.grantRole(hub.ASSESSOR_ROLE(), assessor);
        gov.grantRole(gov.EXECUTOR_ROLE(), address(reg));
        gov.grantRole(gov.LEGAL_AUTHORITY_ROLE(), court);
        comp.setComposition(address(cmp));
        comp.grantRole(comp.MINTER_ROLE(), manufacturer);
        vm.stopPrank();

        vm.startPrank(oracle);
        houseA = reg.mintBuilding(alice, "0363100012061551", "bafyA");
        houseM = reg.mintBuilding(mallory, "0363100012099999", "bafyM");
        vm.stopPrank();

        vm.prank(manufacturer);
        window = comp.mint(contractor, "window-W03", "bafyWindow");
    }

    // ================================================================ Composition: holder consent is per property
    /// The contractor approves the Composition contract to install the window in Alice's house.
    /// Mallory, who owns another house, must not be able to pull it into hers.
    function test_RevertWhen_ApprovedComponentPulledIntoAnotherProperty() public {
        vm.prank(contractor);
        comp.approve(address(cmp), window);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NoHolderConsent.selector, window, houseM));
        cmp.attach(window, houseM);
        assertEq(comp.ownerOf(window), contractor);
    }

    function test_RevertWhen_BlanketApprovalUsedByAnotherOwner() public {
        vm.prank(contractor);
        comp.setApprovalForAll(address(cmp), true);              // a contractor who installs often
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NoHolderConsent.selector, window, houseM));
        cmp.attach(window, houseM);
    }

    /// The other direction of the installation: the holder offers, the property owner attaches.
    function test_OwnerAttachesOfferedComponent() public {
        vm.startPrank(contractor);
        comp.approve(address(cmp), window);
        cmp.offerComponent(window, houseA);
        vm.stopPrank();

        vm.prank(mallory);                                       // the offer names Alice's house only
        vm.expectRevert(abi.encodeWithSelector(IComposition.NoHolderConsent.selector, window, houseM));
        cmp.attach(window, houseM);

        vm.prank(alice);
        cmp.attach(window, houseA);
        assertEq(cmp.parentOf(window), houseA);
        assertEq(cmp.offeredTo(window, contractor), 0);          // used once
    }

    function test_RevertWhen_NonHolderOffers() public {
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NotComponentHolder.selector, window, mallory));
        cmp.offerComponent(window, houseM);
    }

    /// An offer is keyed by the holder who made it: it does not bind the next holder.
    function test_OfferLapsesWhenComponentChangesHands() public {
        vm.startPrank(contractor);
        cmp.offerComponent(window, houseM);
        comp.transferFrom(contractor, bob, window);
        vm.stopPrank();
        vm.prank(bob);
        comp.approve(address(cmp), window);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(IComposition.NoHolderConsent.selector, window, houseM));
        cmp.attach(window, houseM);
    }

    // ================================================================ PropertyRegistry
    function test_RevertWhen_UnitHasZeroShare() public {
        vm.prank(oracle);
        vm.expectRevert(IPropertyRegistry.ZeroShare.selector);
        reg.mintUnit(bob, "0363010000000009", houseA, 0, "bafyU");
    }

    function test_RevertWhen_LinksSetToZero() public {
        PropertyRegistry fresh = new PropertyRegistry(admin);
        vm.prank(admin);
        vm.expectRevert(IPropertyRegistry.ZeroAddress.selector);
        fresh.setLinks(address(0), address(hub), address(cmp));
    }

    // ================================================================ GovernanceModule: approvals expire
    function _approvedProposal() internal returns (uint256 id) {
        vm.startPrank(alice);
        id = gov.propose(houseA, actionDeconstruct, keccak256("plan"), new uint256[](0), 30 days);
        gov.consent(id, houseA);
        vm.stopPrank();
        assertTrue(gov.isApproved(id));
    }

    function test_ApprovalLapsesAfterExecutionWindow() public {
        uint256 id = _approvedProposal();
        vm.prank(municipality);
        hub.attest(houseA, kindDemolition, keccak256("permit"), 0, "", "");

        vm.warp(block.timestamp + 30 days + 180 days);
        assertFalse(gov.isApproved(id));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.NotApproved.selector, id));
        reg.startDeconstruction(houseA, id);
    }

    function test_ApprovalUsableWithinExecutionWindow() public {
        uint256 id = _approvedProposal();
        vm.prank(municipality);
        hub.attest(houseA, kindDemolition, keccak256("permit"), 0, "", "");
        vm.warp(block.timestamp + 30 days + 180 days - 1);
        vm.prank(alice);
        reg.startDeconstruction(houseA, id);
        assertEq(uint8(reg.statusOf(houseA)), uint8(IPropertyRegistry.Status.DECONSTRUCTION));
    }

    /// A court decision that arrives after the original window starts a window of its own.
    function test_OverrideStartsItsOwnWindow() public {
        vm.prank(alice);
        uint256 id = gov.propose(houseA, actionDeconstruct, keccak256("plan"), new uint256[](0), 30 days);
        vm.warp(block.timestamp + 400 days);
        assertFalse(gov.isApproved(id));
        vm.prank(court);
        gov.overrideApprove(id, keccak256("judgment"));
        assertTrue(gov.isApproved(id));
        vm.warp(block.timestamp + 180 days);
        assertFalse(gov.isApproved(id));
    }

    // ================================================================ AttestationHub: batches and supersession
    function _pair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    /// A batch of two attestations of one kind; returns the batch id and the proof for the first leaf.
    function _batch(address issuer, bytes32 kind, uint256 tokenA, bytes32 hashA, uint256 tokenB, bytes32 hashB)
        internal returns (bytes32 batchId, bytes32[] memory proofA)
    {
        bytes32 la = hub.leafOf(tokenA, kind, hashA, 0);
        bytes32 lb = hub.leafOf(tokenB, kind, hashB, 0);
        vm.prank(issuer);
        batchId = hub.attestBatch(kind, _pair(la, lb), 2, new IAttestationHub.MetadataMove[](0));
        proofA = new bytes32[](1);
        proofA[0] = lb;
    }

    /// A demolition permit issued in a batch must be able to count for the lifecycle.
    function test_BatchAttestationBecomesCurrentWhenAnchored() public {
        (bytes32 batchId, bytes32[] memory proof) =
            _batch(municipality, kindDemolition, houseA, keccak256("permit A"), houseM, keccak256("permit M"));
        assertFalse(hub.isCurrentValid(houseA, kindDemolition));          // in a batch, but not yet current

        vm.prank(bob);                                                    // anyone with the proof
        bytes32 uid = hub.anchorFromBatch(batchId, houseA, keccak256("permit A"), 0, proof);

        assertTrue(hub.isCurrentValid(houseA, kindDemolition));
        IAttestationHub.Attestation memory a = hub.getAttestation(uid);
        assertEq(a.issuer, municipality);                                 // the batch's issuer, not the caller
        assertEq(hub.batchOf(uid), batchId);
    }

    function test_AnchoredBatchAttestationSupersedesEarlierLabel() public {
        vm.prank(assessor);
        bytes32 first = hub.attest(houseA, kindLabel, keccak256("label C"), 0, "", "");
        vm.warp(block.timestamp + 1 days);
        (bytes32 batchId, bytes32[] memory proof) =
            _batch(assessor, kindLabel, houseA, keccak256("label A"), houseM, keccak256("label B"));
        bytes32 uid = hub.anchorFromBatch(batchId, houseA, keccak256("label A"), 0, proof);
        assertEq(hub.currentOf(houseA, kindLabel), uid);
        assertEq(hub.getAttestation(uid).supersedes, first);
    }

    /// An old batch must not be usable to roll a record back to a replaced label.
    function test_RevertWhen_OldBatchAnchoredOverNewerAttestation() public {
        (bytes32 batchId, bytes32[] memory proof) =
            _batch(assessor, kindLabel, houseA, keccak256("label G"), houseM, keccak256("label B"));
        vm.warp(block.timestamp + 1 days);
        vm.prank(assessor);
        bytes32 newer = hub.attest(houseA, kindLabel, keccak256("label A"), 0, "", "");

        vm.expectRevert(abi.encodeWithSelector(IAttestationHub.OlderThanCurrent.selector, batchId, newer));
        hub.anchorFromBatch(batchId, houseA, keccak256("label G"), 0, proof);
        assertEq(hub.currentOf(houseA, kindLabel), newer);
    }

    function test_RevertWhen_AnchoredTwice() public {
        (bytes32 batchId, bytes32[] memory proof) =
            _batch(assessor, kindLabel, houseA, keccak256("label A"), houseM, keccak256("label B"));
        bytes32 uid = hub.anchorFromBatch(batchId, houseA, keccak256("label A"), 0, proof);
        vm.expectRevert(abi.encodeWithSelector(IAttestationHub.AlreadyAnchored.selector, uid));
        hub.anchorFromBatch(batchId, houseA, keccak256("label A"), 0, proof);
    }

    function test_RevertWhen_AnchorWithWrongData() public {
        (bytes32 batchId, bytes32[] memory proof) =
            _batch(assessor, kindLabel, houseA, keccak256("label A"), houseM, keccak256("label B"));
        vm.expectRevert(abi.encodeWithSelector(IAttestationHub.InvalidProof.selector, batchId));
        hub.anchorFromBatch(batchId, houseA, keccak256("label A++++"), 0, proof);
    }

    function test_RevokingBatchInvalidatesAnchoredAttestation() public {
        (bytes32 batchId, bytes32[] memory proof) =
            _batch(municipality, kindDemolition, houseA, keccak256("permit A"), houseM, keccak256("permit M"));
        hub.anchorFromBatch(batchId, houseA, keccak256("permit A"), 0, proof);
        assertTrue(hub.isCurrentValid(houseA, kindDemolition));
        vm.prank(municipality);
        hub.revokeBatch(batchId);
        assertFalse(hub.isCurrentValid(houseA, kindDemolition));
    }
}
