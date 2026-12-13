// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title ISaleEscrow
/// @notice Optional sale path with a payment leg: the purchase price is held in a payment token (e.g. an e-money
///         token) and released in the same transaction that moves the property token, on the notary's signal.
///         The plain path (notary opens an escrow on the PropertyRegistry, seller transfers) stays available.
interface ISaleEscrow {
    enum State { NONE, OPEN, SETTLED, CANCELLED }

    struct Sale {
        uint256 tokenId;
        address seller;         // owner of the property token when the sale was opened
        address buyer;
        address notary;         // the notary who opened the sale; only they can settle it
        IERC20 token;           // payment token
        uint256 price;          // paid to the seller
        uint256 fee;            // registration duties and fees, paid to the notary
        bytes32 psaHash;        // hash of the signed private sales agreement
        uint64 deadline;        // settlement only before this time
        uint256 funded;
        bool sellerAccepted;
        State state;
    }

    // ---- events ----
    event SaleOpened(uint256 indexed saleId, uint256 indexed tokenId, address indexed buyer, address seller,
                     address notary, address token, uint256 price, uint256 fee, bytes32 psaHash, uint64 deadline);
    event SaleAccepted(uint256 indexed saleId, address indexed seller);
    event Deposited(uint256 indexed saleId, address indexed from, uint256 amount, uint256 funded);
    event SaleSettled(uint256 indexed saleId, uint256 indexed tokenId, bytes32 deedHash);
    event SaleCancelled(uint256 indexed saleId, address indexed by);
    event Refunded(uint256 indexed saleId, address indexed to, uint256 amount);

    // ---- errors ----
    error UnknownSale(uint256 saleId);
    error SaleNotOpen(uint256 saleId);
    error SaleAlreadyOpen(uint256 tokenId, uint256 saleId);
    error BadTerms();
    error PropertyNotActive(uint256 tokenId);
    error NotSeller(uint256 saleId, address account);
    error NotSaleNotary(uint256 saleId, address account);
    error Overfunded(uint256 saleId, uint256 excess);
    error NotFullyFunded(uint256 saleId, uint256 funded, uint256 required);
    error SellerNotAccepted(uint256 saleId);
    error SellerChanged(uint256 saleId);
    error DeadlinePassed(uint256 saleId);
    error DeadlineNotPassed(uint256 saleId);
    error NothingToRefund(uint256 saleId, address account);

    // ---- notary ----
    function openSale(uint256 tokenId, address buyer, IERC20 token, uint256 price, uint256 fee, bytes32 psaHash,
                      uint64 deadline) external returns (uint256 saleId);
    function settle(uint256 saleId, bytes32 deedHash) external;
    function cancel(uint256 saleId) external;

    // ---- parties ----
    function acceptSale(uint256 saleId) external;
    function deposit(uint256 saleId, uint256 amount) external;
    function refund(uint256 saleId) external;

    // ---- views ----
    function getSale(uint256 saleId) external view returns (Sale memory);
    function openSaleOf(uint256 tokenId) external view returns (uint256 saleId);
    function depositOf(uint256 saleId, address account) external view returns (uint256);
}
