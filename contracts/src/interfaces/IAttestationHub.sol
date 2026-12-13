// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IAttestationHub
/// @notice The only way a property record changes: role-based attestations (energy label, permit, ...),
///         each optionally moving the token's metadata pointer to a new version on IPFS.
///         Single attestations are stored individually; batches store one Merkle root for many attestations.
interface IAttestationHub {
    struct Attestation {
        uint256 tokenId;
        bytes32 kind;         // e.g. keccak256("ENERGY_LABEL")
        bytes32 dataHash;     // hash of the attested data, e.g. keccak256(abi.encode(label, date, reportHash))
        address issuer;
        uint64 issuedAt;
        uint64 validUntil;    // 0 = no expiry; otherwise validity is evaluated at read time
        bytes32 supersedes;   // previous current attestation of this kind for this token (0 if none)
        bool revoked;
    }

    struct Batch {
        bytes32 root;         // Merkle root over the batch's attestations (see leafOf)
        bytes32 kind;
        address issuer;
        uint64 issuedAt;
        uint32 leafCount;
        bool revoked;
    }

    /// @dev One metadata pointer move: the token's metadata version after this attestation or batch.
    struct MetadataMove {
        uint256 tokenId;
        string newCid;
        string expectedCid;
    }

    // ---- events ----
    event KindConfigured(bytes32 indexed kind, bytes32 role);
    event Attested(bytes32 indexed uid, uint256 indexed tokenId, bytes32 indexed kind, address issuer,
                   bytes32 dataHash, uint64 validUntil, bytes32 supersedes, string newCid);
    event Revoked(bytes32 indexed uid, address indexed by);
    event BatchAttested(bytes32 indexed batchId, bytes32 indexed kind, address indexed issuer,
                        bytes32 root, uint32 leafCount, uint256 metadataMoves);
    event BatchRevoked(bytes32 indexed batchId, address indexed by);

    // ---- errors ----
    error UnknownKind(bytes32 kind);
    error NotAuthorisedForKind(bytes32 kind, address account);
    error UnknownAttestation(bytes32 uid);
    error UnknownBatch(bytes32 batchId);
    error AlreadyRevoked(bytes32 id);
    error NotIssuerOrAdmin(bytes32 id, address account);
    error EmptyBatch();
    error InvalidProof(bytes32 batchId);
    error AlreadyAnchored(bytes32 uid);
    error OlderThanCurrent(bytes32 batchId, bytes32 currentUid);

    event AnchoredFromBatch(bytes32 indexed uid, bytes32 indexed batchId, uint256 indexed tokenId);

    // ---- configuration (admin) ----
    function configureKind(bytes32 kind, bytes32 role) external;

    // ---- single attestations ----
    function attest(uint256 tokenId, bytes32 kind, bytes32 dataHash, uint64 validUntil,
                    string calldata newCid, string calldata expectedCid) external returns (bytes32 uid);
    function revoke(bytes32 uid) external;

    // ---- batches ----
    function attestBatch(bytes32 kind, bytes32 root, uint32 leafCount, MetadataMove[] calldata moves)
        external returns (bytes32 batchId);
    function revokeBatch(bytes32 batchId) external;
    function anchorFromBatch(bytes32 batchId, uint256 tokenId, bytes32 dataHash, uint64 validUntil,
                             bytes32[] calldata proof) external returns (bytes32 uid);
    function batchOf(bytes32 uid) external view returns (bytes32 batchId);

    // ---- views ----
    function getAttestation(bytes32 uid) external view returns (Attestation memory);
    function getBatch(bytes32 batchId) external view returns (Batch memory);
    function currentOf(uint256 tokenId, bytes32 kind) external view returns (bytes32 uid);
    function isValid(bytes32 uid) external view returns (bool);
    function isCurrentValid(uint256 tokenId, bytes32 kind) external view returns (bool);
    function leafOf(uint256 tokenId, bytes32 kind, bytes32 dataHash, uint64 validUntil) external pure returns (bytes32);
    function isValidInBatch(bytes32 batchId, uint256 tokenId, bytes32 dataHash, uint64 validUntil,
                            bytes32[] calldata proof) external view returns (bool);
}
