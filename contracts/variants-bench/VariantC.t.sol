// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {VariantBench} from "./VariantBench.sol";
import {BuildingGraphNFT} from "cryptotwin/BuildingGraphNFT.sol";

/// Variant C: CryptoTwin's BuildingGraphNFT, unchanged (lib/CryptoTwin1). One contract holds project, building
/// and component tokens (ERC-998 style) and stores graph edges on-chain. This test contract is its owner
/// (the only minter). A property is a project token with one building node; components hang under the project.
contract VariantC is VariantBench {
    BuildingGraphNFT g;
    uint256 constant COMPONENT_OFFSET = 5_000_000_000_000;

    function label() internal pure override returns (string memory) { return "C_cryptotwin"; }

    function deploy() internal override {
        g = new BuildingGraphNFT();
    }

    function _node(BuildingGraphNFT.TokenType t, string memory ifcType) internal returns (BuildingGraphNFT.GraphNodeMetadata memory m) {
        m.tokenType = t;
        m.kuzuElementId = _id("kuzu-element-");
        m.topologicVertexId = "6f1c2b9e-7a4d-4c1e-9b0a-3d5e8f2a1c47";
        m.ifcGuid = _id("2O2Fr$t4X7Zf8NOew3F");
        m.ifcType = ifcType;
        m.name = "Window W03";
        m.childTokenIds = new uint256[](0);
    }

    function _components() internal view returns (uint256 n) {
        (,,,, n) = g.getMintedCounts();
    }

    function _mint(address owner, uint256 n, uint256 edges) internal returns (uint256 pid) {
        BuildingGraphNFT.GraphNodeMetadata[] memory nodes = new BuildingGraphNFT.GraphNodeMetadata[](n + 1);
        nodes[0] = _node(BuildingGraphNFT.TokenType.BUILDING, "IfcBuilding");
        for (uint256 i = 1; i <= n; i++) nodes[i] = _node(BuildingGraphNFT.TokenType.COMPONENT, "IfcWindow");
        BuildingGraphNFT.GraphEdge[] memory e = new BuildingGraphNFT.GraphEdge[](edges);
        for (uint256 i = 0; i < edges; i++) {
            e[i].fromIndex = i + 1; e[i].toIndex = i + 2;
            e[i].connectionType = "topological"; e[i].edgeProperties = "{}";
            e[i].kuzuEdgeId = keccak256(abi.encode(i)); e[i].bidirectional = true;
        }
        pid = g.mintBuildingGraph(owner, keccak256(bytes(_id("file-"))), "Project", nodes, e); _tick();
    }

    function newProperty(address owner, uint256 n) internal override returns (uint256 pid) {
        return _mint(owner, n, 0);
    }

    /// A loose component: minted in a one-component "stock" project, then released from it.
    function newComponent(address holder) internal override returns (uint256 id) {
        uint256 stock = _mint(holder, 1, 0);
        id = COMPONENT_OFFSET + _components();
        vm.prank(holder); g.transferChild(stock, holder, address(g), id); _tick();
    }

    function install(uint256 c, address holder, uint256 pid, address owner) internal override {
        if (holder != owner) { vm.prank(holder); g.transferFrom(holder, owner, c); _tick(); }
        vm.prank(owner); g.transferToParent(owner, address(g), pid, c, ""); _tick();
    }

    function remove(uint256 c, uint256 pid, address owner, address to) internal override {
        vm.prank(owner); g.transferChild(pid, to, address(g), c); _tick();
    }

    function sell(uint256 pid, address seller, address to) internal override {
        vm.prank(seller); g.safeTransferFrom(seller, to, pid, ""); _tick();      // cascades to the children
    }

    function componentsOf(uint256 pid) internal view override returns (uint256[] memory ids) {
        uint256[] memory children = g.getChildTokens(pid);
        uint256 n;
        for (uint256 i = 0; i < children.length; i++) if (children[i] >= COMPONENT_OFFSET) n++;
        ids = new uint256[](n);
        n = 0;
        for (uint256 i = 0; i < children.length; i++) if (children[i] >= COMPONENT_OFFSET) ids[n++] = children[i];
    }

    function controllerOf(uint256 c) internal view override returns (address) {
        return g.ownerOf(c);
    }

    function probes() internal override {
        // what the on-chain graph edges cost: the same 50 components with and without 49 two-way edges
        _begin(); _mint(alice, 50, 0);  uint256 plain = gas;
        _begin(); _mint(alice, 50, 49); _row("gas_per_graph_edge", 49, 1, (gas - plain) / 49);

        uint256 pA = _mint(alice, 10, 0);
        uint256 pM = _mint(mallory, 0, 0);
        uint256[] memory parts = componentsOf(pA);
        uint256 loose = newComponent(contractor);

        vm.prank(mallory);
        (bool ok,) = address(g).call(abi.encodeCall(g.transferToParent, (contractor, address(g), pM, loose, "")));
        _row("probe_pull_component_without_holder_consent", 0, 0, ok ? 1 : 0);

        // the holder links a component to somebody else's property; nobody asks the owner
        vm.prank(contractor);
        (ok,) = address(g).call(abi.encodeCall(g.transferToParent, (contractor, address(g), pA, loose, "")));
        _row("probe_attach_without_owner_consent", 0, 0, ok ? 1 : 0);
        _row("probe_linked_component_still_owned_by_outsider", 0, 0, g.ownerOf(loose) == contractor ? 1 : 0);

        // an installed component is sold on its own; the link to the property stays
        vm.prank(alice);
        (ok,) = address(g).call(abi.encodeCall(g.transferFrom, (alice, mallory, parts[0])));
        _row("probe_installed_component_sold_separately", 0, 0, ok ? 1 : 0);
        _row("probe_seller_removes_component_during_escrow", 0, 0, 1);              // there is no escrow

        // ... and from then on the property cannot be sold with the cascading transfer
        vm.prank(alice);
        (ok,) = address(g).call(abi.encodeWithSignature("safeTransferFrom(address,address,uint256,bytes)",
                                                        alice, buyer, pA, ""));
        _row("probe_sale_still_possible_after_separate_component_sale", 0, 0, ok ? 1 : 0);

        // a plain ERC-721 transfer moves the property but none of its components
        uint256 pB = _mint(alice, 10, 0);
        parts = componentsOf(pB);
        vm.prank(alice);
        (ok,) = address(g).call(abi.encodeCall(g.transferFrom, (alice, buyer, pB)));
        _row("probe_transfer_without_notary", 0, 0, ok ? 1 : 0);
        uint256 followed;
        for (uint256 k = 0; k < parts.length; k++) if (g.ownerOf(parts[k]) == buyer) followed++;
        _row("probe_components_with_buyer_after_plain_transfer", 10, 0, followed);
    }
}
