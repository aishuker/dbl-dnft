// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PropertyRegistry} from "../src/PropertyRegistry.sol";
import {AttestationHub} from "../src/AttestationHub.sol";
import {GovernanceModule} from "../src/GovernanceModule.sol";
import {IPropertyRegistry} from "../src/interfaces/IPropertyRegistry.sol";
import {IAttestationHub} from "../src/interfaces/IAttestationHub.sol";
import {IGovernanceModule} from "../src/interfaces/IGovernanceModule.sol";

/// Mixed-ownership building: a housing association owns 2 of 3 units (80 % of shares), a private owner 1 (20 %).
contract GovernanceModuleTest is Test {
    PropertyRegistry reg;
    AttestationHub hub;
    GovernanceModule gov;

    address admin    = makeAddr("admin");
    address oracle   = makeAddr("oracle");
    address notary   = makeAddr("notary");
    address court    = makeAddr("court");
    address executor = makeAddr("registry executor");     // stands in for the registry until it calls markExecuted
    address tenants  = makeAddr("tenants organisation");
    address vve      = makeAddr("owners association");
    address ha       = makeAddr("housing association");
    address po       = makeAddr("private owner");
    address bob      = makeAddr("bob");
    address carol    = makeAddr("carol");
    address mallory  = makeAddr("mallory");

    uint256 bA;           // building with units
    uint256 u1;           // housing association, share 40
    uint256 u2;           // housing association, share 40
    uint256 u3;           // private owner, share 20
    uint256 bB;           // single-family house, Carol, no units
    uint256 bOther;       // another building
    uint256 uOther;       // a unit in the other building

    bytes32 DECON;
    bytes32 SHARED;
    bytes32 RENOVATE;
    bytes32 constant OCCUPANT_ROLE = keccak256("OCCUPANT_REPRESENTATIVE_ROLE");

    function setUp() public {
        vm.warp(1_790_000_000);
        reg = new PropertyRegistry(admin);
        hub = new AttestationHub(admin, IPropertyRegistry(address(reg)));
        gov = new GovernanceModule(admin, IPropertyRegistry(address(reg)), IAttestationHub(address(hub)));
        DECON = gov.ACTION_START_DECONSTRUCTION();
        SHARED = gov.ACTION_SHARED_PARTS();
        RENOVATE = gov.ACTION_RENOVATE_OCCUPIED();

        vm.startPrank(admin);
        reg.grantRole(reg.ORACLE_ROLE(), oracle);
        reg.grantRole(reg.NOTARY_ROLE(), notary);
        reg.grantRole(reg.UPDATER_ROLE(), address(hub));
        gov.grantRole(gov.LEGAL_AUTHORITY_ROLE(), court);
        gov.grantRole(gov.EXECUTOR_ROLE(), executor);
        hub.configureKind(gov.KIND_OCCUPANT_CONSENT(), OCCUPANT_ROLE);
        hub.grantRole(OCCUPANT_ROLE, tenants);
        vm.stopPrank();

        vm.startPrank(oracle);
        bA = reg.mintBuilding(vve, "0363100012061551", "bafyA");
        u1 = reg.mintUnit(ha, "0363010000876128", bA, 40, "bafy1");
        u2 = reg.mintUnit(ha, "0363010000876143", bA, 40, "bafy2");
        u3 = reg.mintUnit(po, "0363010000876150", bA, 20, "bafy3");
        bB = reg.mintBuilding(carol, "0363100012099999", "bafyB");
        bOther = reg.mintBuilding(vve, "0363100012088888", "bafyO");
        uOther = reg.mintUnit(mallory, "0363010000999999", bOther, 50, "bafyUO");
        vm.stopPrank();
    }

    function _units() internal view returns (uint256[] memory us) {
        us = new uint256[](3);
        us[0] = u1; us[1] = u2; us[2] = u3;
    }

    function _propose(bytes32 action) internal returns (uint256 id) {
        vm.prank(ha);
        id = gov.propose(bA, action, keccak256("plan"), _units(), 30 days);
    }

    function _haConsents(uint256 id) internal {
        vm.startPrank(ha);
        gov.consent(id, u1);
        gov.consent(id, u2);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- scenario S3: deconstruction needs all owners
    function test_AllOwnersConsent() public {
        uint256 id = _propose(DECON);
        _haConsents(id);
        assertFalse(gov.isApproved(id));                               // 80 % is not enough for this action
        vm.prank(po);
        gov.consent(id, u3);
        assertTrue(gov.isApproved(id));
    }

    function test_RefusingOwnerBlocksDeconstruction() public {
        uint256 id = _propose(DECON);
        _haConsents(id);
        vm.prank(po);
        gov.object(id, u3);                                            // explicit, visible refusal
        assertEq(uint8(gov.voteOf(id, u3)), uint8(IGovernanceModule.Vote.OBJECT));
        assertFalse(gov.isApproved(id));

        vm.prank(executor);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.NotApproved.selector, id));
        gov.markExecuted(id);
    }

    function test_CourtOverridesRefusal() public {
        uint256 id = _propose(DECON);
        _haConsents(id);
        vm.prank(po);
        gov.object(id, u3);

        vm.prank(court);                                               // outcome of an off-chain procedure
        gov.overrideApprove(id, keccak256("ruling"));
        assertTrue(gov.isApproved(id));

        vm.prank(executor);
        gov.markExecuted(id);
        assertFalse(gov.isApproved(id));                               // an approval is used once
        vm.prank(executor);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.AlreadyExecuted.selector, id));
        gov.markExecuted(id);
    }

    function test_RevertWhen_MajorityOwnerTriesToOverride() public {
        uint256 id = _propose(DECON);
        vm.prank(ha);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.NotOverrideAuthority.selector, id, ha));
        gov.overrideApprove(id, keccak256("we own 80 %"));
    }

    function test_RevertWhen_VotingAfterOverride() public {
        uint256 id = _propose(DECON);
        vm.prank(court);
        gov.overrideApprove(id, keccak256("ruling"));
        vm.prank(po);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.VotingClosed.selector, id));
        gov.object(id, u3);
    }

    // ---------------------------------------------------------------- weighted majority for shared parts
    function test_MajorityDecidesSharedParts() public {
        uint256 id = _propose(SHARED);
        _haConsents(id);                                               // 80 % > 50 %
        assertTrue(gov.isApproved(id));
    }

    function test_MinorityCannotDecideSharedParts() public {
        uint256 id = _propose(SHARED);
        vm.prank(po);
        gov.consent(id, u3);                                           // 20 %
        assertFalse(gov.isApproved(id));
    }

    function test_RevertWhen_NoOverrideForSharedParts() public {
        uint256 id = _propose(SHARED);
        vm.prank(court);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.NoOverridePossible.selector, id));
        gov.overrideApprove(id, keccak256("x"));
    }

    function test_ChangingAVote() public {
        uint256 id = _propose(DECON);
        _haConsents(id);
        vm.startPrank(po);
        gov.object(id, u3);
        assertFalse(gov.isApproved(id));
        gov.consent(id, u3);                                           // changed mind
        vm.stopPrank();
        assertTrue(gov.isApproved(id));
        vm.prank(ha);
        gov.object(id, u1);                                            // and back: consent withdrawn
        assertFalse(gov.isApproved(id));
    }

    // ---------------------------------------------------------------- occupant consent (illustrative)
    function test_RenovationNeedsOccupantConsent() public {
        uint256 id = _propose(RENOVATE);
        _haConsents(id);
        assertFalse(gov.isApproved(id));                               // owners agree, occupants not yet

        bytes32 kind = gov.KIND_OCCUPANT_CONSENT();
        bytes32 h = gov.occupantConsentHash(id);
        vm.prank(tenants);
        hub.attest(bA, kind, h, 0, "", "");
        assertTrue(gov.isApproved(id));
    }

    function test_OccupantConsentForAnotherProposalDoesNotCount() public {
        uint256 id = _propose(RENOVATE);
        _haConsents(id);
        bytes32 kind = gov.KIND_OCCUPANT_CONSENT();
        bytes32 wrong = gov.occupantConsentHash(id + 1);
        vm.prank(tenants);
        hub.attest(bA, kind, wrong, 0, "", "");
        assertFalse(gov.isApproved(id));
    }

    // ---------------------------------------------------------------- who may propose and vote
    function test_ConsentFollowsCurrentOwner() public {
        uint256 id = _propose(DECON);
        vm.prank(notary);
        reg.openEscrow(u3, bob, keccak256("deed"));
        vm.prank(po);
        reg.transferFrom(po, bob, u3);                                 // unit sold during the vote

        vm.prank(po);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.NotOwnerOfUnit.selector, u3, po));
        gov.consent(id, u3);
        vm.prank(bob);
        gov.consent(id, u3);                                           // the new owner votes, with the same weight
        assertEq(gov.getProposal(id).consentedShares, 20);
    }

    function test_RevertWhen_NonOwnerVotes() public {
        uint256 id = _propose(DECON);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.NotOwnerOfUnit.selector, u3, mallory));
        gov.consent(id, u3);
    }

    function test_RevertWhen_VoteAfterDeadline() public {
        uint256 id = _propose(DECON);
        vm.warp(block.timestamp + 31 days);
        vm.prank(po);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.VotingClosed.selector, id));
        gov.consent(id, u3);
    }

    function test_RevertWhen_OutsiderProposes() public {
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.NotEligibleProposer.selector, mallory));
        gov.propose(bA, DECON, keccak256("plan"), _units(), 30 days);
    }

    function test_RevertWhen_UnitListIncomplete() public {
        uint256[] memory us = new uint256[](2);                       // the refusing owner left out
        us[0] = u1; us[1] = u2;
        vm.prank(ha);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.IncompleteUnits.selector, uint64(80), uint64(100)));
        gov.propose(bA, DECON, keccak256("plan"), us, 30 days);
    }

    function test_RevertWhen_UnitFromAnotherBuilding() public {
        uint256[] memory us = new uint256[](3);
        us[0] = u1; us[1] = u2; us[2] = uOther;
        vm.prank(ha);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.UnitNotInBuilding.selector, uOther, bA));
        gov.propose(bA, DECON, keccak256("plan"), us, 30 days);
    }

    function test_RevertWhen_UnitListedTwice() public {
        uint256[] memory us = new uint256[](4);
        us[0] = u1; us[1] = u2; us[2] = u3; us[3] = u1;
        vm.prank(ha);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.DuplicateUnit.selector, u1));
        gov.propose(bA, DECON, keccak256("plan"), us, 30 days);
    }

    function test_RevertWhen_UnknownAction() public {
        bytes32 action = keccak256("PAINT_IT_PINK");
        vm.prank(ha);
        vm.expectRevert(abi.encodeWithSelector(IGovernanceModule.UnknownAction.selector, action));
        gov.propose(bA, action, keccak256("plan"), _units(), 30 days);
    }

    // ---------------------------------------------------------------- single-owner building
    function test_SingleOwnerBuilding() public {
        vm.startPrank(carol);
        uint256 id = gov.propose(bB, DECON, keccak256("plan"), new uint256[](0), 7 days);
        gov.consent(id, bB);                                           // the building owner is the only voter
        vm.stopPrank();
        assertTrue(gov.isApproved(id));
    }

    // ---------------------------------------------------------------- rule table is configurable
    function test_AdminCanChangeRule() public {
        bytes32 authority = gov.LEGAL_AUTHORITY_ROLE();                // read before prank
        vm.prank(admin);
        gov.setRule(DECON, IGovernanceModule.RuleConfig(IGovernanceModule.Rule.WEIGHTED_MAJORITY, 7500,
                                                         authority, bytes32(0)));
        uint256 id = _propose(DECON);
        _haConsents(id);                                               // 80 % > 75 % under the new rule
        assertTrue(gov.isApproved(id));
    }

    function test_RuleIsSnapshottedAtProposal() public {
        uint256 id = _propose(DECON);                                  // created under ALL_OWNERS
        vm.prank(admin);
        gov.setRule(DECON, IGovernanceModule.RuleConfig(IGovernanceModule.Rule.WEIGHTED_MAJORITY, 5000,
                                                         bytes32(0), bytes32(0)));
        _haConsents(id);
        assertFalse(gov.isApproved(id));                               // changing the rule mid-vote has no effect
    }

    function test_RevertWhen_OutsiderChangesRule() public {
        vm.prank(ha);
        vm.expectRevert();
        gov.setRule(DECON, IGovernanceModule.RuleConfig(IGovernanceModule.Rule.WEIGHTED_MAJORITY, 1,
                                                         bytes32(0), bytes32(0)));
    }
}
