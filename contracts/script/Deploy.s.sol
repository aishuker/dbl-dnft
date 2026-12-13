// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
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

/// Deploys the six contracts and the stand-in euro token, connects them and grants the roles they need on
/// each other. The broadcaster becomes the admin; roles for people (oracle, notary, assessor, ...) are granted
/// afterwards (locally by analysis/replay/seed.py). Addresses are written to deployments/<chainId>.json.
///
///   forge script script/Deploy.s.sol --rpc-url http://127.0.0.1:8545 --broadcast --private-key <key>
contract Deploy is Script {
    function run() external {
        vm.startBroadcast();
        (, address admin,) = vm.readCallers();

        PropertyRegistry reg  = new PropertyRegistry(admin);
        AttestationHub hub    = new AttestationHub(admin, IPropertyRegistry(address(reg)));
        ComponentToken comp   = new ComponentToken(admin);
        Composition cmp       = new Composition(admin, IPropertyRegistry(address(reg)), IComponentToken(address(comp)));
        GovernanceModule gov  = new GovernanceModule(admin, IPropertyRegistry(address(reg)), IAttestationHub(address(hub)));
        SaleEscrow escrow     = new SaleEscrow(admin, IPropertyRegistry(address(reg)));
        MockEMT eur           = new MockEMT(admin);

        reg.setLinks(address(gov), address(hub), address(cmp));
        comp.setComposition(address(cmp));
        reg.grantRole(reg.UPDATER_ROLE(), address(hub));        // the hub moves metadata pointers
        reg.grantRole(reg.NOTARY_ROLE(), address(escrow));      // the payment escrow opens registry escrows
        gov.grantRole(gov.EXECUTOR_ROLE(), address(reg));       // the registry uses up approvals
        comp.grantRole(comp.MINTER_ROLE(), address(cmp));       // surveys mint components in place
        vm.stopBroadcast();

        string memory o = "deployment";
        vm.serializeAddress(o, "admin", admin);
        vm.serializeAddress(o, "PropertyRegistry", address(reg));
        vm.serializeAddress(o, "AttestationHub", address(hub));
        vm.serializeAddress(o, "ComponentToken", address(comp));
        vm.serializeAddress(o, "Composition", address(cmp));
        vm.serializeAddress(o, "GovernanceModule", address(gov));
        vm.serializeAddress(o, "SaleEscrow", address(escrow));
        string memory json = vm.serializeAddress(o, "MockEMT", address(eur));
        vm.writeJson(json, string.concat("deployments/", vm.toString(block.chainid), ".json"));
    }
}
