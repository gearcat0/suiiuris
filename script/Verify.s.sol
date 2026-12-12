// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {MutualAidSociety} from "../src/MutualAidSociety.sol";
import {Assembly} from "../src/Assembly.sol";
import {SocietyTimelock} from "../src/SocietyTimelock.sol";
import {CommitteeAttestedVerifier} from "../src/verifiers/CommitteeAttestedVerifier.sol";
import {ISafe} from "./Addresses.sol";

/// @title Verify
/// @notice Checks a live deployment against deployments/suiiuris-<chainid>.json: who controls
///         what, and that nothing is controlled by a plain key. Reverts on the first failure.
///         Set DEPLOYER to the key that broadcast the deployment to check it holds nothing.
contract Verify is Script {
    function run() external view {
        string memory json = vm.readFile(string.concat("deployments/suiiuris-", vm.toString(block.chainid), ".json"));
        address safe = vm.parseJsonAddress(json, ".safe");
        SocietyTimelock timelock = SocietyTimelock(payable(vm.parseJsonAddress(json, ".timelock")));
        MutualAidSociety society = MutualAidSociety(vm.parseJsonAddress(json, ".society"));
        Assembly assembly_ = Assembly(vm.parseJsonAddress(json, ".assembly"));
        CommitteeAttestedVerifier verifier = CommitteeAttestedVerifier(vm.parseJsonAddress(json, ".verifier"));
        address deployer = vm.envOr("DEPLOYER", address(0));

        _check(safe.code.length != 0, "admin is a contract (Safe)");
        console.log("  Safe threshold", ISafe(safe).getThreshold(), "of", ISafe(safe).getOwners().length);

        // Proxies: implementation as recorded, admin owned by the timelock.
        _proxy(address(society), vm.parseJsonAddress(json, ".societyImplementation"), address(timelock), "society");
        _proxy(address(assembly_), vm.parseJsonAddress(json, ".assemblyImplementation"), address(timelock), "assembly");

        // Timelock: Safe proposes and executes, assembly cancels, nobody administers.
        _check(timelock.hasRole(timelock.PROPOSER_ROLE(), safe), "timelock proposer is the Safe");
        _check(timelock.hasRole(timelock.EXECUTOR_ROLE(), safe), "timelock executor is the Safe");
        _check(timelock.hasRole(timelock.CANCELLER_ROLE(), address(assembly_)), "assembly can cancel (member veto)");
        _check(!timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), safe), "Safe does not administer the timelock");
        _check(timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), address(timelock)), "timelock administers itself only");
        _check(timelock.getMinDelay() > 0, "timelock has a delay");
        console.log("  timelock delay (s)", timelock.getMinDelay());

        // Society.
        _check(society.hasRole(society.DEFAULT_ADMIN_ROLE(), address(timelock)), "society admin is the timelock");
        _check(!society.hasRole(society.DEFAULT_ADMIN_ROLE(), safe), "Safe is not society admin directly");
        _check(society.hasRole(society.PAUSER_ROLE(), safe), "Safe may pause");
        (address usdt, address assemblyAddr, address verifierAddr, address pool, address aToken,,,) = society.config();
        _check(assemblyAddr == address(assembly_), "society listens to the assembly");
        _check(verifierAddr == address(verifier), "society uses the recorded verifier");
        _check(usdt == vm.parseJsonAddress(json, ".usdt"), "USDT as recorded");
        _check(pool == vm.parseJsonAddress(json, ".aavePool"), "Aave pool as recorded");
        _check(aToken == vm.parseJsonAddress(json, ".aToken"), "aToken as recorded");
        _check(!society.paused(), "society is not paused");

        // Assembly.
        _check(assembly_.hasRole(assembly_.DEFAULT_ADMIN_ROLE(), address(timelock)), "assembly admin is the timelock");
        (address soc, address tl, address admissions,,,) = assembly_.config();
        _check(soc == address(society) && tl == address(timelock), "assembly points at society and timelock");
        _check(admissions == address(verifier), "assembly writes admissions to the verifier");
        _check(verifier.assemblyAddr() == address(assembly_), "verifier accepts the assembly only");
        _check(assembly_.isProgram(vm.parseJsonBytes32(json, ".aidVoiceProgram")), "aid-voice program is allowed");
        _check(
            sha256(vm.readFileBinary("souspli/aid-voice.html")) == vm.parseJsonBytes32(json, ".aidVoiceProgram"),
            "allowed program is souspli/aid-voice.html"
        );

        if (deployer != address(0)) {
            _check(!society.hasRole(society.DEFAULT_ADMIN_ROLE(), deployer), "deployer key: no society admin");
            _check(!society.hasRole(society.PAUSER_ROLE(), deployer), "deployer key: no pauser");
            _check(!assembly_.hasRole(assembly_.DEFAULT_ADMIN_ROLE(), deployer), "deployer key: no assembly admin");
            _check(!timelock.hasRole(timelock.PROPOSER_ROLE(), deployer), "deployer key: no timelock proposer");
            _check(!timelock.hasRole(timelock.EXECUTOR_ROLE(), deployer), "deployer key: no timelock executor");
            _check(!timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), deployer), "deployer key: no timelock admin");
        }
        console.log("All checks passed.");
    }

    function _proxy(address proxy, address implementation, address timelock, string memory name) internal view {
        address impl = address(uint160(uint256(vm.load(proxy, ERC1967Utils.IMPLEMENTATION_SLOT))));
        address admin = address(uint160(uint256(vm.load(proxy, ERC1967Utils.ADMIN_SLOT))));
        _check(impl == implementation, string.concat(name, " implementation as recorded"));
        _check(Ownable(admin).owner() == timelock, string.concat(name, " proxy admin is owned by the timelock"));
    }

    function _check(bool ok, string memory what) internal pure {
        require(ok, string.concat("FAILED: ", what));
        console.log("  ok", what);
    }
}
