// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PropertyRegistry} from "../src/PropertyRegistry.sol";
import {AttestationHub} from "../src/AttestationHub.sol";
import {IPropertyRegistry} from "../src/interfaces/IPropertyRegistry.sol";
import {IAttestationHub} from "../src/interfaces/IAttestationHub.sol";

contract AttestationHubTest is Test {
    PropertyRegistry reg;
    AttestationHub hub;

    address admin    = makeAddr("admin");
    address oracle   = makeAddr("oracle");
    address assessor = makeAddr("assessor");
    address other    = makeAddr("other assessor");
    address city     = makeAddr("municipality");
    address mallory  = makeAddr("mallory");
    address vve      = makeAddr("owners association");
    address alice    = makeAddr("alice");

    uint256 b;      // building 0363100012061551
    uint256 u1;     // unit 0363010000876128
    uint256 u2;     // unit 0363010000876143

    bytes32 EPC;
    uint64 constant TEN_YEARS = 3650 days;

    function setUp() public {
        vm.warp(1_790_000_000);                                        // a date in 2026
        reg = new PropertyRegistry(admin);
        hub = new AttestationHub(admin, IPropertyRegistry(address(reg)));
        EPC = hub.KIND_ENERGY_LABEL();

        vm.startPrank(admin);
        reg.grantRole(reg.ORACLE_ROLE(), oracle);
        reg.grantRole(reg.UPDATER_ROLE(), address(hub));              // only the hub moves metadata pointers
        hub.grantRole(hub.ASSESSOR_ROLE(), assessor);
        hub.grantRole(hub.ASSESSOR_ROLE(), other);
        hub.grantRole(hub.MUNICIPALITY_ROLE(), city);
        vm.stopPrank();

        vm.startPrank(oracle);
        b  = reg.mintBuilding(vve, "0363100012061551", "bafyB1");
        u1 = reg.mintUnit(alice, "0363010000876128", b, 102, "bafyU1");
        u2 = reg.mintUnit(alice, "0363010000876143", b, 85, "bafyU2");
        vm.stopPrank();
    }

    function _label(string memory cls) internal pure returns (bytes32) {
        return keccak256(abi.encode(cls, "20261005", keccak256("report")));
    }

    // ---------------------------------------------------------------- single attestations
    function test_AttestEnergyLabelMovesPointer() public {
        vm.prank(assessor);
        bytes32 uid = hub.attest(u1, EPC, _label("A"), uint64(block.timestamp) + TEN_YEARS, "bafyU1v2", "bafyU1");

        assertEq(reg.tokenURI(u1), "ipfs://bafyU1v2");
        assertEq(hub.currentOf(u1, EPC), uid);
        assertTrue(hub.isCurrentValid(u1, EPC));
        IAttestationHub.Attestation memory a = hub.getAttestation(uid);
        assertEq(a.issuer, assessor);
        assertEq(a.supersedes, bytes32(0));
    }

    function test_AttestWithoutMovingPointer() public {
        bytes32 permit = hub.KIND_PERMIT();                             // read before prank (prank applies to the next call)
        vm.prank(city);
        hub.attest(b, permit, keccak256("renovation permit"), 0, "", "");
        assertEq(reg.tokenURI(b), "ipfs://bafyB1");                     // unchanged
        assertTrue(hub.isCurrentValid(b, permit));                      // validUntil 0 = no expiry
    }

    function test_RevertWhen_WrongRoleAttests() public {
        vm.prank(city);                                                 // municipality is not an assessor
        vm.expectRevert(abi.encodeWithSelector(IAttestationHub.NotAuthorisedForKind.selector, EPC, city));
        hub.attest(u1, EPC, _label("A"), 0, "", "");

        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(IAttestationHub.NotAuthorisedForKind.selector, EPC, mallory));
        hub.attest(u1, EPC, _label("A"), 0, "", "");
    }

    function test_RevertWhen_UnknownKind() public {
        bytes32 kind = keccak256("SOMETHING_ELSE");
        vm.prank(assessor);
        vm.expectRevert(abi.encodeWithSelector(IAttestationHub.UnknownKind.selector, kind));
        hub.attest(u1, kind, _label("A"), 0, "", "");
    }

    function test_RevertWhen_UnknownToken() public {
        vm.prank(assessor);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.UnknownToken.selector, 42));
        hub.attest(42, EPC, _label("A"), 0, "", "");
    }

    function test_RevertWhen_PointerUpdateIsStale() public {
        vm.prank(assessor);
        hub.attest(u1, EPC, _label("A"), 0, "bafyU1v2", "bafyU1");
        vm.prank(other);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.StaleVersion.selector, u1));
        hub.attest(u1, EPC, _label("B"), 0, "bafyU1v3", "bafyU1");     // built on the old version
    }

    /// Registry replacement (code 2 + code 1) = one superseding attestation here.
    function test_ReplacementSupersedesPrevious() public {
        vm.prank(assessor);
        bytes32 first = hub.attest(u1, EPC, _label("A"), uint64(block.timestamp) + TEN_YEARS, "bafyU1v2", "bafyU1");
        vm.warp(block.timestamp + 1 days);                              // corrected the next day
        vm.prank(assessor);
        bytes32 second = hub.attest(u1, EPC, _label("A"), uint64(block.timestamp) + TEN_YEARS, "bafyU1v3", "bafyU1v2");

        assertEq(hub.currentOf(u1, EPC), second);
        assertEq(hub.getAttestation(second).supersedes, first);
        assertTrue(hub.isValid(first));                                 // history stays, not deleted
        assertTrue(hub.isCurrentValid(u1, EPC));
    }

    /// Expired labels disappear from the registry without a message: validity is checked at read time.
    function test_ExpiryNeedsNoTransaction() public {
        uint64 validUntil = uint64(block.timestamp) + 30 days;
        vm.prank(assessor);
        bytes32 uid = hub.attest(u1, EPC, _label("E"), validUntil, "", "");

        vm.warp(validUntil - 1);
        assertTrue(hub.isCurrentValid(u1, EPC));
        vm.warp(validUntil);                                            // no transaction in between
        assertFalse(hub.isCurrentValid(u1, EPC));
        assertFalse(hub.isValid(uid));
        assertEq(hub.currentOf(u1, EPC), uid);                          // still the latest, just no longer valid
    }

    function test_RevokeByIssuer() public {
        vm.prank(assessor);
        bytes32 uid = hub.attest(u1, EPC, _label("A"), 0, "", "");
        vm.prank(assessor);
        hub.revoke(uid);
        assertFalse(hub.isValid(uid));
        assertFalse(hub.isCurrentValid(u1, EPC));
    }

    function test_RevertWhen_RevokedByOtherAssessor() public {
        vm.prank(assessor);
        bytes32 uid = hub.attest(u1, EPC, _label("A"), 0, "", "");
        vm.prank(other);
        vm.expectRevert(abi.encodeWithSelector(IAttestationHub.NotIssuerOrAdmin.selector, uid, other));
        hub.revoke(uid);
    }

    function test_RevertWhen_RevokedTwice() public {
        vm.prank(assessor);
        bytes32 uid = hub.attest(u1, EPC, _label("A"), 0, "", "");
        vm.prank(admin);
        hub.revoke(uid);                                                // admin may revoke too
        vm.prank(assessor);
        vm.expectRevert(abi.encodeWithSelector(IAttestationHub.AlreadyRevoked.selector, uid));
        hub.revoke(uid);
    }

    // ---------------------------------------------------------------- batches
    function _hashPair(bytes32 a, bytes32 c) internal pure returns (bytes32) {
        return a < c ? keccak256(abi.encode(a, c)) : keccak256(abi.encode(c, a));
    }

    /// Three labels from one issuer on one day: two units of the building + one more unit.
    function _batch() internal view returns (bytes32 root, bytes32[3] memory leaves, uint64 v) {
        v = uint64(block.timestamp) + TEN_YEARS;
        leaves[0] = hub.leafOf(u1, EPC, _label("A"), v);
        leaves[1] = hub.leafOf(u2, EPC, _label("A+"), v);
        leaves[2] = hub.leafOf(b,  EPC, _label("A"), v);
        root = _hashPair(_hashPair(leaves[0], leaves[1]), leaves[2]);
    }

    function test_BatchOneTransactionManyLabels() public {
        (bytes32 root, bytes32[3] memory leaves, uint64 v) = _batch();
        IAttestationHub.MetadataMove[] memory moves = new IAttestationHub.MetadataMove[](1);
        moves[0] = IAttestationHub.MetadataMove(b, "bafyB2", "bafyB1"); // one new version for the building

        vm.prank(assessor);
        bytes32 batchId = hub.attestBatch(EPC, root, 3, moves);

        assertEq(reg.tokenURI(b), "ipfs://bafyB2");
        assertEq(hub.getBatch(batchId).leafCount, 3);

        bytes32[] memory proof = new bytes32[](2);                      // proof for u1: [leaf u2, leaf b]
        proof[0] = leaves[1];
        proof[1] = leaves[2];
        assertTrue(hub.isValidInBatch(batchId, u1, _label("A"), v, proof));

        bytes32[] memory proofB = new bytes32[](1);                     // proof for b: [hash(u1, u2)]
        proofB[0] = _hashPair(leaves[0], leaves[1]);
        assertTrue(hub.isValidInBatch(batchId, b, _label("A"), v, proofB));
    }

    function test_BatchRejectsWrongData() public {
        (bytes32 root, bytes32[3] memory leaves, uint64 v) = _batch();
        vm.prank(assessor);
        bytes32 batchId = hub.attestBatch(EPC, root, 3, new IAttestationHub.MetadataMove[](0));

        bytes32[] memory proof = new bytes32[](2);
        proof[0] = leaves[1];
        proof[1] = leaves[2];
        assertFalse(hub.isValidInBatch(batchId, u1, _label("G"), v, proof));   // claims another class
        assertFalse(hub.isValidInBatch(batchId, u2, _label("A"), v, proof));   // another token
    }

    function test_BatchLabelsExpireAndCanBeRevoked() public {
        (bytes32 root, bytes32[3] memory leaves, uint64 v) = _batch();
        vm.prank(assessor);
        bytes32 batchId = hub.attestBatch(EPC, root, 3, new IAttestationHub.MetadataMove[](0));
        bytes32[] memory proof = new bytes32[](2);
        proof[0] = leaves[1];
        proof[1] = leaves[2];

        vm.warp(v);
        assertFalse(hub.isValidInBatch(batchId, u1, _label("A"), v, proof));   // expired, no transaction
        vm.warp(v - 1);
        vm.prank(assessor);
        hub.revokeBatch(batchId);
        assertFalse(hub.isValidInBatch(batchId, u1, _label("A"), v, proof));   // revoked
    }

    function test_RevertWhen_BatchContainsStaleMove() public {
        (bytes32 root,,) = _batch();
        IAttestationHub.MetadataMove[] memory moves = new IAttestationHub.MetadataMove[](2);
        moves[0] = IAttestationHub.MetadataMove(u1, "bafyU1v2", "bafyU1");
        moves[1] = IAttestationHub.MetadataMove(u2, "bafyU2v2", "wrong");      // outdated
        vm.prank(assessor);
        vm.expectRevert(abi.encodeWithSelector(IPropertyRegistry.StaleVersion.selector, u2));
        hub.attestBatch(EPC, root, 3, moves);
        assertEq(reg.tokenURI(u1), "ipfs://bafyU1");                    // whole batch rolled back
    }

    function test_RevertWhen_WrongRoleBatches() public {
        (bytes32 root,,) = _batch();
        vm.prank(city);
        vm.expectRevert(abi.encodeWithSelector(IAttestationHub.NotAuthorisedForKind.selector, EPC, city));
        hub.attestBatch(EPC, root, 3, new IAttestationHub.MetadataMove[](0));
    }

    // ---------------------------------------------------------------- gas comparison: 60 labels, 2 buildings
    /// The 5 October 2026 burst: one certificate holder, 60 labels, 2 buildings. Batched = 1 transaction.
    function test_Gas_BurstBatched() public {
        IAttestationHub.MetadataMove[] memory moves = new IAttestationHub.MetadataMove[](1);
        moves[0] = IAttestationHub.MetadataMove(b, "bafyB2", "bafyB1");
        vm.prank(assessor);
        hub.attestBatch(EPC, keccak256("root of 60 labels"), 60, moves);
    }

    function test_Gas_SingleAttestation() public {
        vm.prank(assessor);
        hub.attest(u1, EPC, _label("A"), uint64(block.timestamp) + TEN_YEARS, "bafyU1v2", "bafyU1");
    }
}
