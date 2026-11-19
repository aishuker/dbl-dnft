// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PropertyRegistry} from "../src/PropertyRegistry.sol";
import {AttestationHub} from "../src/AttestationHub.sol";
import {ComponentToken} from "../src/ComponentToken.sol";
import {Composition} from "../src/Composition.sol";
import {GovernanceModule} from "../src/GovernanceModule.sol";
import {SaleEscrow} from "../src/SaleEscrow.sol";
import {MockEMT} from "../src/mocks/MockEMT.sol";
import {IPropertyRegistry} from "../src/interfaces/IPropertyRegistry.sol";
import {IAttestationHub} from "../src/interfaces/IAttestationHub.sol";
import {IComponentToken} from "../src/interfaces/IComponentToken.sol";
import {IGovernanceModule} from "../src/interfaces/IGovernanceModule.sol";

/// Symbolic checks, run with Halmos (`halmos --match-contract SymbolicTest`): each property is proven for
/// every value of its arguments (every caller, every receiver, every amount), not for sampled ones.
/// `forge test` ignores this file: the function names start with check_, not test.
contract SymbolicTest is Test {
    PropertyRegistry reg;
    AttestationHub hub;
    ComponentToken comp;
    Composition cmp;
    GovernanceModule gov;
    SaleEscrow escrow;
    MockEMT eur;

    address admin        = address(0xA11CE0);
    address oracle       = address(0x1001);
    address notary       = address(0x1002);
    address manufacturer = address(0x1003);
    address contractor   = address(0x1004);
    address bank         = address(0x1005);
    address alice        = address(0x2001);
    address bob          = address(0x2002);
    address carol        = address(0x2003);

    uint256 houseA;      // Alice, no units
    uint256 houseC;      // Carol, no units
    uint256 block_;      // building with two units
    uint256 u1;          // Alice
    uint256 u2;          // Bob
    uint256 window;      // held by the contractor
    uint256 proposal;    // deconstruction of block_ (all owners must consent)
    uint256 sale;        // houseC to Bob for PRICE + FEE
    uint256 constant PRICE = 300_000_00;
    uint256 constant FEE   = 6_000_00;

    function setUp() public {
        vm.warp(1_790_000_000);
        reg    = new PropertyRegistry(admin);
        hub    = new AttestationHub(admin, IPropertyRegistry(address(reg)));
        comp   = new ComponentToken(admin);
        cmp    = new Composition(admin, IPropertyRegistry(address(reg)), IComponentToken(address(comp)));
        gov    = new GovernanceModule(admin, IPropertyRegistry(address(reg)), IAttestationHub(address(hub)));
        escrow = new SaleEscrow(admin, IPropertyRegistry(address(reg)));
        eur    = new MockEMT(admin);

        vm.startPrank(admin);
        reg.setLinks(address(gov), address(hub), address(cmp));
        reg.grantRole(reg.ORACLE_ROLE(), oracle);
        reg.grantRole(reg.NOTARY_ROLE(), notary);
        reg.grantRole(reg.NOTARY_ROLE(), address(escrow));
        escrow.grantRole(escrow.NOTARY_ROLE(), notary);
        eur.grantRole(eur.ISSUER_ROLE(), bank);
        comp.setComposition(address(cmp));
        comp.grantRole(comp.MINTER_ROLE(), manufacturer);
        vm.stopPrank();

        vm.startPrank(oracle);
        houseA = reg.mintBuilding(alice, "0363100012061551", "bafyA");
        houseC = reg.mintBuilding(carol, "0363100012099999", "bafyC");
        block_ = reg.mintBuilding(carol, "0363100012077777", "bafyB");
        u1 = reg.mintUnit(alice, "0363010000000001", block_, 60, "bafy1");
        u2 = reg.mintUnit(bob, "0363010000000002", block_, 40, "bafy2");
        vm.stopPrank();

        vm.prank(manufacturer);
        window = comp.mint(contractor, "window-W03", "bafyW");
        vm.prank(contractor);
        comp.setApprovalForAll(address(cmp), true);              // a contractor with a standing approval

        uint256[] memory units = new uint256[](2);
        units[0] = u1; units[1] = u2;
        bytes32 action = gov.ACTION_START_DECONSTRUCTION();
        vm.prank(alice);
        proposal = gov.propose(block_, action, keccak256("plan"), units, 30 days);

        vm.prank(notary);
        sale = escrow.openSale(houseC, bob, IERC20(address(eur)), PRICE, FEE, keccak256("psa"),
                               uint64(block.timestamp + 90 days));
        vm.startPrank(carol);
        reg.approve(address(escrow), houseC);
        escrow.acceptSale(sale);
        vm.stopPrank();
        vm.prank(bank);
        eur.mint(bob, PRICE + FEE);
        vm.prank(bob);
        eur.approve(address(escrow), PRICE + FEE);
    }

    /// Without a notary's escrow, nobody (not even the owner) can transfer a property token to anybody.
    function check_NoTransferWithoutEscrow(address caller, address to) public {
        vm.prank(caller);
        (bool ok,) = address(reg).call(abi.encodeWithSignature(
            "transferFrom(address,address,uint256)", alice, to, houseA));
        assert(!ok);
    }

    /// With an escrow open, the token can only end up with the buyer the notary named.
    function check_EscrowTransferOnlyToBuyer(address caller, address to) public {
        vm.assume(caller != address(0));     // nobody can send from the zero address; OpenZeppelin treats it as "no check"
        vm.prank(notary);
        reg.openEscrow(houseA, bob, keccak256("deed"));
        vm.prank(caller);
        (bool ok,) = address(reg).call(abi.encodeWithSignature(
            "transferFrom(address,address,uint256)", alice, to, houseA));
        if (ok) {
            assert(to == bob);
            assert(caller == alice);                             // nobody else was approved
            assert(reg.ownerOf(houseA) == bob);
        } else {
            assert(reg.ownerOf(houseA) == alice);
        }
    }

    /// A standing approval of the Composition contract never lets anyone but the holder install the component,
    /// in any property.
    function check_AttachNeedsHolderConsent(address caller, bool intoHouseC) public {
        vm.assume(caller != contractor);
        uint256 target = intoHouseC ? houseC : houseA;
        vm.prank(caller);
        (bool ok,) = address(cmp).call(abi.encodeWithSignature("attach(uint256,uint256)", window, target));
        assert(!ok);
        assert(comp.ownerOf(window) == contractor);
    }

    /// Two arbitrary voting calls by arbitrary callers: a unanimity proposal is approved only if the owners
    /// of both units consented.
    function check_UnanimityNeedsEveryOwner(address c1, bool unitA1, bool consent1,
                                            address c2, bool unitA2, bool consent2) public {
        _vote(c1, unitA1 ? u1 : u2, consent1);
        _vote(c2, unitA2 ? u1 : u2, consent2);
        if (gov.isApproved(proposal)) {
            assert(gov.voteOf(proposal, u1) == IGovernanceModule.Vote.CONSENT);
            assert(gov.voteOf(proposal, u2) == IGovernanceModule.Vote.CONSENT);
            assert((c1 == alice && c2 == bob) || (c1 == bob && c2 == alice));
        }
    }

    function _vote(address caller, uint256 unit, bool consent) internal {
        vm.prank(caller);
        (bool ok,) = address(gov).call(abi.encodeWithSignature(
            consent ? "consent(uint256,uint256)" : "object(uint256,uint256)", proposal, unit));
        ok;
    }

    /// Settlement succeeds only for the sale's notary and only when exactly price + fee was deposited;
    /// then the seller holds the price, the notary the fee, the buyer the house, and the escrow nothing.
    function check_SettlementIsAllOrNothing(uint256 amount, address settler) public {
        vm.assume(amount <= PRICE + FEE);
        vm.prank(bob);
        escrow.deposit(sale, amount);
        vm.prank(settler);
        (bool ok,) = address(escrow).call(abi.encodeWithSignature(
            "settle(uint256,bytes32)", sale, keccak256("deed")));
        if (ok) {
            assert(settler == notary);
            assert(amount == PRICE + FEE);
            assert(reg.ownerOf(houseC) == bob);
            assert(eur.balanceOf(carol) == PRICE);
            assert(eur.balanceOf(notary) == FEE);
            assert(eur.balanceOf(address(escrow)) == 0);
        } else {
            assert(reg.ownerOf(houseC) == carol);
            assert(eur.balanceOf(address(escrow)) == amount);
        }
    }
}
