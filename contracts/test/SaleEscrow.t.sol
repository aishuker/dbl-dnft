// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PropertyRegistry} from "../src/PropertyRegistry.sol";
import {ComponentToken} from "../src/ComponentToken.sol";
import {Composition} from "../src/Composition.sol";
import {SaleEscrow} from "../src/SaleEscrow.sol";
import {MockEMT} from "../src/mocks/MockEMT.sol";
import {IPropertyRegistry} from "../src/interfaces/IPropertyRegistry.sol";
import {IComponentToken} from "../src/interfaces/IComponentToken.sol";
import {ISaleEscrow} from "../src/interfaces/ISaleEscrow.sol";

/// Sale with a payment token: price and property token change hands in one transaction, on the notary's signal.
contract SaleEscrowTest is Test {
    PropertyRegistry reg;
    ComponentToken comp;
    Composition cmp;
    SaleEscrow escrow;
    MockEMT eur;

    address admin    = makeAddr("admin");
    address oracle   = makeAddr("oracle");
    address notary   = makeAddr("notary");
    address notary2  = makeAddr("another notary");
    address bank     = makeAddr("mortgage bank");
    address surveyor = makeAddr("surveyor");
    address seller   = makeAddr("bob (seller)");
    address buyer    = makeAddr("alice (buyer)");
    address mallory  = makeAddr("mallory");

    uint256 house;
    uint256 constant PRICE   = 450_000_00;        // euro cents
    uint256 constant FEE     = 12_500_00;
    uint256 constant DEPOSIT = 45_000_00;
    bytes32 constant PSA  = keccak256("signed private sales agreement");
    bytes32 constant DEED = keccak256("notarial deed");
    uint64 deadline;

    function setUp() public {
        vm.warp(1_790_000_000);
        reg    = new PropertyRegistry(admin);
        comp   = new ComponentToken(admin);
        cmp    = new Composition(admin, IPropertyRegistry(address(reg)), IComponentToken(address(comp)));
        escrow = new SaleEscrow(admin, IPropertyRegistry(address(reg)));
        eur    = new MockEMT(admin);
        deadline = uint64(block.timestamp + 120 days);

        vm.startPrank(admin);
        reg.grantRole(reg.ORACLE_ROLE(), oracle);
        reg.grantRole(reg.NOTARY_ROLE(), notary);                 // plain path
        reg.grantRole(reg.NOTARY_ROLE(), address(escrow));        // payment path
        escrow.grantRole(escrow.NOTARY_ROLE(), notary);
        escrow.grantRole(escrow.NOTARY_ROLE(), notary2);
        eur.grantRole(eur.ISSUER_ROLE(), bank);
        comp.setComposition(address(cmp));
        comp.grantRole(comp.MINTER_ROLE(), address(cmp));
        cmp.grantRole(cmp.INVENTORY_ROLE(), surveyor);
        vm.stopPrank();

        vm.prank(oracle);
        house = reg.mintBuilding(seller, "0363100012061551", "bafyHouse");

        vm.startPrank(bank);
        eur.mint(buyer, DEPOSIT);
        eur.mint(bank, PRICE + FEE - DEPOSIT);
        vm.stopPrank();
    }

    function _open() internal returns (uint256 id) {
        vm.prank(notary);
        id = escrow.openSale(house, buyer, IERC20(address(eur)), PRICE, FEE, PSA, deadline);
    }

    function _accept(uint256 id) internal {
        vm.startPrank(seller);
        reg.approve(address(escrow), house);
        escrow.acceptSale(id);
        vm.stopPrank();
    }

    function _fund(uint256 id) internal {
        vm.startPrank(buyer);
        eur.approve(address(escrow), DEPOSIT);
        escrow.deposit(id, DEPOSIT);
        vm.stopPrank();
        vm.startPrank(bank);
        eur.approve(address(escrow), PRICE + FEE - DEPOSIT);
        escrow.deposit(id, PRICE + FEE - DEPOSIT);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- settlement
    function test_AtomicSettlement() public {
        uint256 id = _open();
        _accept(id);
        _fund(id);
        assertEq(eur.balanceOf(address(escrow)), PRICE + FEE);
        assertEq(reg.ownerOf(house), seller);                     // nothing has moved yet

        vm.prank(notary);
        escrow.settle(id, DEED);

        assertEq(reg.ownerOf(house), buyer);
        assertEq(eur.balanceOf(seller), PRICE);
        assertEq(eur.balanceOf(notary), FEE);
        assertEq(eur.balanceOf(address(escrow)), 0);
        assertEq(uint8(reg.statusOf(house)), uint8(IPropertyRegistry.Status.ACTIVE));
        assertEq(uint8(escrow.getSale(id).state), uint8(ISaleEscrow.State.SETTLED));
        assertEq(escrow.openSaleOf(house), 0);
    }

    /// The components of the house follow the sale, as on the plain path.
    function test_ComponentsFollowTheSettlement() public {
        vm.prank(seller);
        cmp.approveInstaller(house, surveyor, uint64(block.timestamp + 1 days));
        vm.prank(surveyor);
        uint256 door = cmp.mintInstalled(house, "door-D01", "bafyDoor");

        uint256 id = _open();
        _accept(id);
        _fund(id);
        vm.prank(notary);
        escrow.settle(id, DEED);

        vm.prank(buyer);
        cmp.detach(door, buyer);
        assertEq(comp.ownerOf(door), buyer);
    }

    function test_RevertWhen_NotFullyFunded() public {
        uint256 id = _open();
        _accept(id);
        vm.startPrank(buyer);
        eur.approve(address(escrow), DEPOSIT);
        escrow.deposit(id, DEPOSIT);
        vm.stopPrank();
        vm.prank(notary);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.NotFullyFunded.selector, id, DEPOSIT, PRICE + FEE));
        escrow.settle(id, DEED);
    }

    function test_RevertWhen_SellerHasNotAccepted() public {
        uint256 id = _open();
        vm.prank(seller);
        reg.approve(address(escrow), house);                      // token approval alone is not acceptance of the terms
        _fund(id);
        vm.prank(notary);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.SellerNotAccepted.selector, id));
        escrow.settle(id, DEED);
    }

    function test_RevertWhen_SellerWithholdsTheToken() public {
        uint256 id = _open();
        vm.prank(seller);
        escrow.acceptSale(id);                                    // accepted, but no token approval
        _fund(id);
        vm.prank(notary);
        vm.expectRevert();                                        // ERC721InsufficientApproval: nothing moves
        escrow.settle(id, DEED);
        assertEq(eur.balanceOf(address(escrow)), PRICE + FEE);    // money still in escrow, refundable
        assertEq(reg.ownerOf(house), seller);
    }

    function test_RevertWhen_AnotherNotarySettles() public {
        uint256 id = _open();
        _accept(id);
        _fund(id);
        vm.prank(notary2);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.NotSaleNotary.selector, id, notary2));
        escrow.settle(id, DEED);
    }

    function test_RevertWhen_SettledAfterDeadline() public {
        uint256 id = _open();
        _accept(id);
        _fund(id);
        vm.warp(deadline);
        vm.prank(notary);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.DeadlinePassed.selector, id));
        escrow.settle(id, DEED);
    }

    function test_RevertWhen_SettledTwice() public {
        uint256 id = _open();
        _accept(id);
        _fund(id);
        vm.startPrank(notary);
        escrow.settle(id, DEED);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.SaleNotOpen.selector, id));
        escrow.settle(id, DEED);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- opening
    function test_RevertWhen_NonNotaryOpens() public {
        vm.prank(mallory);
        vm.expectRevert();
        escrow.openSale(house, mallory, IERC20(address(eur)), 1, 0, PSA, deadline);
    }

    function test_RevertWhen_SecondSaleForSameProperty() public {
        uint256 id = _open();
        vm.prank(notary2);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.SaleAlreadyOpen.selector, house, id));
        escrow.openSale(house, mallory, IERC20(address(eur)), PRICE, FEE, PSA, deadline);
    }

    function test_RevertWhen_BadTerms() public {
        vm.startPrank(notary);
        vm.expectRevert(ISaleEscrow.BadTerms.selector);           // buyer is the seller
        escrow.openSale(house, seller, IERC20(address(eur)), PRICE, FEE, PSA, deadline);
        vm.expectRevert(ISaleEscrow.BadTerms.selector);           // no price
        escrow.openSale(house, buyer, IERC20(address(eur)), 0, FEE, PSA, deadline);
        vm.expectRevert(ISaleEscrow.BadTerms.selector);           // deadline in the past
        escrow.openSale(house, buyer, IERC20(address(eur)), PRICE, FEE, PSA, uint64(block.timestamp));
        vm.stopPrank();
    }

    function test_RevertWhen_Overfunded() public {
        uint256 id = _open();
        vm.startPrank(bank);
        eur.mint(bank, 1_000_00);
        eur.approve(address(escrow), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.Overfunded.selector, id, 1));
        escrow.deposit(id, PRICE + FEE + 1);
        vm.stopPrank();
    }

    function test_RevertWhen_StrangerAccepts() public {
        uint256 id = _open();
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.NotSeller.selector, id, mallory));
        escrow.acceptSale(id);
    }

    // ---------------------------------------------------------------- cancel and refund
    function test_CancelRefundsEveryDepositor() public {
        uint256 id = _open();
        _accept(id);
        _fund(id);
        vm.prank(notary);
        escrow.cancel(id);

        vm.prank(buyer);
        escrow.refund(id);
        vm.prank(bank);
        escrow.refund(id);
        assertEq(eur.balanceOf(buyer), DEPOSIT);
        assertEq(eur.balanceOf(bank), PRICE + FEE - DEPOSIT);
        assertEq(eur.balanceOf(address(escrow)), 0);
        assertEq(reg.ownerOf(house), seller);

        vm.prank(buyer);                                          // no second refund
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.NothingToRefund.selector, id, buyer));
        escrow.refund(id);
    }

    function test_RevertWhen_RefundWhileSaleIsOpen() public {
        uint256 id = _open();
        _fund(id);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.NothingToRefund.selector, id, buyer));
        escrow.refund(id);
    }

    function test_RevertWhen_StrangerCancelsBeforeDeadline() public {
        uint256 id = _open();
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.DeadlineNotPassed.selector, id));
        escrow.cancel(id);
    }

    /// If the notary disappears, the money is not stuck: after the deadline anyone can cancel.
    function test_AnyoneCancelsAfterDeadline() public {
        uint256 id = _open();
        _fund(id);
        vm.warp(deadline);
        vm.prank(buyer);
        escrow.cancel(id);
        vm.prank(buyer);
        escrow.refund(id);
        assertEq(eur.balanceOf(buyer), DEPOSIT);
    }

    /// The seller sells through the plain path while the payment sale is open: settlement fails, money is refundable.
    function test_SellerSellsElsewhereThenSettlementFails() public {
        uint256 id = _open();
        _accept(id);
        _fund(id);

        vm.prank(notary2);
        vm.expectRevert();                                        // notary2 has no role on the registry in this setup
        reg.openEscrow(house, mallory, DEED);
        vm.prank(notary);
        reg.openEscrow(house, mallory, DEED);
        vm.prank(seller);
        reg.transferFrom(seller, mallory, house);

        vm.prank(notary);
        vm.expectRevert(abi.encodeWithSelector(ISaleEscrow.SellerChanged.selector, id));
        escrow.settle(id, DEED);
        vm.prank(notary);
        escrow.cancel(id);
        vm.prank(bank);
        escrow.refund(id);
        assertEq(eur.balanceOf(bank), PRICE + FEE - DEPOSIT);
    }

    /// The plain, notary-gated path keeps working next to the payment path.
    function test_PlainPathStillWorks() public {
        vm.prank(notary);
        reg.openEscrow(house, buyer, DEED);
        vm.prank(seller);
        reg.transferFrom(seller, buyer, house);
        assertEq(reg.ownerOf(house), buyer);
    }
}
