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
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SaleEscrow} from "../src/SaleEscrow.sol";
import {MockEMT} from "../src/mocks/MockEMT.sol";
import {ISaleEscrow} from "../src/interfaces/ISaleEscrow.sol";

/// Performs random but realistic actions. Calls that the contracts refuse simply revert and are skipped;
/// the point is that no sequence of calls can break the invariants.
contract Handler is Test {
    PropertyRegistry public reg;
    ComponentToken public comp;
    Composition public cmp;
    address public notary;
    address public surveyor;

    address[] public actors;
    uint256[] public properties;        // one building + its units
    uint256[] public components;
    uint256 public calls;
    uint256 public attachOk;
    uint256 public detachOk;
    uint256 public saleOk;
    uint256 public surveyOk;
    uint256 public theftOk;              // must stay 0
    uint256 public pullOk;               // must stay 0
    uint256 public offerOk;

    SaleEscrow public escrow;
    MockEMT public eur;
    address public bank;
    uint256 public paidIn;               // payment tokens deposited into the escrow
    uint256 public paidOut;              // paid out at settlement or refunded
    uint256 public paidSaleOk;
    uint256 public refundOk;
    uint256 public badSettlement;        // must stay 0

    function setPayment(SaleEscrow escrow_, MockEMT eur_, address bank_) external {
        require(address(escrow) == address(0), "set once");           // the fuzzer must not rewire the handler
        escrow = escrow_; eur = eur_; bank = bank_;
    }

    constructor(PropertyRegistry reg_, ComponentToken comp_, Composition cmp_, address notary_, address surveyor_,
                address[] memory actors_, uint256[] memory properties_, uint256[] memory components_) {
        reg = reg_; comp = comp_; cmp = cmp_; notary = notary_; surveyor = surveyor_;
        actors = actors_; properties = properties_; components = components_;
    }

    function propertyCount() external view returns (uint256) { return properties.length; }
    function componentCount() external view returns (uint256) { return components.length; }

    function attach(uint256 cSeed, uint256 pSeed) external {
        calls++;
        uint256 c = components[cSeed % components.length];
        uint256 p = properties[pSeed % properties.length];
        if (cmp.parentOf(c) != 0) return;
        address holder = comp.ownerOf(c);
        address owner = reg.ownerOf(p);
        vm.prank(owner);
        cmp.approveInstaller(p, holder, uint64(block.timestamp + 1 days));
        vm.prank(holder);
        comp.approve(address(cmp), c);
        vm.prank(holder);
        try cmp.attach(c, p) { attachOk++; } catch {}
    }

    function detach(uint256 cSeed, uint256 toSeed) external {
        calls++;
        uint256 c = components[cSeed % components.length];
        uint256 p = cmp.parentOf(c);
        if (p == 0) return;
        vm.prank(reg.ownerOf(p));
        try cmp.detach(c, actors[toSeed % actors.length]) { detachOk++; } catch {}
    }

    function sell(uint256 pSeed, uint256 buyerSeed) external {
        calls++;
        uint256 p = properties[pSeed % properties.length];
        address seller = reg.ownerOf(p);
        address buyer = actors[buyerSeed % actors.length];
        if (buyer == seller) return;
        vm.prank(notary);
        try reg.openEscrow(p, buyer, keccak256("deed")) {} catch { return; }
        vm.prank(seller);
        try reg.transferFrom(seller, buyer, p) { saleOk++; } catch {}
    }

    function survey(uint256 pSeed, uint256 nonce) external {
        calls++;
        uint256 p = properties[pSeed % properties.length];
        if (components.length >= 40) return;                          // keep the state small
        vm.prank(reg.ownerOf(p));
        cmp.approveInstaller(p, surveyor, uint64(block.timestamp + 1 days));
        vm.prank(surveyor);
        try cmp.mintInstalled(p, string.concat("survey-", vm.toString(nonce)), "bafyS") returns (uint256 c) {
            components.push(c);
            surveyOk++;
        } catch {}
    }

    /// An outsider tries to take an installed component: must always fail.
    function steal(uint256 cSeed, uint256 thiefSeed) external {
        calls++;
        uint256 c = components[cSeed % components.length];
        address thief = actors[thiefSeed % actors.length];
        address holder = comp.ownerOf(c);
        if (holder == thief) return;
        vm.prank(thief);
        try comp.transferFrom(holder, thief, c) { if (holder == address(cmp)) theftOk++; } catch {}
    }

    /// The holder has approved the Composition contract (a pending installation); the owner of some property,
    /// who is not the holder and got no offer, tries to pull the component into it: must always fail.
    function pull(uint256 cSeed, uint256 pSeed) external {
        calls++;
        uint256 c = components[cSeed % components.length];
        uint256 p = properties[pSeed % properties.length];
        if (cmp.parentOf(c) != 0) return;
        address holder = comp.ownerOf(c);
        address owner = reg.ownerOf(p);
        if (owner == holder || cmp.offeredTo(c, holder) == p) return;
        vm.prank(holder);
        comp.setApprovalForAll(address(cmp), true);
        vm.prank(owner);
        try cmp.attach(c, p) { pullOk++; } catch {}
    }

    /// The other installation route: the holder offers the component to a property, its owner attaches it.
    function offerAndAttach(uint256 cSeed, uint256 pSeed) external {
        calls++;
        uint256 c = components[cSeed % components.length];
        uint256 p = properties[pSeed % properties.length];
        if (cmp.parentOf(c) != 0) return;
        address holder = comp.ownerOf(c);
        vm.startPrank(holder);
        comp.approve(address(cmp), c);
        cmp.offerComponent(c, p);
        vm.stopPrank();
        vm.prank(reg.ownerOf(p));
        try cmp.attach(c, p) { offerOk++; } catch {}
    }

    // ---------------------------------------------------------------- sale with a payment token
    function openPaid(uint256 pSeed, uint256 buyerSeed, uint256 price) external {
        calls++;
        uint256 p = properties[pSeed % properties.length];
        address buyer = actors[buyerSeed % actors.length];
        price = bound(price, 1, 1_000_000_00);
        vm.prank(notary);
        try escrow.openSale(p, buyer, IERC20(address(eur)), price, price / 50, keccak256("psa"),
                            uint64(block.timestamp + 10 days)) {
            address seller = reg.ownerOf(p);
            vm.startPrank(seller);
            reg.approve(address(escrow), p);
            escrow.acceptSale(escrow.saleCount());
            vm.stopPrank();
        } catch {}
    }

    function fundPaid(uint256 saleSeed, uint256 fromSeed, uint256 amount, bool full) external {
        calls++;
        uint256 n = escrow.saleCount();
        if (n == 0) return;
        uint256 id = 1 + saleSeed % n;
        ISaleEscrow.Sale memory s = escrow.getSale(id);
        uint256 open = s.price + s.fee - s.funded;
        amount = full ? open : bound(amount, 0, open + 1);            // open + 1: an overfunding attempt
        address from = actors[fromSeed % actors.length];
        vm.prank(bank);
        eur.mint(from, amount);
        vm.startPrank(from);
        eur.approve(address(escrow), amount);
        try escrow.deposit(id, amount) { paidIn += amount; } catch {}
        vm.stopPrank();
    }

    function settlePaid(uint256 saleSeed) external {
        calls++;
        uint256 n = escrow.saleCount();
        if (n == 0) return;
        uint256 id = 1 + saleSeed % n;
        ISaleEscrow.Sale memory s = escrow.getSale(id);
        vm.prank(notary);
        try escrow.settle(id, keccak256("deed")) {
            paidSaleOk++;
            paidOut += s.price + s.fee;
            if (s.funded != s.price + s.fee || reg.ownerOf(s.tokenId) != s.buyer) badSettlement++;
        } catch {}
    }

    function cancelPaid(uint256 saleSeed, uint256 bySeed) external {
        calls++;
        uint256 n = escrow.saleCount();
        if (n == 0) return;
        address by = bySeed % 3 == 0 ? notary : actors[bySeed % actors.length];
        vm.prank(by);
        try escrow.cancel(1 + saleSeed % n) {} catch {}
    }

    function refundPaid(uint256 saleSeed, uint256 whoSeed) external {
        calls++;
        uint256 n = escrow.saleCount();
        if (n == 0) return;
        uint256 id = 1 + saleSeed % n;
        address who = actors[whoSeed % actors.length];
        uint256 claim = escrow.depositOf(id, who);
        vm.prank(who);
        try escrow.refund(id) { paidOut += claim; refundOk++; } catch {}
    }

    function warp(uint256 secs) external {
        calls++;
        vm.warp(block.timestamp + (secs % 3 days));
    }
}

contract InvariantsTest is Test {
    PropertyRegistry reg;
    AttestationHub hub;
    ComponentToken comp;
    Composition cmp;
    GovernanceModule gov;
    Handler handler;
    SaleEscrow escrow;
    MockEMT eur;
    address bank     = makeAddr("bank");

    address admin    = makeAddr("admin");
    address oracle   = makeAddr("oracle");
    address notary   = makeAddr("notary");
    address surveyor = makeAddr("surveyor");
    address manufacturer = makeAddr("manufacturer");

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
        comp.setComposition(address(cmp));
        comp.grantRole(comp.MINTER_ROLE(), manufacturer);
        comp.grantRole(comp.MINTER_ROLE(), address(cmp));
        cmp.grantRole(cmp.INVENTORY_ROLE(), surveyor);
        vm.stopPrank();

        address[] memory actors = new address[](4);
        actors[0] = makeAddr("a0"); actors[1] = makeAddr("a1"); actors[2] = makeAddr("a2"); actors[3] = makeAddr("a3");

        uint256[] memory props = new uint256[](4);
        vm.startPrank(oracle);
        props[0] = reg.mintBuilding(actors[0], "0363100012061551", "bafyB");
        props[1] = reg.mintUnit(actors[1], "0363010000000001", props[0], 30, "bafy1");
        props[2] = reg.mintUnit(actors[2], "0363010000000002", props[0], 30, "bafy2");
        props[3] = reg.mintUnit(actors[3], "0363010000000003", props[0], 40, "bafy3");
        vm.stopPrank();

        uint256[] memory comps = new uint256[](6);
        vm.startPrank(manufacturer);
        for (uint256 i = 0; i < 6; i++) {
            comps[i] = comp.mint(actors[i % 4], string.concat("part-", vm.toString(i)), "bafyC");
        }
        vm.stopPrank();

        handler = new Handler(reg, comp, cmp, notary, surveyor, actors, props, comps);

        escrow = new SaleEscrow(admin, IPropertyRegistry(address(reg)));
        eur = new MockEMT(admin);
        vm.startPrank(admin);
        reg.grantRole(reg.NOTARY_ROLE(), address(escrow));
        escrow.grantRole(escrow.NOTARY_ROLE(), notary);
        eur.grantRole(eur.ISSUER_ROLE(), bank);
        vm.stopPrank();
        handler.setPayment(escrow, eur, bank);

        targetContract(address(handler));
    }

    /// 6. An approval to the composition contract never lets another property owner pull a component.
    function invariant_NoPullWithoutHolderConsent() public view {
        assertEq(handler.pullOk(), 0);
    }

    /// 7. The escrow holds exactly what was deposited and not yet paid out or refunded: no money is created,
    ///    lost or stuck beyond the claims of depositors.
    function invariant_EscrowMoneyConserved() public view {
        assertEq(eur.balanceOf(address(escrow)), handler.paidIn() - handler.paidOut());
        uint256 claims;
        for (uint256 id = 1; id <= escrow.saleCount(); id++) {
            ISaleEscrow.Sale memory s = escrow.getSale(id);
            if (s.state != ISaleEscrow.State.SETTLED) claims += s.funded;
        }
        assertEq(eur.balanceOf(address(escrow)), claims);
    }

    /// 8. Every settlement was fully funded and delivered the property token to the buyer.
    function invariant_SettlementsAreComplete() public view {
        assertEq(handler.badSettlement(), 0);
    }

    /// 1. A component is held by the composition contract if and only if it has a parent.
    function invariant_CustodyIffParent() public view {
        for (uint256 i = 0; i < handler.componentCount(); i++) {
            uint256 c = handler.components(i);
            bool held = comp.ownerOf(c) == address(cmp);
            bool attached = cmp.parentOf(c) != 0;
            assertEq(held, attached, "custody and parent disagree");
        }
    }

    /// 2. Parent and child records agree, and every component is listed under at most one property.
    function invariant_ParentChildConsistent() public view {
        uint256 listed;
        for (uint256 i = 0; i < handler.propertyCount(); i++) {
            uint256 p = handler.properties(i);
            uint256[] memory kids = cmp.childrenOf(p);
            listed += kids.length;
            for (uint256 k = 0; k < kids.length; k++) {
                assertEq(cmp.parentOf(kids[k]), p, "child lists a different parent");
            }
        }
        assertEq(listed, comp.balanceOf(address(cmp)), "components in custody != components listed");
    }

    /// 3. Unit shares never change: governance weights stay correct whatever is sold or installed.
    function invariant_SharesConstant() public view {
        assertEq(reg.totalSharesOf(handler.properties(0)), 100);
    }

    /// 4. Every property always has exactly one owner and an ACTIVE or IN_ESCROW status (no lifecycle actions here).
    function invariant_PropertiesValid() public view {
        for (uint256 i = 0; i < handler.propertyCount(); i++) {
            uint256 p = handler.properties(i);
            assertTrue(reg.ownerOf(p) != address(0));
            IPropertyRegistry.Status s = reg.statusOf(p);
            assertTrue(s == IPropertyRegistry.Status.ACTIVE || s == IPropertyRegistry.Status.IN_ESCROW);
        }
    }

    /// 5. Nobody can take an installed component out of custody by transferring it directly.
    function invariant_NoTheftFromCustody() public view {
        assertEq(handler.theftOk(), 0);
    }

    /// Prints how many actions actually succeeded (run with -vv).
    function invariant_callSummary() public {
        emit log_named_uint("calls     ", handler.calls());
        emit log_named_uint("attach ok ", handler.attachOk());
        emit log_named_uint("detach ok ", handler.detachOk());
        emit log_named_uint("sale ok   ", handler.saleOk());
        emit log_named_uint("survey ok ", handler.surveyOk());
        emit log_named_uint("offer ok  ", handler.offerOk());
        emit log_named_uint("paid sale ", handler.paidSaleOk());
        emit log_named_uint("refund ok ", handler.refundOk());
    }
}
