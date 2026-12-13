// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

/// One benchmark for every design of the building–component structure. Each variant implements the operations
/// below with its own contracts; the benchmark runs the same steps on each and writes bench/<variant>.csv.
///
/// Gas is the execution gas of each call plus the 21,000 base cost of a transaction; calldata cost is left out.
/// Run with isolation, so that every call is its own transaction (no storage stays warm between calls):
///   FOUNDRY_PROFILE=variants forge test --isolate
abstract contract VariantBench is Test {
    address alice      = makeAddr("alice");            // owner of the first property
    address carol      = makeAddr("carol");            // owner of the second property
    address buyer      = makeAddr("buyer");
    address contractor = makeAddr("contractor");       // holds loose components
    address mallory    = makeAddr("mallory");          // owns a property of her own

    string constant CID = "bafkreigh2akiscaildcqabsyg3dfr6chu3fgpregiymsck7e7aqa4s52zy";   // length of a real CIDv1

    uint256 constant BASE_GAS = 21_000;

    uint256 internal txs;                              // transactions and gas of the operation being measured
    uint256 internal gas;
    uint256 internal seq;                              // for unique identifiers
    string internal file;

    // ------------------------------------------------------------------ what a variant provides
    function label() internal pure virtual returns (string memory);
    function deploy() internal virtual;
    /// A property with n components already recorded in it (measured: counts into txs and gas).
    function newProperty(address owner, uint256 n) internal virtual returns (uint256 propertyId);
    /// A loose component held by `holder`.
    function newComponent(address holder) internal virtual returns (uint256 componentId);
    /// Installation with the consent of the holder and of the property owner.
    function install(uint256 componentId, address holder, uint256 propertyId, address owner) internal virtual;
    function remove(uint256 componentId, uint256 propertyId, address owner, address to) internal virtual;
    /// A complete sale, with whatever the variant demands (e.g. a notary).
    function sell(uint256 propertyId, address seller, address to) internal virtual;
    function componentsOf(uint256 propertyId) internal view virtual returns (uint256[] memory);
    /// Who decides over the component now.
    function controllerOf(uint256 componentId) internal view virtual returns (address);
    /// Variant-specific checks; each writes rows with value 0 (refused) or 1 (possible).
    function probes() internal virtual;

    // ------------------------------------------------------------------ measuring
    function _tick() internal {
        // decoded by hand: the installed forge returns fewer fields than this forge-std's Vm.Gas struct has
        (, bytes memory ret) = address(vm).staticcall(abi.encodeWithSignature("lastCallGas()"));
        (, uint64 used) = abi.decode(ret, (uint64, uint64));
        gas += used + BASE_GAS;
        txs += 1;
    }

    function _begin() internal { txs = 0; gas = 0; }

    function _row(string memory metric, uint256 n, uint256 transactions, uint256 value) internal {
        vm.writeLine(file, string.concat(label(), ",", metric, ",", vm.toString(n), ",",
                                         vm.toString(transactions), ",", vm.toString(value)));
    }

    function _end(string memory metric, uint256 n) internal { _row(metric, n, txs, gas); }

    function _id(string memory prefix) internal returns (string memory) {
        return string.concat(prefix, vm.toString(++seq));
    }

    // ------------------------------------------------------------------ the benchmark
    function test_bench() public {
        file = string.concat("bench/", label(), ".csv");
        vm.writeFile(file, "variant,metric,n,transactions,value\n");
        deploy();

        // single operations
        _begin(); uint256 p1 = newProperty(alice, 0);          _end("mint_property", 0);
        _begin(); uint256 p2 = newProperty(carol, 0);
        newProperty(buyer, 0);                                 // so that no sale below is the buyer's first token
        _begin(); uint256 c = newComponent(contractor);        _end("mint_loose_component", 0);
        _begin(); install(c, contractor, p1, alice);           _end("install_component", 0);
        assertEq(controllerOf(c), alice, "installed: the property owner decides");
        _begin(); remove(c, p1, alice, alice);                 _end("remove_component", 0);
        assertEq(controllerOf(c), alice, "removed: held by the receiver");
        _begin(); install(c, alice, p2, carol);                _end("reinstall_in_other_property", 0);
        assertEq(controllerOf(c), carol, "reused: the new property's owner decides");

        // bringing an existing building on-chain, and selling it, as the number of components grows
        uint256[6] memory sizes = [uint256(0), 1, 10, 50, 100, 200];
        for (uint256 i = 0; i < sizes.length; i++) {
            uint256 n = sizes[i];
            _begin(); uint256 p = newProperty(alice, n);        _end("onboard_property_with_components", n);
            uint256[] memory parts = componentsOf(p);
            assertEq(parts.length, n, "component count");
            _begin(); sell(p, alice, buyer);                    _end("sale", n);
            uint256 followed;
            for (uint256 k = 0; k < parts.length; k++) if (controllerOf(parts[k]) == buyer) followed++;
            _row("components_with_buyer_after_sale", n, 0, followed);
        }

        probes();
    }
}
