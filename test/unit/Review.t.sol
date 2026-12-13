// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Base} from "../utils/Base.sol";
import {Assembly} from "../../src/Assembly.sol";
import {ISociety} from "../../src/interfaces/ISociety.sol";
import {IAaveV3Pool} from "../../src/interfaces/IExternal.sol";

interface IAssign {
    function assign(uint256 id) external;
    function getRequest(uint256 id) external view returns (ISociety.Request memory);
}

/// @dev Calls assign and undoes it unless the pick is the one wanted.
contract Steer {
    function go(address society, uint256 req, address victim) external {
        IAssign(society).assign(req);
        require(IAssign(society).getRequest(req).payer == victim, "not the one");
    }
}

/// @notice One test per finding of the December 2026 review. Each failed before its fix.
contract ReviewTest is Base {
    function setUp() public override {
        super.setUp();
        _joinAll();
    }

    function _later(uint256 secs) internal {
        vm.warp(vm.getBlockTimestamp() + secs);
    }

    function _taken() internal returns (uint256 req) {
        vm.prank(alice);
        req = society.request(200e6, _none(), keccak256("ask"));
        vm.prank(bob);
        society.claim(req);
    }

    // SUI-M-01
    function test_receiptCanBeFiledWhilePaused() public {
        uint256 req = _taken();
        vm.prank(safe);
        society.pause();
        vm.prank(bob);
        society.submitReceipt(req, keccak256("paid"));
        _later(31 minutes);
        vm.expectRevert(ISociety.WrongState.selector);
        society.release(req);
        assertEq(society.member(bob).collateral, DEPOSIT);
    }

    // SUI-M-02
    function test_penaltyCannotBeDodgedByLockingCollateral() public {
        uint256 req = _taken();
        assertEq(society.member(bob).locked, 25e6);
        vm.prank(bob);
        society.submitReceipt(req, keccak256("false"));
        vm.prank(bob);
        vm.expectRevert(ISociety.Insufficient.selector);
        society.request(DEPOSIT, _none(), keccak256("lock")); // only what is free can be locked
        vm.prank(bob);
        society.request(DEPOSIT - 25e6, _none(), keccak256("lock"));
        vm.prank(address(assembly_));
        society.ruleOnReceipt(req, keccak256("false"), false);
        assertEq(society.member(bob).collateral, DEPOSIT - 25e6);
        assertEq(society.reserve(), 25e6);
        _assertSolvent();
    }

    function test_stakeIsFreedOnConfirmation() public {
        uint256 id = _confirmed(alice, 100e6, _none(), bob);
        id;
        assertEq(society.member(bob).locked, 0);
    }

    // SUI-M-03
    function test_assignmentGoesInTurn_andCannotBeSteered() public {
        vm.prank(alice);
        uint256 req = society.request(200e6, _none(), keccak256("ask"));
        _later(11 minutes);
        Steer s = new Steer();
        for (uint256 i; i < 50; ++i) {
            vm.prevrandao(bytes32(i));
            vm.roll(vm.getBlockNumber() + 1);
            vm.expectRevert(bytes("not the one"));
            s.go(address(society), req, dave);
        }
        society.assign(req);
        assertEq(society.getRequest(req).payer, bob); // the first member after the cursor who may pay

        vm.prank(alice);
        uint256 next = society.request(100e6, _none(), keccak256("ask"));
        _later(11 minutes);
        society.assign(next);
        assertEq(society.getRequest(next).payer, carol);
    }

    // SUI-M-04
    function test_collectPaysWhatIsIdleWhenAaveWillNot() public {
        _confirmed(alice, 400e6, _none(), bob);
        _confirmed(carol, 450e6, _none(), dave);
        _confirmed(erin, 450e6, _none(), alice);
        society.rebalance(); // half of 2,500 goes to Aave; 1,300 is owed

        vm.mockCallRevert(address(pool), abi.encodeWithSelector(IAaveV3Pool.withdraw.selector), "frozen");
        vm.prank(bob);
        society.collect();
        vm.prank(dave);
        society.collect();
        assertEq(usdt.balanceOf(bob), 400e6);
        assertEq(usdt.balanceOf(dave), 450e6);
        vm.prank(alice);
        society.collect(); // 450 owed, 400 idle
        assertEq(usdt.balanceOf(alice), 400e6);
        assertEq(society.creditOf(alice), 50e6);
        vm.prank(alice);
        vm.expectRevert(ISociety.BadAmount.selector);
        society.collect(); // nothing idle

        vm.clearMockedCalls();
        vm.prank(alice);
        society.collect();
        assertEq(usdt.balanceOf(alice), 450e6);
        _assertSolvent();
    }

    // SUI-M-05
    function testFuzz_paramsStayWithinBounds(uint32 notice, uint32 claim, uint32 pay, uint32 repay) public {
        ISociety.Params memory p = defaultParams();
        (p.exitNotice, p.claimWindow, p.payWindow, p.repayPeriod) = (notice, claim, pay, repay);
        bool ok = notice <= 90 days && repay <= 365 days && claim >= 5 minutes && claim <= 30 days && pay >= 5 minutes
            && pay <= 30 days;
        vm.prank(address(timelock));
        if (!ok) vm.expectRevert(ISociety.BadParams.selector);
        society.setParams(p);
    }

    function testFuzz_vetoRulesStayWithinBounds(uint32 window, uint16 bps, uint16 min) public {
        bool ok = window >= 5 minutes && window <= 30 days && bps != 0 && bps <= 5000 && min != 0 && min <= 10;
        vm.prank(address(timelock));
        if (!ok) vm.expectRevert(Assembly.BadParams.selector);
        assembly_.setVetoRules(window, bps, min);
    }

    // SUI-L-01
    function test_rulingOnAnEarlierReceiptDoesNotReachALaterOne() public {
        uint256 req = _taken();
        vm.prank(bob);
        society.submitReceipt(req, keccak256("first"));
        bytes memory onFirst = abi.encode(req, keccak256("first"));
        bytes32 again = _propose(Assembly.Kind.RejectPayment, onFirst);
        _voice(again, alice, Assembly.Stance.For);
        _voice(again, carol, Assembly.Stance.For); // passed, waiting out the veto window
        _committeeDecides(Assembly.Kind.RejectPayment, onFirst); // bob's receipt is rejected

        vm.prank(dave);
        society.claim(req);
        vm.prank(dave);
        society.submitReceipt(req, keccak256("second"));
        _later(VETO_WINDOW);
        vm.expectRevert(ISociety.WrongState.selector);
        assembly_.execute(again);
        assertEq(society.member(dave).collateral, DEPOSIT);
    }

    // SUI-L-02, COM-L-02
    function test_decisionExpires() public {
        bytes32 id = _propose(Assembly.Kind.Expel, abi.encode(erin));
        _voice(id, alice, Assembly.Stance.For);
        _later(assembly_.DECISION_LIFE() + 1);
        _voiceReverts(abi.encodeWithSelector(Assembly.Expired.selector), id, bob, Assembly.Stance.For);
    }

    // SUI-L-04
    function test_anyoneMayClearARequestLeftOpenForAMonth() public {
        vm.prank(dave);
        society.setPledge(carol, 250e6);
        vm.prank(carol);
        uint256 req = society.request(600e6, _list(dave), keccak256("ask"));
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.cancel(req);
        _later(30 days + 1);
        society.cancel(req);
        assertEq(society.member(dave).locked, 0);
    }

    // SUI-I-01
    function test_feeRoundsUp() public {
        uint256 id = _confirmed(alice, 1, _none(), bob);
        assertEq(society.getRequest(id).fee, 1);
    }
}
