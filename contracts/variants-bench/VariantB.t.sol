// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {VariantBench} from "./VariantBench.sol";
import {NestableProperty} from "../src/variants/nestable/NestableProperty.sol";
import {NestableComponent} from "../src/variants/nestable/NestableComponent.sol";
import {IERC7401} from "@rmrk/nestable/IERC7401.sol";

/// Calls addChild directly: ERC-7401 lets any contract propose children.
contract Spammer {
    function propose(IERC7401 parent, uint256 parentId, uint256 from, uint256 count) external returns (uint256 done) {
        for (uint256 i = 0; i < count; i++) {
            try parent.addChild(parentId, from + i, "") { done++; } catch { break; }
        }
    }
}

/// Variant B: ERC-7401 nestable tokens (RMRK reference implementation). The property token owns its components.
contract VariantB is VariantBench {
    NestableProperty prop;
    NestableComponent comp;

    address admin        = makeAddr("admin");
    address oracle       = makeAddr("oracle");
    address notary       = makeAddr("notary");
    address manufacturer = makeAddr("manufacturer");   // also records components of existing buildings

    function label() internal pure override returns (string memory) { return "B_erc7401"; }

    function deploy() internal override {
        prop = new NestableProperty(admin);
        comp = new NestableComponent(admin);
        bytes32 oracleRole = prop.ORACLE_ROLE(); bytes32 notaryRole = prop.NOTARY_ROLE();
        bytes32 minterRole = comp.MINTER_ROLE();
        vm.startPrank(admin);
        prop.grantRole(oracleRole, oracle);
        prop.grantRole(notaryRole, notary);
        comp.grantRole(minterRole, manufacturer);
        vm.stopPrank();
    }

    function newProperty(address owner, uint256 n) internal override returns (uint256 pid) {
        string memory bag = _id("03631000");
        vm.prank(oracle); pid = prop.mintBuilding(owner, bag, CID); _tick();
        for (uint256 i = 0; i < n; i++) {
            string memory uid = _id("component-");
            vm.prank(manufacturer); uint256 c = comp.mintInto(address(prop), pid, uid, CID); _tick();
            vm.prank(owner); prop.acceptChild(pid, 0, address(comp), c); _tick();
        }
    }

    function newComponent(address holder) internal override returns (uint256 id) {
        string memory uid = _id("component-");
        vm.prank(manufacturer); id = comp.mint(holder, uid, CID); _tick();
    }

    function install(uint256 c, address holder, uint256 pid, address owner) internal override {
        vm.prank(holder); comp.nestTransferFrom(holder, address(prop), c, pid, ""); _tick();
        vm.prank(owner);  prop.acceptChild(pid, 0, address(comp), c); _tick();
    }

    function remove(uint256 c, uint256 pid, address owner, address to) internal override {
        uint256 index = _indexOf(pid, c);
        vm.prank(owner); prop.transferChild(pid, to, 0, index, address(comp), c, false, ""); _tick();
    }

    function sell(uint256 pid, address seller, address to) internal override {
        vm.prank(notary); prop.openEscrow(pid, to, keccak256("deed")); _tick();
        vm.prank(seller); prop.transferFrom(seller, to, pid); _tick();
    }

    function componentsOf(uint256 pid) internal view override returns (uint256[] memory ids) {
        IERC7401.Child[] memory children = prop.childrenOf(pid);
        ids = new uint256[](children.length);
        for (uint256 i = 0; i < children.length; i++) ids[i] = children[i].tokenId;
    }

    function controllerOf(uint256 c) internal view override returns (address) {
        return comp.ownerOf(c);                                   // the root owner
    }

    function _indexOf(uint256 pid, uint256 c) internal view returns (uint256) {
        IERC7401.Child[] memory children = prop.childrenOf(pid);
        for (uint256 i = 0; i < children.length; i++) if (children[i].tokenId == c) return i;
        revert("not a child");
    }

    function probes() internal override {
        uint256 pA = newProperty(alice, 1);
        uint256 pM = newProperty(mallory, 0);
        uint256 installed = componentsOf(pA)[0];
        uint256 loose = newComponent(contractor);

        vm.prank(mallory);
        (bool ok,) = address(comp).call(abi.encodeCall(comp.nestTransferFrom, (contractor, address(prop), loose, pM, "")));
        _row("probe_pull_component_without_holder_consent", 0, 0, ok ? 1 : 0);

        // the holder proposes without asking the owner: it is not installed, but it waits in the pending list
        vm.prank(contractor); comp.nestTransferFrom(contractor, address(prop), loose, pA, "");
        _row("probe_attach_without_owner_consent", 0, 0, prop.childrenOf(pA).length == 2 ? 1 : 0);
        _row("probe_unasked_proposal_waits_in_pending_list", 0, 0, prop.pendingChildrenOf(pA).length);
        _row("probe_proposer_loses_control_before_acceptance", 0, 0, comp.ownerOf(loose) == alice ? 1 : 0);

        // the owner clears the pending list: where is the proposed component now?
        vm.prank(alice); prop.rejectAllChildren(pA, 10);
        (address direct, uint256 parentId,) = comp.directOwnerOf(loose);
        bool stranded = direct == address(prop) && parentId == pA && prop.pendingChildrenOf(pA).length == 0;
        _row("probe_rejected_component_is_stranded", 0, 0, stranded ? 1 : 0);

        // any contract can fill a property's pending list
        Spammer spammer = new Spammer();
        uint256 done = spammer.propose(IERC7401(address(prop)), pA, 1, 500);
        _row("probe_pending_list_filled_by_any_contract", 0, 0, done);
        uint256 honest = newComponent(contractor);
        vm.prank(contractor);
        (ok,) = address(comp).call(abi.encodeCall(comp.nestTransferFrom, (contractor, address(prop), honest, pA, "")));
        _row("probe_honest_proposal_possible_while_list_is_full", 0, 0, ok ? 1 : 0);

        vm.prank(alice);
        (ok,) = address(prop).call(abi.encodeCall(prop.transferFrom, (alice, buyer, pA)));
        _row("probe_transfer_without_notary", 0, 0, ok ? 1 : 0);

        vm.prank(alice);
        (ok,) = address(comp).call(abi.encodeCall(comp.transferFrom, (address(prop), mallory, installed)));
        _row("probe_installed_component_sold_separately", 0, 0, ok ? 1 : 0);

        vm.prank(notary); prop.openEscrow(pA, buyer, keccak256("deed"));
        vm.prank(alice);
        (ok,) = address(prop).call(abi.encodeCall(prop.transferChild,
                                   (pA, alice, 0, 0, address(comp), installed, false, "")));
        _row("probe_seller_removes_component_during_escrow", 0, 0, ok ? 1 : 0);
    }
}
