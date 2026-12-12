// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";

import {MutualAidSociety} from "../src/MutualAidSociety.sol";
import {Assembly} from "../src/Assembly.sol";
import {SocietyTimelock} from "../src/SocietyTimelock.sol";
import {CommitteeAttestedVerifier} from "../src/verifiers/CommitteeAttestedVerifier.sol";
import {ISociety} from "../src/interfaces/ISociety.sol";
import {SafeAddresses, SepoliaAddresses, ISafe, ISafeProxyFactory, IMultiSend, ICreateCall} from "./Addresses.sol";

/// @title Deploy
/// @notice Deploys the society from a Safe. The broadcasting key only signs as an owner of the
///         Safe: every contract is created by the Safe itself (CREATE, through Safe's CreateCall
///         library), and every privileged role is fixed at construction to the timelock, the Safe
///         or the assembly. No key ever holds a role, even for one transaction.
///
///         Environment:
///           COMMITTEE        comma-separated committee addresses (required)
///           THRESHOLD        committee letters needed to pass a decision (default 2)
///           SAFE             an existing Safe to deploy from; the broadcaster must be an owner and
///                            the threshold 1. If unset, a new 1-of-1 Safe is created.
///           TIMELOCK_DELAY   seconds (default 1 day)
///           VETO_WINDOW      seconds (default 1 day)
///           USDT, AAVE_POOL, A_TOKEN   override the Sepolia defaults (required on other chains)
///           LOCALITY, REQUIRES, GROUP_ROOT   the society's Souspli-side description
contract Deploy is Script {
    struct Plan {
        address safe;
        address timelock;
        address societyImpl;
        address assemblyImpl;
        address verifier;
        address society;
        address assemblyProxy;
    }

    function run() external {
        address owner = msg.sender;
        address[] memory committee = vm.envAddress("COMMITTEE", ",");
        bytes32 prog = sha256(vm.readFileBinary("souspli/aid-voice.html"));
        bool sepolia = block.chainid == SepoliaAddresses.CHAIN_ID;
        address usdt = vm.envOr("USDT", sepolia ? SepoliaAddresses.USDT : address(0));
        address aavePool = vm.envOr("AAVE_POOL", sepolia ? SepoliaAddresses.AAVE_POOL : address(0));
        address aToken = vm.envOr("A_TOKEN", sepolia ? SepoliaAddresses.A_USDT : address(0));
        require(usdt != address(0), "USDT not set");

        vm.startBroadcast();

        Plan memory p;
        p.safe = vm.envOr("SAFE", address(0));
        if (p.safe == address(0)) p.safe = _createSafe(owner);

        // Contracts created by the Safe get addresses from its own creation nonce, so the whole
        // set is known in advance and each can be handed the others at construction.
        uint64 n = vm.getNonce(p.safe);
        p.timelock = vm.computeCreateAddress(p.safe, n);
        p.societyImpl = vm.computeCreateAddress(p.safe, n + 1);
        p.assemblyImpl = vm.computeCreateAddress(p.safe, n + 2);
        p.verifier = vm.computeCreateAddress(p.safe, n + 3);
        p.society = vm.computeCreateAddress(p.safe, n + 4);
        p.assemblyProxy = vm.computeCreateAddress(p.safe, n + 5);

        address[] memory safeOnly = new address[](1);
        safeOnly[0] = p.safe;

        // Three Safe transactions, to stay under the per-transaction gas cap.
        _create2(
            p.safe,
            owner,
            abi.encodePacked(
                type(SocietyTimelock).creationCode,
                abi.encode(vm.envOr("TIMELOCK_DELAY", uint256(1 days)), safeOnly, safeOnly, p.assemblyProxy)
            ),
            type(MutualAidSociety).creationCode
        );
        _create2(
            p.safe,
            owner,
            type(Assembly).creationCode,
            abi.encodePacked(type(CommitteeAttestedVerifier).creationCode, abi.encode(p.assemblyProxy))
        );

        ISociety.Init memory si = ISociety.Init({
            admin: p.timelock,
            guardian: p.safe,
            usdt: usdt,
            assemblyAddr: p.assemblyProxy,
            verifier: p.verifier,
            aavePool: aavePool,
            aToken: aToken,
            groupRoot: vm.envOr("GROUP_ROOT", bytes32(0)),
            locality: vm.envOr("LOCALITY", string("Chiang Mai")),
            requires: vm.envOr("REQUIRES", string("passport age>=18 nationality=THA")),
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
        bytes32[] memory programs = new bytes32[](1);
        programs[0] = prog;
        Assembly.Init memory ai = Assembly.Init({
            admin: p.timelock,
            timelock: p.timelock,
            society: p.society,
            admissions: p.verifier,
            committee: committee,
            threshold: uint32(vm.envOr("THRESHOLD", uint256(2))),
            vetoWindow: uint32(vm.envOr("VETO_WINDOW", uint256(1 days))),
            vetoBps: 2000,
            vetoMin: 2,
            programs: programs
        });
        // Each proxy is created with its initialisation, so it never exists uninitialised.
        _create2(
            p.safe,
            owner,
            abi.encodePacked(
                type(TransparentUpgradeableProxy).creationCode,
                abi.encode(p.societyImpl, p.timelock, abi.encodeCall(MutualAidSociety.initialize, (si)))
            ),
            abi.encodePacked(
                type(TransparentUpgradeableProxy).creationCode,
                abi.encode(p.assemblyImpl, p.timelock, abi.encodeCall(Assembly.initialize, (ai)))
            )
        );

        vm.stopBroadcast();

        require(p.timelock.code.length != 0 && p.verifier.code.length != 0, "creation failed");
        require(p.society.code.length != 0 && p.assemblyProxy.code.length != 0, "proxy creation failed");
        _save(p, usdt, aavePool, aToken, prog);
    }

    function _createSafe(address owner) internal returns (address safe) {
        address[] memory owners = new address[](1);
        owners[0] = owner;
        bytes memory setup = abi.encodeCall(
            ISafe.setup, (owners, 1, address(0), "", SafeAddresses.FALLBACK_HANDLER, address(0), 0, payable(address(0)))
        );
        safe = ISafeProxyFactory(SafeAddresses.PROXY_FACTORY)
            .createProxyWithNonce(
                SafeAddresses.SINGLETON_L2, setup, uint256(keccak256(abi.encode("suiiuris", block.timestamp)))
            );
        console.log("Safe created", safe);
    }

    /// @dev One Safe transaction: MultiSend (delegatecall) of two CreateCall.performCreate (delegatecall).
    function _create2(address safe, address owner, bytes memory initCodeA, bytes memory initCodeB) internal {
        bytes memory batch = abi.encodePacked(_createTx(initCodeA), _createTx(initCodeB));
        // A Safe owner who sends the transaction approves it by doing so: r = owner, v = 1.
        bytes memory approval = abi.encodePacked(uint256(uint160(owner)), bytes32(0), uint8(1));
        bool ok = ISafe(safe)
            .execTransaction(
                SafeAddresses.MULTI_SEND,
                0,
                abi.encodeCall(IMultiSend.multiSend, (batch)),
                1,
                0,
                0,
                0,
                address(0),
                payable(address(0)),
                approval
            );
        require(ok, "Safe transaction failed");
    }

    function _createTx(bytes memory initCode) internal pure returns (bytes memory) {
        bytes memory data = abi.encodeCall(ICreateCall.performCreate, (0, initCode));
        return abi.encodePacked(uint8(1), SafeAddresses.CREATE_CALL, uint256(0), data.length, data);
    }

    function _save(Plan memory p, address usdt, address aavePool, address aToken, bytes32 prog) internal {
        string memory k = "deployment";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "safe", p.safe);
        vm.serializeAddress(k, "timelock", p.timelock);
        vm.serializeAddress(k, "society", p.society);
        vm.serializeAddress(k, "societyImplementation", p.societyImpl);
        vm.serializeAddress(k, "societyProxyAdmin", _admin(p.society));
        vm.serializeAddress(k, "assembly", p.assemblyProxy);
        vm.serializeAddress(k, "assemblyImplementation", p.assemblyImpl);
        vm.serializeAddress(k, "assemblyProxyAdmin", _admin(p.assemblyProxy));
        vm.serializeAddress(k, "verifier", p.verifier);
        vm.serializeAddress(k, "usdt", usdt);
        vm.serializeAddress(k, "aavePool", aavePool);
        vm.serializeAddress(k, "aToken", aToken);
        string memory json = vm.serializeBytes32(k, "aidVoiceProgram", prog);
        string memory path = string.concat("deployments/suiiuris-", vm.toString(block.chainid), ".json");
        vm.writeJson(json, path);
        console.log("Saved", path);
    }

    function _admin(address proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(proxy, ERC1967Utils.ADMIN_SLOT))));
    }
}
