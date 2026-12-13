// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Base} from "../utils/Base.sol";
import {ISociety} from "../../src/interfaces/ISociety.sol";
import {MutualAidSociety} from "../../src/MutualAidSociety.sol";
import {MockUSDT} from "../mocks/MockUSDT.sol";
import {MockAavePool} from "../mocks/MockAave.sol";
import {Test, console} from "forge-std/Test.sol";

/// @notice Drives the society with random member actions. Calls that revert are simply ignored.
contract Handler is Test {
    MutualAidSociety internal society;
    MockUSDT internal usdt;
    MockAavePool internal pool;
    address[] public actors;

    constructor(MutualAidSociety society_, MockUSDT usdt_, MockAavePool pool_, address[] memory actors_) {
        society = society_;
        usdt = usdt_;
        pool = pool_;
        actors = actors_;
        for (uint256 i; i < actors.length; ++i) {
            usdt.mint(actors[i], 1_000_000e6);
            vm.prank(actors[i]);
            usdt.approve(address(society), type(uint256).max);
        }
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function _id(uint256 seed) internal view returns (uint256) {
        uint256 n = society.requestCount();
        return n == 0 ? 0 : 1 + seed % n;
    }

    function setPledge(uint256 a, uint256 b, uint128 cap) external {
        cap = uint128(bound(cap, 0, 600e6)); // bound() logs, which would use up the prank
        address to = _actor(b);
        vm.prank(_actor(a));
        try society.setPledge(to, cap) {} catch {}
    }

    function request(uint256 a, uint128 amount, uint256 p1, uint256 p2) external {
        address[] memory pledgers = new address[](2);
        (pledgers[0], pledgers[1]) = (_actor(p1), _actor(p2));
        amount = uint128(bound(amount, 1, 1200e6));
        vm.prank(_actor(a));
        try society.request(amount, pledgers, bytes32(0)) {} catch {}
    }

    function cancel(uint256 id) external {
        id = _id(id);
        address requester = society.getRequest(id).requester;
        vm.prank(requester);
        try society.cancel(id) {} catch {}
    }

    function claim(uint256 a, uint256 id) external {
        id = _id(id);
        vm.prank(_actor(a));
        try society.claim(id) {} catch {}
    }

    function assign(uint256 id, uint256 randao) external {
        skip(10 minutes);
        vm.prevrandao(bytes32(randao));
        try society.assign(_id(id)) {} catch {}
    }

    function release(uint256 id) external {
        skip(31 minutes);
        try society.release(_id(id)) {} catch {}
    }

    function receiptAndAcknowledge(uint256 id, bool acknowledge) external {
        id = _id(id);
        ISociety.Request memory r = society.getRequest(id);
        vm.prank(r.payer);
        try society.submitReceipt(id, bytes32(0)) {} catch {}
        if (acknowledge) {
            vm.prank(r.requester);
            try society.acknowledge(id) {} catch {}
        }
    }

    function rule(uint256 id, bool paid) external {
        (, address assemblyAddr,,,,,,) = society.config();
        id = _id(id);
        vm.prank(assemblyAddr);
        try society.ruleOnReceipt(id, society.getRequest(id).receipt, paid) {} catch {}
    }

    function repay(uint256 a, uint256 id) external {
        id = _id(id);
        vm.prank(_actor(a));
        try society.repay(id) {} catch {}
    }

    function seize(uint256 id) external {
        skip(15 days);
        try society.seize(_id(id)) {} catch {}
    }

    function topUp(uint256 a, uint128 amount) external {
        amount = uint128(bound(amount, 1, 500e6));
        vm.prank(_actor(a));
        try society.topUp(amount) {} catch {}
    }

    function collect(uint256 a) external {
        vm.prank(_actor(a));
        try society.collect() {} catch {}
    }

    function rebalance() external {
        try society.rebalance() {} catch {}
    }

    function yield(uint64 amount) external {
        pool.accrue(address(society), bound(amount, 0, 5e6));
    }

    function expel(uint256 a) external {
        if (a % 16 != 0) return; // rarely
        (, address assemblyAddr,,,,,,) = society.config();
        address who = _actor(a / 16);
        vm.prank(assemblyAddr);
        try society.expel(who) {} catch {}
    }

    function exit(uint256 a, bool notice) external {
        address who = _actor(a);
        vm.startPrank(who);
        if (notice) {
            try society.noticeExit(true) {} catch {}
        } else {
            skip(7 days);
            try society.exit() {} catch {}
        }
        vm.stopPrank();
    }
}

contract SocietyInvariantTest is Base {
    Handler internal handler;
    address[] internal everyone;

    function setUp() public override {
        super.setUp();
        _joinAll();
        everyone = [alice, bob, carol, dave, erin];
        handler = new Handler(society, usdt, pool, everyone);
        targetContract(address(handler));
    }

    /// assets + receivable == collateral + credit + reserve, with reserve never negative.
    function invariant_solvent() public view {
        _assertSolvent();
    }

    function invariant_totalsMatchMembers() public view {
        uint256 collateral;
        uint256 credit;
        uint256 active;
        for (uint256 i; i < everyone.length; ++i) {
            ISociety.Member memory m = society.member(everyone[i]);
            collateral += m.collateral;
            credit += society.creditOf(everyone[i]);
            if (m.status == ISociety.Status.Active) ++active;
            assertLe(m.locked, m.collateral, "locked above collateral");
        }
        (uint256 totalCollateral, uint256 totalCredit,) = society.totals();
        assertEq(collateral, totalCollateral, "collateral total");
        assertEq(credit, totalCredit, "credit total");
        assertEq(active, society.activeCount(), "active count");
    }

    /// Every unit of locked collateral, drawn pledge and receivable belongs to a live request.
    function invariant_locksMatchLiveRequests() public view {
        uint256 n = society.requestCount();
        uint256 receivable;
        uint256[5] memory locked;
        uint256[5][5] memory drawn; // pledger x beneficiary
        for (uint256 id = 1; id <= n; ++id) {
            ISociety.Request memory r = society.getRequest(id);
            uint256 total = r.ownLocked;
            for (uint256 j; j < r.drawn.length; ++j) {
                total += r.drawn[j];
            }
            assertEq(total, r.amount, "request not fully covered");
            if (r.state == ISociety.RequestState.Confirmed) receivable += r.amount;
            bool live = r.state == ISociety.RequestState.Open || r.state == ISociety.RequestState.Taken
                || r.state == ISociety.RequestState.Receipted || r.state == ISociety.RequestState.Confirmed;
            if (!live) continue;
            locked[_ix(r.requester)] += r.ownLocked;
            if (r.stake != 0) locked[_ix(r.payer)] += r.stake; // the payer's stake while the request is theirs
            for (uint256 j; j < r.pledgers.length; ++j) {
                locked[_ix(r.pledgers[j])] += r.drawn[j];
                drawn[_ix(r.pledgers[j])][_ix(r.requester)] += r.drawn[j];
            }
        }
        (,, uint256 totalReceivable) = society.totals();
        assertEq(receivable, totalReceivable, "receivable");
        for (uint256 i; i < 5; ++i) {
            assertEq(society.member(everyone[i]).locked, locked[i], "locked");
            for (uint256 j; j < 5; ++j) {
                (uint256 cap, uint256 d) = society.pledge(everyone[i], everyone[j]);
                cap;
                assertEq(d, drawn[i][j], "pledge drawn");
            }
        }
    }

    /// @dev Printed with -vv: shows the runs reach every stage rather than passing on reverts alone.
    function afterInvariant() public view {
        uint256[9] memory byState;
        uint256 n = society.requestCount();
        for (uint256 id = 1; id <= n; ++id) {
            byState[uint8(society.getRequest(id).state)]++;
        }
        console.log("requests", n);
        console.log(" open/taken/receipted", byState[1], byState[2], byState[3]);
        console.log(" confirmed/repaid/seized", byState[4], byState[5], byState[6]);
        console.log(" settled/cancelled", byState[7], byState[8]);
    }

    function _ix(address who) internal view returns (uint256) {
        for (uint256 i; i < everyone.length; ++i) {
            if (everyone[i] == who) return i;
        }
        revert("unknown actor");
    }
}
