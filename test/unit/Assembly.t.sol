// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Base} from "../utils/Base.sol";
import {Assembly} from "../../src/Assembly.sol";
import {ISociety} from "../../src/interfaces/ISociety.sol";
import {SouspliLetter} from "../../src/lib/SouspliLetter.sol";
import {Mock1271Wallet} from "../mocks/Mock1271Wallet.sol";
import {Letters} from "../utils/Letters.sol";
import {MutualAidSociety} from "../../src/MutualAidSociety.sol";

contract AssemblyTest is Base {
    Assembly.Stance internal constant FOR = Assembly.Stance.For;
    Assembly.Stance internal constant VETO = Assembly.Stance.Veto;

    function setUp() public override {
        super.setUp();
        _joinAll();
    }

    /// @dev alice asks, bob takes it and submits a receipt; alice does not acknowledge.
    function _disputed() internal returns (uint256 id) {
        vm.prank(alice);
        id = society.request(200e6, _none(), keccak256("request"));
        vm.prank(bob);
        society.claim(id);
        vm.prank(bob);
        society.submitReceipt(id, keccak256("receipt"));
    }

    /// @dev A ruling names the request and the receipt it is about.
    function _ruling(uint256 req) internal view returns (bytes memory) {
        return abi.encode(req, society.getRequest(req).receipt);
    }

    function _state(bytes32 id) internal view returns (Assembly.State) {
        return assembly_.decision(id).state;
    }

    // ── committee rules, members may veto ────────────────────────────────────

    function test_committeeConfirmsDisputedPayment() public {
        uint256 req = _disputed();
        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(req));

        _voice(id, bob, FOR);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Open)); // one of two
        _voice(id, carol, FOR);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Passed));

        vm.expectRevert(Assembly.TooEarly.selector);
        assembly_.execute(id);
        skip(VETO_WINDOW);
        assembly_.execute(id);

        assertEq(uint8(society.getRequest(req).state), uint8(ISociety.RequestState.Confirmed));
        assertEq(society.creditOf(bob), 200e6);
    }

    function test_committeeRejectsFalseReceipt_payerPenalised() public {
        uint256 req = _disputed();
        _committeeDecides(Assembly.Kind.RejectPayment, _ruling(req));
        assertEq(uint8(society.getRequest(req).state), uint8(ISociety.RequestState.Open));
        assertEq(society.member(bob).collateral, DEPOSIT - 25e6);
        assertEq(society.creditOf(bob), 0);
        assertEq(society.reserve(), 25e6);
    }

    function test_membersVetoBlocksCommittee() public {
        uint256 req = _disputed();
        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(req));
        _voice(id, bob, FOR);
        _voice(id, carol, FOR);
        assertEq(assembly_.vetoThreshold(), 2);

        _voice(id, dave, VETO);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Passed));
        _voice(id, erin, VETO);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Vetoed));

        skip(VETO_WINDOW);
        vm.expectRevert(Assembly.WrongState.selector);
        assembly_.execute(id);
        assertEq(uint8(society.getRequest(req).state), uint8(ISociety.RequestState.Receipted));
    }

    function test_vetoBeforeCommitteePassesAlsoBlocks() public {
        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(_disputed()));
        _voice(id, dave, VETO);
        _voice(id, erin, VETO);
        _voice(id, bob, FOR);
        _voice(id, carol, FOR);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Vetoed));
    }

    function test_majorityOfMembersOverridesVeto() public {
        uint256 req = _disputed();
        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(req));
        _voice(id, bob, FOR);
        _voice(id, carol, FOR);
        _voice(id, dave, VETO);
        _voice(id, erin, VETO);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Vetoed));

        // A third member in favour makes 3 of 5: the assembly has spoken, no waiting.
        _voice(id, alice, FOR);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Executed));
        assertEq(uint8(society.getRequest(req).state), uint8(ISociety.RequestState.Confirmed));
    }

    function test_membersDecideWithoutTheCommittee() public {
        // dave and erin are not on the committee; with alice they are a majority.
        uint256 req = _disputed();
        bytes32 id = _propose(Assembly.Kind.RejectPayment, _ruling(req));
        _voice(id, dave, FOR);
        _voice(id, erin, FOR);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Open));
        _voice(id, alice, FOR);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Executed));
    }

    function test_vetoedQuestionCanBePutAgain() public {
        uint256 req = _disputed();
        bytes32 first = _propose(Assembly.Kind.ConfirmPayment, _ruling(req));
        _voice(first, dave, VETO);
        _voice(first, erin, VETO);
        bytes32 second = _committeeDecides(Assembly.Kind.ConfirmPayment, _ruling(req));
        assertTrue(first != second);
        assertEq(uint8(society.getRequest(req).state), uint8(ISociety.RequestState.Confirmed));
    }

    // ── letters ──────────────────────────────────────────────────────────────

    function test_letter_oneVoicePerDecision() public {
        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(_disputed()));
        _voice(id, bob, FOR);
        _voiceReverts(abi.encodeWithSelector(Assembly.AlreadyVoiced.selector, bob), id, bob, FOR);
        _voiceReverts(abi.encodeWithSelector(Assembly.AlreadyVoiced.selector, bob), id, bob, VETO);
    }

    function test_letter_forAnotherDecisionIsRefused() public {
        bytes32 a = _propose(Assembly.Kind.ConfirmPayment, _ruling(_disputed()));
        bytes32 b = _propose(Assembly.Kind.RejectPayment, _ruling(1));
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(bob, a, FOR);
        vm.expectRevert(Assembly.WrongLetter.selector);
        assembly_.submitLetters(b, letters);
    }

    function test_letter_stanceCannotBeRelabelled() public {
        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(_disputed()));
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(dave, id, VETO);
        letters[0].stance = FOR; // the relayer lies about what the letter says
        vm.expectRevert(Assembly.WrongLetter.selector);
        assembly_.submitLetters(id, letters);
    }

    function test_letter_fromOutsiderIsRefused() public {
        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(_disputed()));
        address mallory = _actor("mallory");
        _voiceReverts(abi.encodeWithSelector(Assembly.NotEntitled.selector, mallory), id, mallory, FOR);
        _voiceReverts(abi.encodeWithSelector(Assembly.NotEntitled.selector, mallory), id, mallory, VETO);
    }

    function test_letter_signedBySomeoneElseIsRefused() public {
        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(_disputed()));
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letterSignedBy(keyOf[dave], bob, id, FOR);
        vm.expectRevert(SouspliLetter.BadSignature.selector);
        assembly_.submitLetters(id, letters);
    }

    function test_letter_unknownProgramIsRefused() public {
        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(_disputed()));
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letter(bob, id, FOR);
        letters[0].prog = keccak256("some other program");
        vm.expectRevert(Assembly.UnknownProgram.selector);
        assembly_.submitLetters(id, letters);
    }

    function test_letter_manyInOneRelay() public {
        uint256 req = _disputed();
        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(req));
        Assembly.Letter[] memory letters = new Assembly.Letter[](3);
        letters[0] = _letter(carol, id, FOR);
        letters[1] = _letter(dave, id, FOR);
        letters[2] = _letter(erin, id, FOR);
        vm.prank(makeAddr("any relayer"));
        assembly_.submitLetters(id, letters);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Executed));
    }

    function test_letter_contractWalletMemberCanVote() public {
        // A member that is a contract wallet joins, then vetoes with an ERC-1271 letter.
        (address owner, uint256 key) = makeAddrAndKey("wallet owner");
        Mock1271Wallet wallet = new Mock1271Wallet(owner);
        _admit(address(wallet));
        usdt.mint(address(wallet), DEPOSIT);
        vm.startPrank(owner);
        wallet.exec(address(usdt), abi.encodeWithSignature("approve(address,uint256)", address(society), DEPOSIT));
        wallet.exec(address(society), abi.encodeCall(MutualAidSociety.join, ("")));
        vm.stopPrank();
        assertTrue(society.isActive(address(wallet)));

        bytes32 id = _propose(Assembly.Kind.ConfirmPayment, _ruling(_disputed()));
        Assembly.Letter[] memory letters = new Assembly.Letter[](1);
        letters[0] = _letterSignedBy(key, address(wallet), id, VETO);
        assembly_.submitLetters(id, letters);
        assertEq(assembly_.decision(id).vetoes, 1);
    }

    // ── other decisions ──────────────────────────────────────────────────────

    function test_admit_canBeVetoed() public {
        address frank = _actor("frank");
        bytes32 id = _propose(Assembly.Kind.Admit, abi.encode(frank, keccak256("n"), bytes32(0)));
        _voice(id, alice, FOR);
        _voice(id, bob, FOR);
        _voice(id, dave, VETO);
        _voice(id, erin, VETO);
        _fund(frank, DEPOSIT);
        vm.prank(frank);
        vm.expectRevert();
        society.join("");
    }

    function test_expel_memberLeavesWithCollateralButCannotAct() public {
        _committeeDecides(Assembly.Kind.Expel, abi.encode(erin));
        assertEq(uint8(society.member(erin).status), uint8(ISociety.Status.Expelled));
        assertEq(society.activeCount(), 4);

        vm.prank(erin);
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.request(1e6, _none(), bytes32(0));

        // No longer a voter.
        bytes32 id = _propose(Assembly.Kind.Expel, abi.encode(dave));
        _voiceReverts(abi.encodeWithSelector(Assembly.NotEntitled.selector, erin), id, erin, VETO);

        vm.startPrank(erin);
        society.exit(); // no notice period for the expelled
        society.collect();
        vm.stopPrank();
        assertEq(usdt.balanceOf(erin), DEPOSIT);
    }

    function test_setCommittee_onlyByMajorityOfMembers() public {
        address[] memory next = new address[](2);
        (next[0], next[1]) = (dave, erin);
        bytes32 id = _propose(Assembly.Kind.SetCommittee, abi.encode(next, uint32(1)));

        // The sitting committee cannot re-seat itself by its own threshold.
        _voice(id, alice, FOR);
        _voice(id, bob, FOR);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Open));

        _voice(id, dave, FOR);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Executed));
        (address[] memory members, uint32 threshold) = assembly_.committee();
        assertEq(members.length, 2);
        assertEq(threshold, 1);

        // The old committee no longer passes decisions; the new one does, alone.
        bytes32 d = _propose(Assembly.Kind.Expel, abi.encode(carol));
        _voice(d, alice, FOR);
        _voice(d, bob, FOR);
        assertEq(uint8(_state(d)), uint8(Assembly.State.Open));
        bytes32 e = _propose(Assembly.Kind.Expel, abi.encode(carol));
        _voice(e, erin, FOR);
        assertEq(uint8(_state(e)), uint8(Assembly.State.Passed));
    }

    function test_membersVetoCancelsTimelockOperation() public {
        // The admin Safe schedules a parameter change.
        ISociety.Params memory p = defaultParams();
        p.feeBps = 1500;
        p.rewardBps = 0;
        bytes memory call = abi.encodeCall(MutualAidSociety.setParams, (p));
        vm.prank(safe);
        timelock.schedule(address(society), 0, call, bytes32(0), bytes32(0), TIMELOCK_DELAY);
        bytes32 op = timelock.hashOperation(address(society), 0, call, bytes32(0), bytes32(0));
        assertTrue(timelock.isOperationPending(op));

        bytes32 id = _propose(Assembly.Kind.CancelTimelockOp, abi.encode(op));
        _voice(id, dave, VETO);
        assertTrue(timelock.isOperationPending(op));
        _voice(id, erin, VETO);
        assertFalse(timelock.isOperationPending(op));

        skip(TIMELOCK_DELAY);
        vm.prank(safe);
        vm.expectRevert();
        timelock.execute(address(society), 0, call, bytes32(0), bytes32(0));
        assertEq(society.params().feeBps, 200);
    }

    function test_cancelTimelockOp_forLettersDoNothing() public {
        bytes32 id = _propose(Assembly.Kind.CancelTimelockOp, abi.encode(bytes32(uint256(1))));
        _voice(id, alice, FOR);
        _voice(id, bob, FOR);
        _voice(id, carol, FOR);
        assertEq(uint8(_state(id)), uint8(Assembly.State.Open));
    }

    function test_vetoThresholdScalesWithMembership() public {
        assertEq(assembly_.vetoThreshold(), 2); // 20% of 5 is 1, floor of 2
        for (uint256 i; i < 10; ++i) {
            _join(_actor(string.concat("member", vm.toString(i))));
        }
        assertEq(assembly_.vetoThreshold(), 3); // 20% of 15
        _join(_actor("sixteenth"));
        assertEq(assembly_.vetoThreshold(), 4); // 20% of 16, rounded up
    }

    function test_adminIsTimelockOnly() public {
        vm.startPrank(safe);
        vm.expectRevert();
        assembly_.setProgram(bytes32(uint256(1)), true);
        vm.expectRevert();
        assembly_.setVetoRules(0, 0, 1);
        vm.expectRevert();
        assembly_.setAdmissions(address(1));
        vm.stopPrank();

        vm.prank(address(timelock));
        assembly_.setProgram(bytes32(uint256(1)), true);
        assertTrue(assembly_.isProgram(bytes32(uint256(1))));
    }

    function test_proposeTwiceWithSameSaltReverts() public {
        assembly_.propose(Assembly.Kind.Expel, abi.encode(dave), bytes32("s"));
        vm.expectRevert(Assembly.WrongState.selector);
        assembly_.propose(Assembly.Kind.Expel, abi.encode(dave), bytes32("s"));
    }
}
