// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Base} from "../utils/Base.sol";
import {MutualAidSociety} from "../../src/MutualAidSociety.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";

contract MutualAidSocietyV2 is MutualAidSociety {
    function version() external pure returns (uint256) {
        return 2;
    }
}

contract UpgradeTest is Base {
    ProxyAdmin internal proxyAdmin;

    function setUp() public override {
        super.setUp();
        _joinAll();
        proxyAdmin = ProxyAdmin(address(uint160(uint256(vm.load(address(society), ERC1967Utils.ADMIN_SLOT)))));
    }

    function test_proxyAdminIsOwnedByTimelock_andNobodyAdministersTheTimelock() public view {
        assertEq(proxyAdmin.owner(), address(timelock));
        assertFalse(timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), safe));
        assertFalse(timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), address(this)));
        assertTrue(timelock.hasRole(timelock.PROPOSER_ROLE(), safe));
        assertTrue(timelock.hasRole(timelock.EXECUTOR_ROLE(), safe));
        assertTrue(timelock.hasRole(timelock.CANCELLER_ROLE(), address(assembly_)));
        assertFalse(society.hasRole(society.DEFAULT_ADMIN_ROLE(), safe));
        assertTrue(society.hasRole(society.DEFAULT_ADMIN_ROLE(), address(timelock)));
    }

    function test_upgrade_onlyThroughTimelockAfterDelay_stateSurvives() public {
        address v2 = address(new MutualAidSocietyV2());
        bytes memory call =
            abi.encodeCall(ProxyAdmin.upgradeAndCall, (ITransparentUpgradeableProxy(address(society)), v2, ""));

        vm.prank(safe);
        vm.expectRevert();
        proxyAdmin.upgradeAndCall(ITransparentUpgradeableProxy(address(society)), v2, "");

        vm.startPrank(safe);
        timelock.schedule(address(proxyAdmin), 0, call, bytes32(0), bytes32(0), TIMELOCK_DELAY);
        vm.expectRevert();
        timelock.execute(address(proxyAdmin), 0, call, bytes32(0), bytes32(0));
        skip(TIMELOCK_DELAY);
        timelock.execute(address(proxyAdmin), 0, call, bytes32(0), bytes32(0));
        vm.stopPrank();

        assertEq(MutualAidSocietyV2(address(society)).version(), 2);
        assertEq(society.activeCount(), 5);
        assertEq(society.member(alice).collateral, DEPOSIT);
    }

    function test_implementationCannotBeInitialized() public {
        MutualAidSociety impl = new MutualAidSociety();
        MutualAidSociety.Init memory init;
        vm.expectRevert();
        impl.initialize(init);
    }
}
