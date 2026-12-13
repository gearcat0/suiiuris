// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";

import {MutualAidSociety} from "../../src/MutualAidSociety.sol";
import {ISociety} from "../../src/interfaces/ISociety.sol";
import {IEligibilityVerifier} from "../../src/interfaces/IExternal.sol";
import {SepoliaAddresses} from "../../script/Addresses.sol";

interface IFaucet {
    function mint(address token, address to, uint256 amount) external returns (uint256);
}

interface IPoolLike {
    function ADDRESSES_PROVIDER() external view returns (address);
}

interface IProviderLike {
    function getPoolConfigurator() external view returns (address);
    function getACLManager() external view returns (address);
    function getACLAdmin() external view returns (address);
}

interface IACLLike {
    function addPoolAdmin(address admin) external;
}

interface IConfiguratorLike {
    function setSupplyCap(address asset, uint256 newSupplyCap) external;
}

contract EveryoneVerifier is IEligibilityVerifier {
    function check(address member, bytes calldata) external pure returns (bytes32) {
        return keccak256(abi.encode(member));
    }
}

/// @notice The treasury against Aave v3's real Sepolia deployment and its test USDT.
///         Runs only when SEPOLIA_RPC_URL is set:  forge test --match-path 'test/fork/*'
contract AaveSepoliaForkTest is Test {
    IERC20 internal usdt = IERC20(SepoliaAddresses.USDT);
    IERC20 internal aToken = IERC20(SepoliaAddresses.A_USDT);
    MutualAidSociety internal society;
    address internal assemblyAddr = makeAddr("assembly");
    address internal timelock = makeAddr("timelock");
    address[] internal members;
    bool internal forked;

    function setUp() public {
        string memory rpc = vm.envOr("SEPOLIA_RPC_URL", string(""));
        if (bytes(rpc).length == 0) return;
        // Set FORK_BLOCK to pin the run to one block, so that it can be repeated. That needs a node
        // which keeps old state; the public ones serve only the last few hundred blocks.
        uint256 pin = vm.envOr("FORK_BLOCK", uint256(0));
        if (pin == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, pin);
        forked = true;

        ISociety.Init memory init = ISociety.Init({
            admin: timelock,
            guardian: address(0),
            usdt: address(usdt),
            assemblyAddr: assemblyAddr,
            verifier: address(new EveryoneVerifier()),
            aavePool: SepoliaAddresses.AAVE_POOL,
            aToken: address(aToken),
            groupRoot: bytes32(0),
            locality: "fork",
            requires: "",
            params: ISociety.Params({
                depositAmount: 500e6,
                noShowPenalty: 5e6,
                falseClaimPenalty: 25e6,
                feeBps: 200,
                rewardBps: 200,
                idleTargetBps: 5000,
                idleBandBps: 500,
                claimWindow: 10 minutes,
                payWindow: 30 minutes,
                repayPeriod: 14 days,
                exitNotice: 7 days,
                maxMembers: 200
            })
        });
        society = MutualAidSociety(
            address(
                new TransparentUpgradeableProxy(
                    address(new MutualAidSociety()), timelock, abi.encodeCall(MutualAidSociety.initialize, (init))
                )
            )
        );
        for (uint256 i; i < 10; ++i) {
            address m = makeAddr(string.concat("member", vm.toString(i)));
            members.push(m);
            IFaucet(SepoliaAddresses.AAVE_FAUCET).mint(address(usdt), m, 2000e6);
            vm.startPrank(m);
            (bool ok,) = address(usdt).call(abi.encodeWithSignature("approve(address,uint256)", society, 2000e6));
            require(ok);
            society.join("");
            vm.stopPrank();
        }
    }

    /// @dev Aave's Sepolia USDT market sits above its supply cap. Lift it, as Aave's admin.
    function _liftSupplyCap() internal {
        IProviderLike provider = IProviderLike(IPoolLike(SepoliaAddresses.AAVE_POOL).ADDRESSES_PROVIDER());
        address aclAdmin = provider.getACLAdmin();
        IACLLike acl = IACLLike(provider.getACLManager());
        vm.prank(aclAdmin);
        acl.addPoolAdmin(address(this));
        IConfiguratorLike(provider.getPoolConfigurator()).setSupplyCap(address(usdt), 0);
    }

    function test_fork_tenMembers_halfOf5000GoesToAaveAndEarns() public {
        if (!forked) return;
        _liftSupplyCap();
        assertEq(usdt.balanceOf(address(society)), 5000e6);

        society.rebalance();
        assertEq(usdt.balanceOf(address(society)), 2500e6);
        assertApproxEqAbs(aToken.balanceOf(address(society)), 2500e6, 2);

        // Interest accrues to the reserve; collateral is untouched.
        skip(90 days);
        uint256 reserve = society.reserve();
        assertGt(aToken.balanceOf(address(society)), 2500e6, "no interest");
        assertEq(reserve, society.totalAssets() - 5000e6);

        // A payout larger than what is idle pulls the difference back out of Aave.
        address requester;
        for (uint256 i; i < 6; ++i) {
            requester = members[i];
            vm.prank(requester);
            uint256 id = society.request(500e6, new address[](0), bytes32(0));
            vm.startPrank(members[9]);
            society.claim(id);
            society.submitReceipt(id, bytes32(0));
            vm.stopPrank();
            vm.prank(requester);
            society.acknowledge(id);
        }
        uint256 before = usdt.balanceOf(members[9]);
        vm.prank(members[9]);
        society.collect();
        assertEq(usdt.balanceOf(members[9]) - before, 3000e6);
        (uint256 collateral, uint256 credit, uint256 receivable) = society.totals();
        assertGe(society.totalAssets() + receivable, collateral + credit);

        // The admin can take everything out of Aave.
        vm.prank(timelock);
        society.setAave(address(0), address(0));
        assertEq(aToken.balanceOf(address(society)), 0);
        assertGe(usdt.balanceOf(address(society)), 2000e6);
    }

    function test_fork_supplyCapReached_fundsStayIdleAndNothingBreaks() public {
        if (!forked) return;
        society.rebalance(); // Aave refuses with error 51 (supply cap exceeded)
        assertEq(usdt.balanceOf(address(society)), 5000e6);
        assertEq(aToken.balanceOf(address(society)), 0);
        assertEq(usdt.allowance(address(society), SepoliaAddresses.AAVE_POOL), 0);
    }
}
