// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Base} from "../utils/Base.sol";
import {ISociety} from "../../src/interfaces/ISociety.sol";
import {CommitteeAttestedVerifier} from "../../src/verifiers/CommitteeAttestedVerifier.sol";
import {Assembly} from "../../src/Assembly.sol";

contract SocietyTest is Base {
    /// @dev What `account` could request now: free collateral plus what each pledger still offers.
    function _capacity(address account, address[] memory pledgers) internal view returns (uint256 total) {
        total = society.freeCollateral(account);
        for (uint256 i; i < pledgers.length; ++i) {
            (uint256 cap, uint256 drawn) = society.pledge(pledgers[i], account);
            uint256 free = society.freeCollateral(pledgers[i]);
            uint256 left = cap > drawn ? cap - drawn : 0;
            total += left < free ? left : free;
        }
    }

    function setUp() public override {
        super.setUp();
        _joinAll();
    }

    // ── joining and leaving ──────────────────────────────────────────────────

    function test_join_takesDepositAndCountsMember() public view {
        assertEq(society.activeCount(), 5);
        assertEq(society.member(alice).collateral, DEPOSIT);
        assertEq(usdt.balanceOf(address(society)), 5 * DEPOSIT);
        assertTrue(society.isActive(erin));
    }

    function test_join_needsAdmission() public {
        address frank = _actor("frank");
        _fund(frank, DEPOSIT);
        vm.prank(frank);
        vm.expectRevert(CommitteeAttestedVerifier.NotApproved.selector);
        society.join("");
    }

    function test_join_onePassportOneMember() public {
        // The committee admits a second address under the passport alice joined with.
        address alias_ = _actor("alias");
        _committeeDecides(Assembly.Kind.Admit, abi.encode(alias_, keccak256(abi.encode("passport", alice)), bytes32(0)));
        _fund(alias_, DEPOSIT);
        vm.prank(alias_);
        vm.expectRevert(ISociety.NullifierUsed.selector);
        society.join("");
    }

    function test_exit_afterNoticeReturnsCollateral() public {
        vm.prank(erin);
        society.noticeExit(true);
        vm.prank(erin);
        vm.expectRevert(ISociety.TooEarly.selector);
        society.exit();

        skip(7 days);
        vm.startPrank(erin);
        society.exit();
        society.collect();
        vm.stopPrank();
        assertEq(usdt.balanceOf(erin), DEPOSIT);
        assertEq(society.activeCount(), 4);
        assertEq(society.memberList().length, 4);
        assertEq(uint8(society.member(erin).status), uint8(ISociety.Status.None));
    }

    function test_exit_blockedWhileCollateralIsLocked() public {
        vm.prank(dave);
        society.setPledge(carol, 250e6);
        vm.prank(carol);
        society.request(750e6, _list(dave), bytes32(0));

        vm.prank(dave);
        society.noticeExit(true);
        skip(7 days);
        vm.prank(dave);
        vm.expectRevert(ISociety.Obligations.selector);
        society.exit();
    }

    function test_memberOnNoticeCannotRequestOrBePicked() public {
        vm.prank(erin);
        society.noticeExit(true);
        vm.prank(erin);
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.request(1e6, _none(), bytes32(0));

        vm.prank(alice);
        uint256 id = society.request(100e6, _none(), bytes32(0));
        vm.prank(erin);
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.claim(id);
    }

    // ── pledges: the examples from the brief ─────────────────────────────────

    function test_request_upToOwnCollateral() public {
        vm.prank(alice);
        society.request(DEPOSIT, _none(), bytes32(0));
        assertEq(society.freeCollateral(alice), 0);

        vm.prank(alice);
        vm.expectRevert(ISociety.Insufficient.selector);
        society.request(1, _none(), bytes32(0));
    }

    function test_pledge_charlieCanRequest750WithDavids250() public {
        vm.prank(dave);
        society.setPledge(carol, 250e6);
        assertEq(_capacity(carol, _list(dave)), 750e6);

        vm.prank(carol);
        vm.expectRevert(ISociety.Insufficient.selector);
        society.request(750e6 + 1, _list(dave), bytes32(0));

        vm.prank(carol);
        uint256 id = society.request(750e6, _list(dave), bytes32(0));
        ISociety.Request memory r = society.getRequest(id);
        assertEq(r.ownLocked, DEPOSIT);
        assertEq(r.pledgers[0], dave);
        assertEq(r.drawn[0], 250e6);
        assertEq(society.freeCollateral(dave), 250e6);
    }

    function test_pledge_overlappingPledgesAreFirstComeFirstServed() public {
        // David: 250 to Charlie, all 500 to Erin and to Bob.
        vm.startPrank(dave);
        society.setPledge(carol, 250e6);
        society.setPledge(erin, 500e6);
        society.setPledge(bob, 500e6);
        vm.stopPrank();

        vm.prank(erin);
        society.request(900e6, _list(dave), bytes32(0)); // locks 400 of David's
        assertEq(society.freeCollateral(dave), 100e6);

        // Bob was promised 500 but only 100 is left.
        assertEq(_capacity(bob, _list(dave)), 600e6);
        vm.prank(bob);
        vm.expectRevert(ISociety.Insufficient.selector);
        society.request(601e6, _list(dave), bytes32(0));
        vm.prank(bob);
        society.request(600e6, _list(dave), bytes32(0));

        // Nothing is left for Charlie, and David himself has nothing free either.
        assertEq(_capacity(carol, _list(dave)), 500e6);
        vm.prank(dave);
        vm.expectRevert(ISociety.Insufficient.selector);
        society.request(1, _none(), bytes32(0));
        assertEq(society.member(dave).locked, society.member(dave).collateral);
    }

    function test_pledge_capIsPerBeneficiaryAcrossRequests() public {
        vm.prank(dave);
        society.setPledge(carol, 250e6);
        vm.startPrank(carol);
        society.request(600e6, _list(dave), bytes32(0)); // 100 of the pledge
        society.request(150e6, _list(dave), bytes32(0)); // the other 150
        vm.expectRevert(ISociety.Insufficient.selector);
        society.request(1, _list(dave), bytes32(0));
        vm.stopPrank();
    }

    function test_cancel_unlocksEverything() public {
        vm.prank(dave);
        society.setPledge(carol, 250e6);
        vm.prank(carol);
        uint256 id = society.request(750e6, _list(dave), bytes32(0));
        vm.prank(carol);
        society.cancel(id);
        assertEq(society.member(carol).locked, 0);
        assertEq(society.member(dave).locked, 0);
        (, uint256 drawn) = society.pledge(dave, carol);
        assertEq(drawn, 0);
        assertEq(society.member(carol).duties, 0);
    }

    // ── the happy path ───────────────────────────────────────────────────────

    function test_lifecycle_aliceIsCoveredByBobAndRepays() public {
        uint256 id = _confirmed(alice, 500e6, _none(), bob);

        // Bob is paid the principal at once.
        assertEq(society.creditOf(bob), 500e6);
        vm.prank(bob);
        society.collect();
        assertEq(usdt.balanceOf(bob), 500e6);

        // Alice repays principal + 2%.
        _fund(alice, 510e6);
        vm.prank(alice);
        society.repay(id);
        assertEq(usdt.balanceOf(alice), 0);
        assertEq(society.member(alice).locked, 0);
        assertEq(uint8(society.getRequest(id).state), uint8(ISociety.RequestState.Repaid));

        // Bob's reward arrives with the fee.
        assertEq(society.creditOf(bob), 10e6);
        assertEq(society.reserve(), 0);
        _assertSolvent();
    }

    function test_lifecycle_feeAboveRewardGoesToReserve() public {
        ISociety.Params memory p = defaultParams();
        p.rewardBps = 150;
        vm.prank(address(timelock));
        society.setParams(p);

        uint256 id = _confirmed(alice, 400e6, _none(), bob);
        _fund(alice, 408e6);
        vm.prank(alice);
        society.repay(id);
        assertEq(society.creditOf(bob), 400e6 + 6e6);
        assertEq(society.reserve(), 2e6);
    }

    function test_onlyPayerSubmitsReceipt_onlyRequesterAcknowledges() public {
        vm.prank(alice);
        uint256 id = society.request(100e6, _none(), bytes32(0));
        vm.prank(alice);
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.claim(id); // not your own request
        vm.prank(bob);
        society.claim(id);
        vm.prank(carol);
        vm.expectRevert(ISociety.WrongState.selector);
        society.claim(id); // first come, first served

        vm.prank(carol);
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.submitReceipt(id, bytes32(0));
        vm.prank(bob);
        society.submitReceipt(id, keccak256("r"));
        vm.prank(bob);
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.acknowledge(id);
    }

    // ── assignment and no-shows ──────────────────────────────────────────────

    function test_assign_onlyAfterClaimWindow_picksAnEligibleMember() public {
        vm.prank(alice);
        uint256 id = society.request(100e6, _none(), bytes32(0));
        vm.expectRevert(ISociety.TooEarly.selector);
        society.assign(id);

        vm.prank(bob);
        society.setAway(true);
        skip(10 minutes);
        society.assign(id);
        address payer = society.getRequest(id).payer;
        assertTrue(payer == carol || payer == dave || payer == erin);
    }

    function testFuzz_assign_neverPicksRequesterAwayOrLastPayer(uint256 randao) public {
        vm.prank(alice);
        uint256 id = society.request(100e6, _none(), bytes32(0));
        vm.prank(bob);
        society.setAway(true);
        vm.prank(carol);
        society.claim(id);
        skip(31 minutes);
        society.release(id); // carol let it lapse

        skip(10 minutes);
        vm.prevrandao(bytes32(randao));
        society.assign(id);
        address payer = society.getRequest(id).payer;
        assertTrue(payer == dave || payer == erin);
    }

    function test_release_penalisesNoShowAndReopens() public {
        vm.prank(alice);
        uint256 id = society.request(100e6, _none(), bytes32(0));
        vm.prank(bob);
        society.claim(id);
        vm.expectRevert(ISociety.TooEarly.selector);
        society.release(id);

        skip(30 minutes + 1);
        society.release(id);
        assertEq(society.member(bob).collateral, DEPOSIT - 5e6);
        assertEq(society.reserve(), 5e6);
        assertEq(uint8(society.getRequest(id).state), uint8(ISociety.RequestState.Open));
        assertEq(society.member(bob).duties, 0);

        vm.prank(bob);
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.claim(id); // not twice

        // Bob makes his collateral whole again.
        _fund(bob, 5e6);
        vm.prank(bob);
        society.topUp(5e6);
        assertEq(society.member(bob).collateral, DEPOSIT);
        vm.prank(bob);
        vm.expectRevert(ISociety.BadAmount.selector);
        society.topUp(1);
    }

    function test_assign_revertsWhenNobodyIsEligible() public {
        address[4] memory others = [bob, carol, dave, erin];
        for (uint256 i; i < others.length; ++i) {
            vm.prank(others[i]);
            society.setAway(true);
        }
        vm.prank(alice);
        uint256 id = society.request(100e6, _none(), bytes32(0));
        skip(10 minutes);
        vm.expectRevert(ISociety.NoEligiblePayer.selector);
        society.assign(id);
    }

    // ── default ──────────────────────────────────────────────────────────────

    function test_seize_takesOwnCollateralThenPledgers() public {
        vm.prank(dave);
        society.setPledge(carol, 250e6);
        uint256 id = _confirmed(carol, 750e6, _list(dave), bob);

        vm.expectRevert(ISociety.TooEarly.selector);
        society.seize(id);
        skip(14 days + 1);
        society.seize(id);

        assertEq(society.member(carol).collateral, 0);
        assertEq(society.member(dave).collateral, 250e6);
        assertEq(society.member(dave).locked, 0);
        assertEq(uint8(society.member(carol).status), uint8(ISociety.Status.Suspended));
        assertEq(society.activeCount(), 4);
        assertEq(society.creditOf(bob), 750e6); // principal; no reserve to pay the reward from yet
        _assertSolvent();

        vm.prank(carol);
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.request(1, _none(), bytes32(0));
    }

    function test_settleAfterSeizure_repaysPledgersAndRestoresMember() public {
        vm.prank(dave);
        society.setPledge(carol, 250e6);
        uint256 id = _confirmed(carol, 750e6, _list(dave), bob);
        skip(14 days + 1);
        society.seize(id);

        // Carol owes the fee (15) and what David lost (250).
        _fund(carol, 265e6);
        vm.prank(carol);
        society.repay(id);
        assertEq(usdt.balanceOf(carol), 0);
        assertEq(society.creditOf(dave), 250e6);
        assertEq(society.creditOf(bob), 750e6 + 15e6);
        assertEq(uint8(society.member(carol).status), uint8(ISociety.Status.Active));
        assertEq(society.activeCount(), 5);
        assertEq(uint8(society.getRequest(id).state), uint8(ISociety.RequestState.Settled));
        _assertSolvent();

        // David collects and restores his collateral.
        vm.startPrank(dave);
        society.collect();
        usdt.approve(address(society), 250e6);
        society.topUp(250e6);
        vm.stopPrank();
        assertEq(society.member(dave).collateral, DEPOSIT);
    }

    function test_seize_paysNoRewardUntilTheRequesterSettles() public {
        // A no-show penalty puts 5 in the reserve.
        vm.prank(erin);
        uint256 first = society.request(10e6, _none(), bytes32(0));
        vm.prank(dave);
        society.claim(first);
        skip(31 minutes);
        society.release(first);
        assertEq(society.reserve(), 5e6);

        uint256 id = _confirmed(alice, 500e6, _none(), bob);
        skip(14 days + 1);
        society.seize(id);
        assertEq(society.creditOf(bob), 500e6); // what he paid, and no more
        assertEq(society.getRequest(id).reward, 10e6); // owed when alice settles
        assertEq(society.reserve(), 5e6);

        _fund(alice, 10e6);
        vm.prank(alice);
        society.repay(id); // the fee
        assertEq(society.creditOf(bob), 510e6);
    }

    function test_lateRepaymentBeforeSeizureIsAccepted() public {
        uint256 id = _confirmed(alice, 100e6, _none(), bob);
        skip(30 days);
        _fund(alice, 102e6);
        vm.prank(alice);
        society.repay(id);
        assertEq(uint8(society.getRequest(id).state), uint8(ISociety.RequestState.Repaid));
    }

    // ── treasury ─────────────────────────────────────────────────────────────

    function test_rebalance_putsHalfInAave() public {
        society.rebalance();
        assertEq(usdt.balanceOf(address(society)), 1250e6);
        assertEq(aToken.balanceOf(address(society)), 1250e6);
        assertEq(society.totalAssets(), 2500e6);
    }

    function test_rebalance_withinBandDoesNothing() public {
        society.rebalance();
        usdt.mint(address(society), 100e6); // 1350 idle of 2600: target 1300, band 130
        society.rebalance();
        assertEq(aToken.balanceOf(address(society)), 1250e6);
    }

    function test_rebalance_pullsBackWhenIdleRunsLow() public {
        society.rebalance();
        uint256 id = _confirmed(alice, 500e6, _none(), bob);
        id;
        vm.prank(bob);
        society.collect(); // idle 750, aave 1250
        society.rebalance();
        assertEq(usdt.balanceOf(address(society)), 1000e6);
        assertEq(aToken.balanceOf(address(society)), 1000e6);
    }

    function test_collect_withdrawsFromAaveWhenIdleIsShort() public {
        society.rebalance();
        _confirmed(alice, 500e6, _none(), bob);
        _confirmed(carol, 500e6, _none(), bob);
        _confirmed(dave, 500e6, _none(), bob);
        vm.prank(bob);
        society.collect(); // 1500 owed, 1250 idle
        assertEq(usdt.balanceOf(bob), 1500e6);
        assertEq(aToken.balanceOf(address(society)), 1000e6);
        _assertSolvent();
    }

    function test_rebalance_survivesAaveRefusingSupply() public {
        pool.setRefuseSupply(true);
        society.rebalance();
        assertEq(usdt.balanceOf(address(society)), 2500e6);
        assertEq(usdt.allowance(address(society), address(pool)), 0);
        pool.setRefuseSupply(false);
        society.rebalance();
        assertEq(aToken.balanceOf(address(society)), 1250e6);
    }

    function test_yieldAccruesToReserve_andOnlyReserveCanBeSwept() public {
        society.rebalance();
        pool.accrue(address(society), 40e6);
        assertEq(society.reserve(), 40e6);

        vm.prank(address(timelock));
        vm.expectRevert(ISociety.BadAmount.selector);
        society.sweepReserve(safe, 40e6 + 1);
        vm.prank(address(timelock));
        society.sweepReserve(safe, 40e6);
        assertEq(usdt.balanceOf(safe), 40e6);
        _assertSolvent();
    }

    function test_setAave_withdrawsEverythingFirst() public {
        society.rebalance();
        vm.prank(address(timelock));
        society.setAave(address(0), address(0));
        assertEq(usdt.balanceOf(address(society)), 2500e6);
        society.rebalance(); // no pool: nothing happens
        assertEq(usdt.balanceOf(address(society)), 2500e6);
    }

    // ── access ───────────────────────────────────────────────────────────────

    function test_adminFunctionsAreTimelockOnly() public {
        vm.startPrank(safe);
        vm.expectRevert();
        society.setParams(defaultParams());
        vm.expectRevert();
        society.setVerifier(address(1));
        vm.expectRevert();
        society.setAssembly(address(1));
        vm.expectRevert();
        society.sweepReserve(safe, 0);
        vm.expectRevert();
        society.unpause();
        vm.stopPrank();
    }

    function test_rulingsAreAssemblyOnly() public {
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.ruleOnReceipt(1, bytes32(0), true);
        vm.expectRevert(ISociety.NotAllowed.selector);
        society.expel(alice);
    }

    function test_pause_stopsNewBusinessButNotRepayOrCollect() public {
        uint256 id = _confirmed(alice, 100e6, _none(), bob);
        vm.prank(safe);
        society.pause();

        vm.prank(carol);
        vm.expectRevert();
        society.request(1e6, _none(), bytes32(0));

        _fund(alice, 102e6);
        vm.prank(alice);
        society.repay(id);
        vm.prank(bob);
        society.collect();

        vm.prank(address(timelock));
        society.unpause();
        vm.prank(carol);
        society.request(1e6, _none(), bytes32(0));
    }

    function test_params_rejectRewardAboveFee() public {
        ISociety.Params memory p = defaultParams();
        p.rewardBps = 201;
        vm.prank(address(timelock));
        vm.expectRevert(ISociety.BadParams.selector);
        society.setParams(p);
    }

    function test_initializeCannotBeCalledAgain() public {
        ISociety.Init memory init;
        vm.expectRevert();
        society.initialize(init);
    }
}
