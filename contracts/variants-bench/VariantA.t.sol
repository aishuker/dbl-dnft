// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {VariantBench} from "./VariantBench.sol";
import {PropertyRegistry} from "../src/PropertyRegistry.sol";
import {AttestationHub} from "../src/AttestationHub.sol";
import {ComponentToken} from "../src/ComponentToken.sol";
import {Composition} from "../src/Composition.sol";
import {GovernanceModule} from "../src/GovernanceModule.sol";
import {IPropertyRegistry} from "../src/interfaces/IPropertyRegistry.sol";
import {IAttestationHub} from "../src/interfaces/IAttestationHub.sol";
import {IComponentToken} from "../src/interfaces/IComponentToken.sol";

/// Variant A: the contracts of this repository. Installed components are held by the Composition contract.
contract VariantA is VariantBench {
    PropertyRegistry reg;
    ComponentToken comp;
    Composition cmp;

    address admin        = makeAddr("admin");
    address oracle       = makeAddr("oracle");
    address notary       = makeAddr("notary");
    address surveyor     = makeAddr("surveyor");
    address manufacturer = makeAddr("manufacturer");

    function label() internal pure override returns (string memory) { return "A_custody"; }

    function deploy() internal override {
        vm.warp(1_790_000_000);
        reg  = new PropertyRegistry(admin);
        AttestationHub hub = new AttestationHub(admin, IPropertyRegistry(address(reg)));
        comp = new ComponentToken(admin);
        cmp  = new Composition(admin, IPropertyRegistry(address(reg)), IComponentToken(address(comp)));
        GovernanceModule gov = new GovernanceModule(admin, IPropertyRegistry(address(reg)), IAttestationHub(address(hub)));
        bytes32 oracleRole = reg.ORACLE_ROLE(); bytes32 notaryRole = reg.NOTARY_ROLE();
        bytes32 minterRole = comp.MINTER_ROLE(); bytes32 inventoryRole = cmp.INVENTORY_ROLE();
        vm.startPrank(admin);
        reg.setLinks(address(gov), address(hub), address(cmp));
        reg.grantRole(oracleRole, oracle);
        reg.grantRole(notaryRole, notary);
        comp.setComposition(address(cmp));
        comp.grantRole(minterRole, address(cmp));
        comp.grantRole(minterRole, manufacturer);
        cmp.grantRole(inventoryRole, surveyor);
        vm.stopPrank();
    }

    function newProperty(address owner, uint256 n) internal override returns (uint256 pid) {
        string memory bag = _id("03631000");
        vm.prank(oracle); pid = reg.mintBuilding(owner, bag, CID); _tick();
        if (n == 0) return pid;
        uint64 until = uint64(block.timestamp + 30 days);
        vm.prank(owner); cmp.approveInstaller(pid, surveyor, until); _tick();
        for (uint256 i = 0; i < n; i++) {
            string memory uid = _id("component-");
            vm.prank(surveyor); cmp.mintInstalled(pid, uid, CID); _tick();
        }
    }

    function newComponent(address holder) internal override returns (uint256 id) {
        string memory uid = _id("component-");
        vm.prank(manufacturer); id = comp.mint(holder, uid, CID); _tick();
    }

    function install(uint256 c, address holder, uint256 pid, address owner) internal override {
        vm.prank(holder); comp.approve(address(cmp), c); _tick();
        vm.prank(holder); cmp.offerComponent(c, pid); _tick();
        vm.prank(owner);  cmp.attach(c, pid); _tick();
    }

    function remove(uint256 c, uint256, address owner, address to) internal override {
        vm.prank(owner); cmp.detach(c, to); _tick();
    }

    function sell(uint256 pid, address seller, address to) internal override {
        vm.prank(notary); reg.openEscrow(pid, to, keccak256("deed")); _tick();
        vm.prank(seller); reg.transferFrom(seller, to, pid); _tick();
    }

    function componentsOf(uint256 pid) internal view override returns (uint256[] memory) {
        return cmp.childrenOf(pid);
    }

    function controllerOf(uint256 c) internal view override returns (address) {
        uint256 parent = cmp.parentOf(c);
        return parent == 0 ? comp.ownerOf(c) : reg.ownerOf(parent);
    }

    function probes() internal override {
        uint256 pA = newProperty(alice, 1);
        uint256 pM = newProperty(mallory, 0);
        uint256 installed = cmp.childrenOf(pA)[0];
        uint256 loose = newComponent(contractor);
        vm.prank(contractor); comp.setApprovalForAll(address(cmp), true);       // the approval installation needs

        vm.prank(mallory);
        (bool ok,) = address(cmp).call(abi.encodeCall(cmp.attach, (loose, pM)));
        _row("probe_pull_component_without_holder_consent", 0, 0, ok ? 1 : 0);

        vm.prank(contractor);
        (ok,) = address(cmp).call(abi.encodeCall(cmp.attach, (loose, pA)));
        _row("probe_attach_without_owner_consent", 0, 0, ok ? 1 : 0);

        vm.prank(alice);
        (ok,) = address(reg).call(abi.encodeCall(reg.transferFrom, (alice, buyer, pA)));
        _row("probe_transfer_without_notary", 0, 0, ok ? 1 : 0);

        vm.prank(alice);
        (ok,) = address(comp).call(abi.encodeCall(comp.transferFrom, (address(cmp), mallory, installed)));
        _row("probe_installed_component_sold_separately", 0, 0, ok ? 1 : 0);

        vm.prank(notary); reg.openEscrow(pA, buyer, keccak256("deed"));
        vm.prank(alice);
        (ok,) = address(cmp).call(abi.encodeCall(cmp.detach, (installed, alice)));
        _row("probe_seller_removes_component_during_escrow", 0, 0, ok ? 1 : 0);
    }
}
