// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";

import {MutualAidSociety} from "../../src/MutualAidSociety.sol";
import {Assembly} from "../../src/Assembly.sol";
import {SocietyTimelock} from "../../src/SocietyTimelock.sol";
import {CommitteeAttestedVerifier} from "../../src/verifiers/CommitteeAttestedVerifier.sol";
import {ISociety} from "../../src/interfaces/ISociety.sol";
import {MockUSDT} from "../mocks/MockUSDT.sol";
import {MockAavePool, MockAToken} from "../mocks/MockAave.sol";
import {Letters} from "./Letters.sol";

/// @notice Deploys the whole system the way the deploy script does, with mocks for USDT and Aave.
abstract contract Base is Test {
    uint128 internal constant DEPOSIT = 500e6;
    uint256 internal constant TIMELOCK_DELAY = 1 days;
    uint32 internal constant VETO_WINDOW = 1 days;

    MockUSDT internal usdt;
    MockAavePool internal pool;
    MockAToken internal aToken;
    SocietyTimelock internal timelock;
    CommitteeAttestedVerifier internal verifier;
    MutualAidSociety internal society;
    Assembly internal assembly_;
    bytes32 internal prog;

    address internal safe = makeAddr("safe");
    address internal alice;
    address internal bob;
    address internal carol;
    address internal dave;
    address internal erin;
    mapping(address => uint256) internal keyOf;
    uint256 internal saltCounter;

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        alice = _actor("alice");
        bob = _actor("bob");
        carol = _actor("carol");
        dave = _actor("dave");
        erin = _actor("erin");

        usdt = new MockUSDT();
        pool = new MockAavePool(usdt);
        aToken = pool.aToken();
        prog = sha256(vm.readFileBinary("souspli/aid-voice.html"));

        MutualAidSociety societyImpl = new MutualAidSociety();
        Assembly assemblyImpl = new Assembly();

        uint256 nonce = vm.getNonce(address(this));
        address timelockAt = vm.computeCreateAddress(address(this), nonce);
        address verifierAt = vm.computeCreateAddress(address(this), nonce + 1);
        address societyAt = vm.computeCreateAddress(address(this), nonce + 2);
        address assemblyAt = vm.computeCreateAddress(address(this), nonce + 3);

        address[] memory one = new address[](1);
        one[0] = safe;
        timelock = new SocietyTimelock(TIMELOCK_DELAY, one, one, assemblyAt);
        verifier = new CommitteeAttestedVerifier(assemblyAt);

        ISociety.Init memory si = ISociety.Init({
            admin: timelockAt,
            guardian: safe,
            usdt: address(usdt),
            assemblyAddr: assemblyAt,
            verifier: verifierAt,
            aavePool: address(pool),
            aToken: address(aToken),
            groupRoot: keccak256("group"),
            locality: "Chiang Mai",
            requires: "passport age>=18 nationality=THA",
            params: defaultParams()
        });
        society = MutualAidSociety(
            address(
                new TransparentUpgradeableProxy(
                    address(societyImpl), timelockAt, abi.encodeCall(MutualAidSociety.initialize, (si))
                )
            )
        );

        address[] memory committee = new address[](3);
        (committee[0], committee[1], committee[2]) = (alice, bob, carol);
        bytes32[] memory programs = new bytes32[](1);
        programs[0] = prog;
        Assembly.Init memory ai = Assembly.Init({
            admin: timelockAt,
            timelock: timelockAt,
            society: societyAt,
            admissions: verifierAt,
            committee: committee,
            threshold: 2,
            vetoWindow: VETO_WINDOW,
            vetoBps: 2000,
            vetoMin: 2,
            programs: programs
        });
        assembly_ = Assembly(
            address(
                new TransparentUpgradeableProxy(
                    address(assemblyImpl), timelockAt, abi.encodeCall(Assembly.initialize, (ai))
                )
            )
        );
        assertEq(address(timelock), timelockAt);
        assertEq(address(verifier), verifierAt);
        assertEq(address(society), societyAt);
        assertEq(address(assembly_), assemblyAt);
    }

    function defaultParams() internal pure returns (ISociety.Params memory) {
        return ISociety.Params({
            depositAmount: DEPOSIT,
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
        });
    }

    function _actor(string memory name) internal returns (address a) {
        uint256 k;
        (a, k) = makeAddrAndKey(name);
        keyOf[a] = k;
    }

    // ── letters ──────────────────────────────────────────────────────────────

    function _letter(address author, bytes32 id, Assembly.Stance stance)
        internal
        view
        returns (Assembly.Letter memory)
    {
        return _letterSignedBy(keyOf[author], author, id, stance);
    }

    function _letterSignedBy(uint256 key, address author, bytes32 id, Assembly.Stance stance)
        internal
        view
        returns (Assembly.Letter memory)
    {
        bytes32 man = assembly_.expectedManifest(id, prog, stance);
        return Assembly.Letter({envelope: Letters.envelope(key, author, man), prog: prog, stance: stance});
    }

    function _voice(bytes32 id, address author, Assembly.Stance stance) internal {
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(author, id, stance);
        assembly_.submitLetters(id, letters);
    }

    /// @dev expectRevert has to sit directly before the submission, after the letter is built.
    function _voiceReverts(bytes memory err, bytes32 id, address author, Assembly.Stance stance) internal {
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(author, id, stance);
        vm.expectRevert(err);
        assembly_.submitLetters(id, letters);
    }

    function _propose(Assembly.Kind kind, bytes memory payload) internal returns (bytes32) {
        return assembly_.propose(kind, payload, bytes32(++saltCounter));
    }

    /// @dev Two committee letters, wait out the veto window, execute.
    function _committeeDecides(Assembly.Kind kind, bytes memory payload) internal returns (bytes32 id) {
        id = _propose(kind, payload);
        // While the society is tiny, one or two members are already a majority and carry it at once.
        _voice(id, alice, Assembly.Stance.For);
        if (assembly_.decision(id).state == Assembly.State.Executed) return id;
        _voice(id, bob, Assembly.Stance.For);
        if (assembly_.decision(id).state == Assembly.State.Executed) return id;
        skip(VETO_WINDOW);
        assembly_.execute(id);
    }

    // ── members ──────────────────────────────────────────────────────────────

    function _admit(address who) internal {
        _committeeDecides(
            Assembly.Kind.Admit, abi.encode(who, keccak256(abi.encode("passport", who)), keccak256("proof letter"))
        );
    }

    function _join(address who) internal {
        _admit(who);
        usdt.mint(who, DEPOSIT);
        vm.startPrank(who);
        usdt.approve(address(society), DEPOSIT);
        society.join("");
        vm.stopPrank();
    }

    function _joinAll() internal {
        _join(alice);
        _join(bob);
        _join(carol);
        _join(dave);
        _join(erin);
    }

    function _fund(address who, uint256 amount) internal {
        usdt.mint(who, amount);
        vm.startPrank(who);
        usdt.approve(address(society), 0);
        usdt.approve(address(society), type(uint256).max);
        vm.stopPrank();
    }

    function _none() internal pure returns (address[] memory) {
        return new address[](0);
    }

    function _list(address a) internal pure returns (address[] memory l) {
        l = new address[](1);
        l[0] = a;
    }

    function _list(address a, address b) internal pure returns (address[] memory l) {
        l = new address[](2);
        (l[0], l[1]) = (a, b);
    }

    /// @dev request -> claim -> receipt -> acknowledge
    function _confirmed(address requester, uint128 amount, address[] memory pledgers, address payer)
        internal
        returns (uint256 id)
    {
        vm.prank(requester);
        id = society.request(amount, pledgers, keccak256("request letter"));
        vm.prank(payer);
        society.claim(id);
        vm.prank(payer);
        society.submitReceipt(id, keccak256("receipt letter"));
        vm.prank(requester);
        society.acknowledge(id);
    }

    function _assertSolvent() internal view {
        (uint256 collateral, uint256 credit, uint256 receivable) = society.totals();
        assertGe(society.totalAssets() + receivable, collateral + credit, "insolvent");
    }
}
