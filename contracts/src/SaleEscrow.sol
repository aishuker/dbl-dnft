// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ISaleEscrow} from "./interfaces/ISaleEscrow.sol";
import {IPropertyRegistry} from "./interfaces/IPropertyRegistry.sol";

/// @title SaleEscrow
/// @notice Sale with atomic settlement (the payment-token option). Must hold NOTARY_ROLE on the PropertyRegistry.
///         1. A notary opens a sale with the terms of the signed private sales agreement.
///         2. The seller accepts these terms and approves this contract for the property token.
///         3. Buyer and bank deposit the price and the fee in the payment token.
///         4. The notary settles: property token to the buyer, price to the seller, fee to the notary, in one
///            transaction. Nothing moves unless everything moves.
///         A cancelled or expired sale returns every deposit to whoever made it.
/// @dev The property token is not locked while a sale is open: the registry escrow is opened and closed inside
///      settle(). If the seller disposes of the property in another way first, settle() fails and deposits are refunded.
///      Payment tokens that take a fee on transfer are not supported.
contract SaleEscrow is AccessControl, ReentrancyGuard, ISaleEscrow {
    using SafeERC20 for IERC20;

    bytes32 public constant NOTARY_ROLE = keccak256("NOTARY_ROLE");

    IPropertyRegistry public immutable registry;

    mapping(uint256 => Sale) private _sales;
    mapping(uint256 => uint256) public openSaleOf;                          // property token => open sale (0 = none)
    mapping(uint256 => mapping(address => uint256)) public depositOf;       // sale => depositor => amount
    uint256 public saleCount;

    constructor(address admin, IPropertyRegistry registry_) {
        registry = registry_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    // ------------------------------------------------------------------ notary: open
    function openSale(uint256 tokenId, address buyer, IERC20 token, uint256 price, uint256 fee, bytes32 psaHash,
                      uint64 deadline) external onlyRole(NOTARY_ROLE) returns (uint256 id)
    {
        address seller = IERC721(address(registry)).ownerOf(tokenId);       // reverts for unknown properties
        if (buyer == address(0) || buyer == seller || address(token) == address(0) || price == 0
            || deadline <= block.timestamp) revert BadTerms();
        if (registry.statusOf(tokenId) != IPropertyRegistry.Status.ACTIVE) revert PropertyNotActive(tokenId);
        if (openSaleOf[tokenId] != 0) revert SaleAlreadyOpen(tokenId, openSaleOf[tokenId]);

        id = ++saleCount;
        _sales[id] = Sale(tokenId, seller, buyer, msg.sender, token, price, fee, psaHash, deadline, 0, false, State.OPEN);
        openSaleOf[tokenId] = id;
        emit SaleOpened(id, tokenId, buyer, seller, msg.sender, address(token), price, fee, psaHash, deadline);
    }

    // ------------------------------------------------------------------ parties
    /// @notice The seller agrees to exactly these terms. The seller must also approve this contract for the token.
    function acceptSale(uint256 saleId) external {
        Sale storage s = _open(saleId);
        if (msg.sender != s.seller) revert NotSeller(saleId, msg.sender);
        s.sellerAccepted = true;
        emit SaleAccepted(saleId, msg.sender);
    }

    /// @notice Anyone can fund a sale (the buyer's deposit, the bank's principal). Each depositor keeps a claim
    ///         on their own money until settlement.
    function deposit(uint256 saleId, uint256 amount) external nonReentrant {
        Sale storage s = _open(saleId);
        if (block.timestamp >= s.deadline) revert DeadlinePassed(saleId);
        uint256 required = s.price + s.fee;
        if (s.funded + amount > required) revert Overfunded(saleId, s.funded + amount - required);
        s.funded += amount;
        depositOf[saleId][msg.sender] += amount;
        s.token.safeTransferFrom(msg.sender, address(this), amount);
        emit Deposited(saleId, msg.sender, amount, s.funded);
    }

    // ------------------------------------------------------------------ notary: settle
    /// @param deedHash hash of the notarial deed, recorded with the registry escrow
    function settle(uint256 saleId, bytes32 deedHash) external nonReentrant {
        Sale storage s = _open(saleId);
        if (msg.sender != s.notary) revert NotSaleNotary(saleId, msg.sender);
        if (block.timestamp >= s.deadline) revert DeadlinePassed(saleId);
        if (!s.sellerAccepted) revert SellerNotAccepted(saleId);
        if (s.funded != s.price + s.fee) revert NotFullyFunded(saleId, s.funded, s.price + s.fee);
        if (IERC721(address(registry)).ownerOf(s.tokenId) != s.seller) revert SellerChanged(saleId);

        s.state = State.SETTLED;
        delete openSaleOf[s.tokenId];

        registry.openEscrow(s.tokenId, s.buyer, deedHash);                  // reverts unless the property is ACTIVE
        IERC721(address(registry)).transferFrom(s.seller, s.buyer, s.tokenId);   // needs the seller's approval
        s.token.safeTransfer(s.seller, s.price);
        if (s.fee != 0) s.token.safeTransfer(s.notary, s.fee);
        emit SaleSettled(saleId, s.tokenId, deedHash);
    }

    // ------------------------------------------------------------------ cancel and refund
    /// @notice The sale's notary can cancel at any time before settlement; anyone can once the deadline has passed.
    function cancel(uint256 saleId) external {
        Sale storage s = _open(saleId);
        if (msg.sender != s.notary && block.timestamp < s.deadline) revert DeadlineNotPassed(saleId);
        s.state = State.CANCELLED;
        delete openSaleOf[s.tokenId];
        emit SaleCancelled(saleId, msg.sender);
    }

    function refund(uint256 saleId) external nonReentrant {
        Sale storage s = _sales[saleId];
        if (s.state == State.NONE) revert UnknownSale(saleId);
        uint256 amount = depositOf[saleId][msg.sender];
        if (s.state != State.CANCELLED || amount == 0) revert NothingToRefund(saleId, msg.sender);
        depositOf[saleId][msg.sender] = 0;
        s.funded -= amount;
        s.token.safeTransfer(msg.sender, amount);
        emit Refunded(saleId, msg.sender, amount);
    }

    // ------------------------------------------------------------------ views
    function getSale(uint256 saleId) external view returns (Sale memory) {
        if (_sales[saleId].state == State.NONE) revert UnknownSale(saleId);
        return _sales[saleId];
    }

    function _open(uint256 saleId) internal view returns (Sale storage s) {
        s = _sales[saleId];
        if (s.state == State.NONE) revert UnknownSale(saleId);
        if (s.state != State.OPEN) revert SaleNotOpen(saleId);
    }
}
