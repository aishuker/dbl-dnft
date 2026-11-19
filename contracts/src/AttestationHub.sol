// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {IAttestationHub} from "./interfaces/IAttestationHub.sol";
import {IPropertyRegistry} from "./interfaces/IPropertyRegistry.sol";

/// @title AttestationHub
/// @notice Records attestations about property tokens and moves their metadata pointer.
///         Must hold UPDATER_ROLE on the PropertyRegistry.
///         - A new attestation of the same kind supersedes the previous one (a replacement is one operation).
///         - Expiry needs no transaction: validity is checked against validUntil when reading.
///         - Batches anchor one Merkle root per issuer and day; each attestation stays provable.
contract AttestationHub is AccessControl, IAttestationHub {
    // attestation kinds used in the prototype
    bytes32 public constant KIND_ENERGY_LABEL      = keccak256("ENERGY_LABEL");
    bytes32 public constant KIND_PERMIT            = keccak256("PERMIT");
    bytes32 public constant KIND_DEMOLITION_PERMIT = keccak256("DEMOLITION_PERMIT");
    bytes32 public constant KIND_INSPECTION        = keccak256("INSPECTION");

    // issuer roles
    bytes32 public constant ASSESSOR_ROLE     = keccak256("ASSESSOR_ROLE");
    bytes32 public constant MUNICIPALITY_ROLE = keccak256("MUNICIPALITY_ROLE");
    bytes32 public constant RECLAIMER_ROLE    = keccak256("RECLAIMER_ROLE");

    IPropertyRegistry public immutable registry;

    mapping(bytes32 => bytes32) public roleForKind;                       // kind => issuer role (0 = unknown kind)
    mapping(bytes32 => Attestation) private _attestations;                // uid => attestation
    mapping(uint256 => mapping(bytes32 => bytes32)) private _current;     // token => kind => current uid
    mapping(bytes32 => Batch) private _batches;                           // batchId => batch
    mapping(bytes32 => bytes32) public batchOf;                           // uid => batch it was anchored from (0 = single)
    mapping(bytes32 => mapping(bytes32 => bytes32)) private _anchored;    // batchId => leaf => uid
    uint256 private _nonce;                                               // makes every uid unique

    constructor(address admin, IPropertyRegistry registry_) {
        registry = registry_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _setKind(KIND_ENERGY_LABEL, ASSESSOR_ROLE);
        _setKind(KIND_PERMIT, MUNICIPALITY_ROLE);
        _setKind(KIND_DEMOLITION_PERMIT, MUNICIPALITY_ROLE);
        _setKind(KIND_INSPECTION, RECLAIMER_ROLE);
    }

    // ------------------------------------------------------------------ configuration
    function configureKind(bytes32 kind, bytes32 role) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setKind(kind, role);
    }

    function _setKind(bytes32 kind, bytes32 role) internal {
        roleForKind[kind] = role;
        emit KindConfigured(kind, role);
    }

    modifier onlyIssuerOf(bytes32 kind) {
        bytes32 role = roleForKind[kind];
        if (role == bytes32(0)) revert UnknownKind(kind);
        if (!hasRole(role, msg.sender)) revert NotAuthorisedForKind(kind, msg.sender);
        _;
    }

    // ------------------------------------------------------------------ single attestations
    /// @param newCid empty string = record the attestation without moving the metadata pointer
    function attest(uint256 tokenId, bytes32 kind, bytes32 dataHash, uint64 validUntil,
                    string calldata newCid, string calldata expectedCid)
        external onlyIssuerOf(kind) returns (bytes32 uid)
    {
        _requireNotDemolished(tokenId);
        uid = keccak256(abi.encode(block.chainid, address(this), ++_nonce));
        bytes32 previous = _current[tokenId][kind];
        _attestations[uid] = Attestation(tokenId, kind, dataHash, msg.sender, uint64(block.timestamp),
                                         validUntil, previous, false);
        _current[tokenId][kind] = uid;

        if (bytes(newCid).length != 0) {
            registry.setMetadata(tokenId, newCid, expectedCid);   // reverts on an outdated version
        }
        emit Attested(uid, tokenId, kind, msg.sender, dataHash, validUntil, previous, newCid);
    }

    /// @notice Withdraws an attestation (rare in practice: 0.4 % of registry messages).
    function revoke(bytes32 uid) external {
        Attestation storage a = _attestations[uid];
        if (a.issuer == address(0)) revert UnknownAttestation(uid);
        if (a.revoked) revert AlreadyRevoked(uid);
        if (msg.sender != a.issuer && !hasRole(DEFAULT_ADMIN_ROLE, msg.sender)) revert NotIssuerOrAdmin(uid, msg.sender);
        a.revoked = true;
        emit Revoked(uid, msg.sender);
    }

    // ------------------------------------------------------------------ batches
    /// @notice One transaction for many attestations of one kind by one issuer (e.g. per issuer and day).
    ///         `moves` holds one metadata pointer move per property whose metadata version changes.
    function attestBatch(bytes32 kind, bytes32 root, uint32 leafCount, MetadataMove[] calldata moves)
        external onlyIssuerOf(kind) returns (bytes32 batchId)
    {
        if (leafCount == 0 || root == bytes32(0)) revert EmptyBatch();
        batchId = keccak256(abi.encode(block.chainid, address(this), ++_nonce, root));
        _batches[batchId] = Batch(root, kind, msg.sender, uint64(block.timestamp), leafCount, false);

        for (uint256 i = 0; i < moves.length; i++) {
            registry.setMetadata(moves[i].tokenId, moves[i].newCid, moves[i].expectedCid);
        }
        emit BatchAttested(batchId, kind, msg.sender, root, leafCount, moves.length);
    }

    /// @notice Makes one attestation of a batch the current attestation of its token, so that it supersedes the
    ///         previous one and counts for isCurrentValid (e.g. a demolition permit issued in a batch).
    ///         Anyone can call it with a valid proof; the issuer and date are those of the batch.
    ///         A batch attestation cannot displace an attestation issued after the batch, nor be anchored twice.
    function anchorFromBatch(bytes32 batchId, uint256 tokenId, bytes32 dataHash, uint64 validUntil,
                             bytes32[] calldata proof) external returns (bytes32 uid)
    {
        Batch storage b = _batches[batchId];
        if (b.issuer == address(0)) revert UnknownBatch(batchId);
        if (b.revoked) revert AlreadyRevoked(batchId);
        _requireNotDemolished(tokenId);
        bytes32 leaf = leafOf(tokenId, b.kind, dataHash, validUntil);
        if (!MerkleProof.verifyCalldata(proof, b.root, leaf)) revert InvalidProof(batchId);
        if (_anchored[batchId][leaf] != bytes32(0)) revert AlreadyAnchored(_anchored[batchId][leaf]);

        bytes32 previous = _current[tokenId][b.kind];
        if (previous != bytes32(0) && _attestations[previous].issuedAt > b.issuedAt) {
            revert OlderThanCurrent(batchId, previous);
        }
        uid = keccak256(abi.encode(block.chainid, address(this), ++_nonce));
        _attestations[uid] = Attestation(tokenId, b.kind, dataHash, b.issuer, b.issuedAt, validUntil, previous, false);
        _current[tokenId][b.kind] = uid;
        batchOf[uid] = batchId;
        _anchored[batchId][leaf] = uid;
        emit Attested(uid, tokenId, b.kind, b.issuer, dataHash, validUntil, previous, "");
        emit AnchoredFromBatch(uid, batchId, tokenId);
    }

    function revokeBatch(bytes32 batchId) external {
        Batch storage b = _batches[batchId];
        if (b.issuer == address(0)) revert UnknownBatch(batchId);
        if (b.revoked) revert AlreadyRevoked(batchId);
        if (msg.sender != b.issuer && !hasRole(DEFAULT_ADMIN_ROLE, msg.sender)) revert NotIssuerOrAdmin(batchId, msg.sender);
        b.revoked = true;
        emit BatchRevoked(batchId, msg.sender);
    }

    // ------------------------------------------------------------------ views
    function getAttestation(bytes32 uid) external view returns (Attestation memory) {
        if (_attestations[uid].issuer == address(0)) revert UnknownAttestation(uid);
        return _attestations[uid];
    }

    function getBatch(bytes32 batchId) external view returns (Batch memory) {
        if (_batches[batchId].issuer == address(0)) revert UnknownBatch(batchId);
        return _batches[batchId];
    }

    function currentOf(uint256 tokenId, bytes32 kind) external view returns (bytes32) {
        return _current[tokenId][kind];
    }

    /// @notice Not revoked and not expired. Superseded attestations stay valid as history; use isCurrentValid.
    function isValid(bytes32 uid) public view returns (bool) {
        Attestation storage a = _attestations[uid];
        return a.issuer != address(0) && !a.revoked && _notExpired(a.validUntil)
            && !_batches[batchOf[uid]].revoked;                           // revoking a batch covers what was anchored from it
    }

    /// @notice Does the token currently hold a valid attestation of this kind (e.g. a valid energy label)?
    function isCurrentValid(uint256 tokenId, bytes32 kind) external view returns (bool) {
        return isValid(_current[tokenId][kind]);
    }

    /// @notice Leaf format for batches: double-hashed, compatible with OpenZeppelin's MerkleProof / merkle-tree.
    function leafOf(uint256 tokenId, bytes32 kind, bytes32 dataHash, uint64 validUntil) public pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(tokenId, kind, dataHash, validUntil))));
    }

    /// @notice Proves that an attestation was issued in a batch and is neither revoked nor expired.
    ///         It does not prove that it is still the current one: use anchorFromBatch + isCurrentValid for that.
    function isValidInBatch(bytes32 batchId, uint256 tokenId, bytes32 dataHash, uint64 validUntil,
                            bytes32[] calldata proof) external view returns (bool) {
        Batch storage b = _batches[batchId];
        if (b.issuer == address(0) || b.revoked || !_notExpired(validUntil)) return false;
        return MerkleProof.verifyCalldata(proof, b.root, leafOf(tokenId, b.kind, dataHash, validUntil));
    }

    // ------------------------------------------------------------------ internals
    function _notExpired(uint64 validUntil) internal view returns (bool) {
        return validUntil == 0 || block.timestamp < validUntil;
    }

    function _requireNotDemolished(uint256 tokenId) internal view {
        IPropertyRegistry.Status s = registry.statusOf(tokenId);          // reverts for unknown tokens
        if (s == IPropertyRegistry.Status.DEMOLISHED) revert IPropertyRegistry.WrongStatus(tokenId, s);
    }
}
