// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {ISociety} from "./interfaces/ISociety.sol";
import {IEligibilityVerifier, IAaveV3Pool} from "./interfaces/IExternal.sol";

/// @title MutualAidSociety
/// @notice A local mutual aid society. Members deposit a fixed amount of USDT as collateral.
///         A member in need asks for an off-chain payment; another member makes it and is paid
///         from the pool; the requester repays with a fee or loses the collateral that was locked.
///         Members may pledge their collateral to chosen members. Part of the pool earns on Aave.
/// @dev    Whether a payment happened is decided by the requester's acknowledgement or, in a
///         dispute, by the Assembly contract (committee letters, member veto).
///
///         Accounting identity, kept by every function:
///           assets + receivable == totalCollateral + totalCredit + reserve
///         where assets is USDT held plus aUSDT, receivable is principal owed by requesters whose
///         payment was confirmed, and reserve (fees, penalties, yield) is the remainder.
contract MutualAidSociety is ISociety, AccessControlUpgradeable, PausableUpgradeable, ReentrancyGuardUpgradeable {
    using SafeERC20 for IERC20;

    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");
    uint256 private constant BPS = 10_000;

    /// @custom:storage-location erc7201:suiiuris.storage.Society
    struct SocietyStorage {
        IERC20 usdt;
        address assemblyAddr;
        IEligibilityVerifier verifier;
        IAaveV3Pool aavePool;
        IERC20 aToken;
        bytes32 groupRoot;
        string locality;
        string requires;
        Params params;
        uint128 totalCollateral;
        uint128 totalCredit;
        uint128 receivable;
        uint32 activeCount;
        uint256 requestCount;
        address[] memberList;
        mapping(address => Member) members;
        mapping(bytes32 => address) nullifierOwner;
        mapping(address => mapping(address => uint128)) pledgeCap; // pledger => beneficiary => cap
        mapping(address => mapping(address => uint128)) pledgeDrawn; // pledger => beneficiary => locked now
        mapping(uint256 => Request) requests;
        mapping(address => uint128) credit; // USDT owed to an account, collected on demand
        uint256 assignCursor; // where the next assignment starts looking
    }

    // keccak256(abi.encode(uint256(keccak256("suiiuris.storage.Society")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_SLOT = 0x1eda0f079ce6663c03f61d586311b317a5715e739ed7a9b7fb676bbd0252da00;

    function _s() private pure returns (SocietyStorage storage $) {
        assembly {
            $.slot := STORAGE_SLOT
        }
    }

    modifier onlyAssembly() {
        if (msg.sender != _s().assemblyAddr) revert NotAllowed();
        _;
    }

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(Init calldata init) external initializer {
        if (init.admin == address(0) || init.usdt == address(0) || init.assemblyAddr == address(0)) revert BadParams();
        if (init.verifier == address(0)) revert BadParams();
        __AccessControl_init();
        __Pausable_init();
        __ReentrancyGuard_init();
        _grantRole(DEFAULT_ADMIN_ROLE, init.admin);
        if (init.guardian != address(0)) _grantRole(PAUSER_ROLE, init.guardian);

        SocietyStorage storage $ = _s();
        $.usdt = IERC20(init.usdt);
        $.assemblyAddr = init.assemblyAddr;
        $.verifier = IEligibilityVerifier(init.verifier);
        $.groupRoot = init.groupRoot;
        $.locality = init.locality;
        $.requires = init.requires;
        _setAave(init.aavePool, init.aToken);
        _setParams(init.params);
    }

    // ── Membership ───────────────────────────────────────────────────────────

    /// @notice Join by proving eligibility and depositing the collateral.
    function join(bytes calldata proof) external nonReentrant whenNotPaused {
        SocietyStorage storage $ = _s();
        Member storage m = $.members[msg.sender];
        if (m.status != Status.None) revert NotAllowed();
        if ($.memberList.length >= $.params.maxMembers) revert Full();

        bytes32 nullifier = $.verifier.check(msg.sender, proof);
        if (nullifier == bytes32(0) || $.nullifierOwner[nullifier] != address(0)) revert NullifierUsed();
        $.nullifierOwner[nullifier] = msg.sender;

        uint128 amount = $.params.depositAmount;
        _pull($, msg.sender, amount);

        m.status = Status.Active;
        m.nullifier = nullifier;
        m.collateral = amount;
        m.index = uint32($.memberList.length);
        $.memberList.push(msg.sender);
        $.totalCollateral += amount;
        $.activeCount += 1;
        emit Joined(msg.sender, nullifier);
    }

    /// @notice Restore collateral after a seizure or penalty, up to the deposit amount.
    function topUp(uint128 amount) external nonReentrant {
        SocietyStorage storage $ = _s();
        Member storage m = $.members[msg.sender];
        if (m.status == Status.None || m.status == Status.Expelled) revert NotMember();
        if (amount == 0 || m.collateral + amount > $.params.depositAmount) revert BadAmount();
        _pull($, msg.sender, amount);
        m.collateral += amount;
        $.totalCollateral += amount;
        emit ToppedUp(msg.sender, amount);
    }

    /// @notice Let `beneficiary` draw up to `cap` of the caller's collateral for their requests.
    ///         Caps to several members may overlap; whoever requests first locks it.
    function setPledge(address beneficiary, uint128 cap) external {
        SocietyStorage storage $ = _s();
        if ($.members[msg.sender].status != Status.Active || beneficiary == msg.sender) revert NotAllowed();
        $.pledgeCap[msg.sender][beneficiary] = cap;
        emit PledgeSet(msg.sender, beneficiary, cap);
    }

    function setAway(bool away) external {
        Member storage m = _s().members[msg.sender];
        if (m.status != Status.Active) revert NotMember();
        m.away = away;
        emit AwaySet(msg.sender, away);
    }

    /// @notice Give notice to leave. Pass false to withdraw the notice.
    function noticeExit(bool leaving) external {
        Member storage m = _s().members[msg.sender];
        if (m.status != Status.Active) revert NotMember();
        m.exitNoticeAt = leaving ? uint48(block.timestamp) : 0;
        emit ExitNoticed(msg.sender, m.exitNoticeAt);
    }

    /// @notice Leave and take the collateral, once notice has run and nothing is outstanding.
    function exit() external nonReentrant {
        SocietyStorage storage $ = _s();
        Member storage m = $.members[msg.sender];
        if (m.status == Status.Active) {
            if (m.exitNoticeAt == 0 || block.timestamp < m.exitNoticeAt + $.params.exitNotice) revert TooEarly();
            $.activeCount -= 1;
            delete $.nullifierOwner[m.nullifier]; // an expelled member's passport stays burned
        } else if (m.status != Status.Expelled) {
            revert NotAllowed();
        }
        if (m.duties != 0 || m.locked != 0 || m.unsettled != 0) revert Obligations();

        uint128 amount = m.collateral;
        address last = $.memberList[$.memberList.length - 1];
        $.memberList[m.index] = last;
        $.members[last].index = m.index;
        $.memberList.pop();
        delete $.members[msg.sender];

        $.totalCollateral -= amount;
        _credit($, msg.sender, amount);
        emit Exited(msg.sender, amount);
    }

    /// @inheritdoc ISociety
    function expel(address who) external onlyAssembly {
        SocietyStorage storage $ = _s();
        Member storage m = $.members[who];
        if (m.status == Status.Active) $.activeCount -= 1;
        else if (m.status != Status.Suspended) revert NotMember();
        m.status = Status.Expelled;
        emit Expelled(who);
    }

    // ── Requests ─────────────────────────────────────────────────────────────

    /// @notice Ask the society to make a payment of `amount` USDT worth on your behalf.
    /// @param pledgers members whose pledges to draw on, in order, once your own free collateral is used
    /// @param letter   envelope hash of the Souspli letter with the payee and payment details
    function request(uint128 amount, address[] calldata pledgers, bytes32 letter)
        external
        whenNotPaused
        returns (uint256 id)
    {
        SocietyStorage storage $ = _s();
        Member storage m = $.members[msg.sender];
        if (m.status != Status.Active || m.exitNoticeAt != 0) revert NotAllowed();
        if (amount == 0) revert BadAmount();

        id = ++$.requestCount;
        Request storage r = $.requests[id];
        r.requester = msg.sender;
        r.state = RequestState.Open;
        r.openedAt = uint48(block.timestamp);
        r.amount = amount;
        r.letter = letter;

        uint128 own = _min(m.collateral - m.locked, amount);
        m.locked += own;
        r.ownLocked = own;
        uint128 remaining = amount - own;

        for (uint256 i; i < pledgers.length && remaining != 0; ++i) {
            address p = pledgers[i];
            Member storage pm = $.members[p];
            if (pm.status != Status.Active || p == msg.sender) continue;
            uint128 cap = $.pledgeCap[p][msg.sender];
            uint128 used = $.pledgeDrawn[p][msg.sender];
            uint128 take = _min(_min(cap > used ? cap - used : 0, pm.collateral - pm.locked), remaining);
            if (take == 0) continue;
            pm.locked += take;
            $.pledgeDrawn[p][msg.sender] = used + take;
            r.pledgers.push(p);
            r.drawn.push(take);
            remaining -= take;
        }
        if (remaining != 0) revert Insufficient();

        m.duties += 1;
        emit Requested(id, msg.sender, amount, letter);
    }

    /// @notice Withdraw a request nobody has taken yet.
    function cancel(uint256 id) external {
        SocietyStorage storage $ = _s();
        Request storage r = $.requests[id];
        if (r.state != RequestState.Open) revert WrongState();
        // Left open for a month, anyone may clear it and free the pledged collateral.
        if (msg.sender != r.requester && block.timestamp <= r.openedAt + 30 days) revert NotAllowed();
        r.state = RequestState.Cancelled;
        _unlock($, r);
        $.members[r.requester].duties -= 1;
        emit Cancelled(id);
    }

    /// @notice Volunteer to make the payment. First come, first served.
    function claim(uint256 id) external whenNotPaused {
        SocietyStorage storage $ = _s();
        Request storage r = $.requests[id];
        if (r.state != RequestState.Open) revert WrongState();
        if (!_eligible($, r, msg.sender, false)) revert NotAllowed();
        _take($, r, id, msg.sender, false);
    }

    /// @notice If nobody volunteered within the claim window, pick a member to pay.
    /// @dev    Members are taken in turn from a cursor, so the caller cannot choose who is picked.
    function assign(uint256 id) external whenNotPaused {
        SocietyStorage storage $ = _s();
        Request storage r = $.requests[id];
        if (r.state != RequestState.Open) revert WrongState();
        if (block.timestamp < r.openedAt + $.params.claimWindow) revert TooEarly();

        uint256 n = $.memberList.length;
        uint256 start = $.assignCursor;
        for (uint256 i; i < n; ++i) {
            uint256 at = (start + i) % n;
            address candidate = $.memberList[at];
            if (_eligible($, r, candidate, true)) {
                $.assignCursor = at + 1;
                _take($, r, id, candidate, true);
                return;
            }
        }
        revert NoEligiblePayer();
    }

    /// @notice A payer let the pay window lapse: penalise them and reopen the request.
    function release(uint256 id) external {
        SocietyStorage storage $ = _s();
        Request storage r = $.requests[id];
        if (r.state != RequestState.Taken) revert WrongState();
        if (block.timestamp <= r.takenAt + $.params.payWindow) revert TooEarly();
        address payer = r.payer;
        _reopen($, r, $.params.noShowPenalty);
        emit Released(id, payer);
    }

    /// @notice The payer states that the payment was made.
    /// @param receipt envelope hash of the Souspli letter carrying the proof of payment
    /// @dev   Open during a pause: the pay window keeps running, and so does `release`.
    function submitReceipt(uint256 id, bytes32 receipt) external {
        Request storage r = _s().requests[id];
        if (r.state != RequestState.Taken) revert WrongState();
        if (msg.sender != r.payer) revert NotAllowed();
        r.state = RequestState.Receipted;
        r.receipt = receipt;
        emit Receipted(id, msg.sender, receipt);
    }

    /// @notice The requester agrees the payment was made. No committee ruling is needed then.
    function acknowledge(uint256 id) external {
        SocietyStorage storage $ = _s();
        Request storage r = $.requests[id];
        if (r.state != RequestState.Receipted) revert WrongState();
        if (msg.sender != r.requester) revert NotAllowed();
        _confirm($, r, id);
    }

    /// @inheritdoc ISociety
    function ruleOnReceipt(uint256 id, bytes32 receipt, bool paid) external onlyAssembly {
        SocietyStorage storage $ = _s();
        Request storage r = $.requests[id];
        // The ruling names the receipt it is about: a later payer's receipt needs its own.
        if (r.state != RequestState.Receipted || r.receipt != receipt) revert WrongState();
        if (paid) {
            _confirm($, r, id);
        } else {
            address payer = r.payer;
            _reopen($, r, $.params.falseClaimPenalty);
            emit Rejected(id, payer);
        }
    }

    /// @notice Pay what a request owes. Before default: amount + fee. After a seizure: the fee
    ///         and what was taken from pledgers. Anyone may pay on the requester's behalf.
    function repay(uint256 id) external nonReentrant {
        SocietyStorage storage $ = _s();
        Request storage r = $.requests[id];
        Member storage m = $.members[r.requester];

        if (r.state == RequestState.Confirmed) {
            uint128 due = r.amount + r.fee;
            _pull($, msg.sender, due);
            $.receivable -= r.amount;
            _unlock($, r);
            m.duties -= 1;
            r.state = RequestState.Repaid;
            _payReward($, r, r.reward);
            emit Repaid(id, msg.sender, due);
        } else if (r.state == RequestState.Seized) {
            uint128 fromPledgers = r.amount - r.ownLocked;
            uint128 due = r.fee + fromPledgers;
            _pull($, msg.sender, due);
            for (uint256 i; i < r.pledgers.length; ++i) {
                _credit($, r.pledgers[i], r.drawn[i]);
            }
            m.unsettled -= 1;
            if (m.unsettled == 0 && m.status == Status.Suspended) {
                m.status = Status.Active;
                $.activeCount += 1;
            }
            r.state = RequestState.Settled;
            _payReward($, r, r.reward);
            emit Settled(id, msg.sender, due);
        } else {
            revert WrongState();
        }
    }

    /// @notice A confirmed request is past due: take the collateral that was locked for it.
    function seize(uint256 id) external {
        SocietyStorage storage $ = _s();
        Request storage r = $.requests[id];
        if (r.state != RequestState.Confirmed) revert WrongState();
        if (block.timestamp <= r.dueAt) revert TooEarly();

        Member storage m = $.members[r.requester];
        m.collateral -= r.ownLocked;
        m.locked -= r.ownLocked;
        for (uint256 i; i < r.pledgers.length; ++i) {
            Member storage pm = $.members[r.pledgers[i]];
            pm.collateral -= r.drawn[i];
            pm.locked -= r.drawn[i];
            $.pledgeDrawn[r.pledgers[i]][r.requester] -= r.drawn[i];
        }
        $.totalCollateral -= r.amount;
        $.receivable -= r.amount;

        m.duties -= 1;
        m.unsettled += 1;
        if (m.status == Status.Active) {
            m.status = Status.Suspended;
            $.activeCount -= 1;
        }
        r.state = RequestState.Seized; // the payer's reward comes out of the fee, when the requester settles
        emit Seized(id, r.ownLocked, r.amount - r.ownLocked);
    }

    // ── Treasury ─────────────────────────────────────────────────────────────

    /// @notice Withdraw USDT the society owes you: payments made, rewards, returned collateral.
    function collect() external nonReentrant {
        SocietyStorage storage $ = _s();
        // If Aave will not pay out, what is idle is paid and the rest stays owed.
        uint128 amount = uint128(_ensureIdle($, $.credit[msg.sender]));
        if (amount == 0) revert BadAmount();
        $.credit[msg.sender] -= amount;
        $.totalCredit -= amount;
        $.usdt.safeTransfer(msg.sender, amount);
        emit Collected(msg.sender, amount);
    }

    /// @notice Move funds between the contract and Aave towards the idle target. Anyone may call.
    function rebalance() external nonReentrant {
        SocietyStorage storage $ = _s();
        if (address($.aavePool) == address(0)) return;
        uint256 idle = $.usdt.balanceOf(address(this));
        uint256 inAave = $.aToken.balanceOf(address(this));
        uint256 total = idle + inAave;
        uint256 target = total * $.params.idleTargetBps / BPS;
        uint256 band = total * $.params.idleBandBps / BPS;

        if (idle > target + band) {
            uint256 amount = idle - target;
            $.usdt.forceApprove(address($.aavePool), amount);
            // Aave may refuse (supply cap, frozen reserve). Funds then simply stay idle.
            try $.aavePool.supply(address($.usdt), amount, address(this), 0) {}
            catch {
                $.usdt.forceApprove(address($.aavePool), 0);
                emit AaveSupplyFailed(amount);
            }
        } else if (idle + band < target) {
            $.aavePool.withdraw(address($.usdt), _min256(target - idle, inAave), address(this));
        }
        emit Rebalanced($.usdt.balanceOf(address(this)), $.aToken.balanceOf(address(this)));
    }

    // ── Admin (timelock) and guardian ────────────────────────────────────────

    function setParams(Params calldata p) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setParams(p);
    }

    function setVerifier(address verifier) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (verifier == address(0)) revert BadParams();
        _s().verifier = IEligibilityVerifier(verifier);
        emit VerifierSet(verifier);
    }

    function setAssembly(address assembly_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (assembly_ == address(0)) revert BadParams();
        _s().assemblyAddr = assembly_;
        emit AssemblySet(assembly_);
    }

    /// @notice Point at another Aave pool, or at none. Everything is withdrawn from the old one first.
    function setAave(address pool, address aToken) external onlyRole(DEFAULT_ADMIN_ROLE) nonReentrant {
        SocietyStorage storage $ = _s();
        if (address($.aavePool) != address(0) && $.aToken.balanceOf(address(this)) != 0) {
            $.aavePool.withdraw(address($.usdt), type(uint256).max, address(this));
        }
        _setAave(pool, aToken);
    }

    /// @notice Spend from the reserve (fees, penalties, yield). Never touches collateral or credit.
    function sweepReserve(address to, uint256 amount) external onlyRole(DEFAULT_ADMIN_ROLE) nonReentrant {
        SocietyStorage storage $ = _s();
        if (amount > reserve() || to == address(0) || _ensureIdle($, amount) != amount) revert BadAmount();
        $.usdt.safeTransfer(to, amount);
        emit ReserveSwept(to, amount);
    }

    /// @notice Stops new joins, requests and payer actions. Repaying, collecting and leaving stay open.
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }

    // ── Views ────────────────────────────────────────────────────────────────

    /// @inheritdoc ISociety
    function isActive(address account) external view returns (bool) {
        return _s().members[account].status == Status.Active;
    }

    /// @inheritdoc ISociety
    function activeCount() external view returns (uint256) {
        return _s().activeCount;
    }

    function member(address account) external view returns (Member memory) {
        return _s().members[account];
    }

    function memberList() external view returns (address[] memory) {
        return _s().memberList;
    }

    function getRequest(uint256 id) external view returns (Request memory) {
        return _s().requests[id];
    }

    function requestCount() external view returns (uint256) {
        return _s().requestCount;
    }

    function freeCollateral(address account) external view returns (uint256) {
        Member storage m = _s().members[account];
        return m.collateral - m.locked;
    }

    function pledge(address pledger, address beneficiary) external view returns (uint256 cap, uint256 drawn) {
        SocietyStorage storage $ = _s();
        return ($.pledgeCap[pledger][beneficiary], $.pledgeDrawn[pledger][beneficiary]);
    }

    function creditOf(address account) external view returns (uint256) {
        return _s().credit[account];
    }

    function params() external view returns (Params memory) {
        return _s().params;
    }

    function totals() external view returns (uint256 collateral, uint256 credit, uint256 receivable_) {
        SocietyStorage storage $ = _s();
        return ($.totalCollateral, $.totalCredit, $.receivable);
    }

    function totalAssets() public view returns (uint256) {
        SocietyStorage storage $ = _s();
        uint256 inAave = address($.aToken) == address(0) ? 0 : $.aToken.balanceOf(address(this));
        return $.usdt.balanceOf(address(this)) + inAave;
    }

    /// @notice Fees, penalties and yield: what the society holds beyond what it owes.
    function reserve() public view returns (uint256) {
        SocietyStorage storage $ = _s();
        uint256 have = totalAssets() + $.receivable;
        uint256 owe = uint256($.totalCollateral) + $.totalCredit;
        return have > owe ? have - owe : 0;
    }

    function config()
        external
        view
        returns (
            address usdt,
            address assembly_,
            address verifier,
            address aavePool,
            address aToken,
            bytes32 groupRoot,
            string memory locality,
            string memory requires
        )
    {
        SocietyStorage storage $ = _s();
        return (
            address($.usdt),
            $.assemblyAddr,
            address($.verifier),
            address($.aavePool),
            address($.aToken),
            $.groupRoot,
            $.locality,
            $.requires
        );
    }

    // ── Internals ────────────────────────────────────────────────────────────

    function _eligible(SocietyStorage storage $, Request storage r, address who, bool assigning)
        private
        view
        returns (bool)
    {
        Member storage m = $.members[who];
        if (m.status != Status.Active || m.exitNoticeAt != 0) return false;
        if (who == r.requester || who == r.lastPayer) return false;
        if (assigning && m.away) return false;
        // A payer must have something to lose, and it is locked while the request is theirs.
        return m.collateral - m.locked >= _stake($);
    }

    function _take(SocietyStorage storage $, Request storage r, uint256 id, address payer, bool assigned) private {
        r.state = RequestState.Taken;
        r.payer = payer;
        r.takenAt = uint48(block.timestamp);
        r.stake = _stake($);
        $.members[payer].locked += r.stake;
        $.members[payer].duties += 1;
        emit Taken(id, payer, assigned);
    }

    function _stake(SocietyStorage storage $) private view returns (uint128) {
        return $.params.noShowPenalty > $.params.falseClaimPenalty ? $.params.noShowPenalty : $.params.falseClaimPenalty;
    }

    function _freeStake(SocietyStorage storage $, Request storage r) private {
        $.members[r.payer].locked -= r.stake;
        r.stake = 0;
        $.members[r.payer].duties -= 1;
    }

    function _reopen(SocietyStorage storage $, Request storage r, uint128 penalty) private {
        _freeStake($, r);
        _penalise($, r.payer, penalty);
        r.lastPayer = r.payer;
        r.payer = address(0);
        r.receipt = bytes32(0);
        r.state = RequestState.Open;
        r.openedAt = uint48(block.timestamp);
    }

    function _confirm(SocietyStorage storage $, Request storage r, uint256 id) private {
        r.state = RequestState.Confirmed;
        r.dueAt = uint48(block.timestamp + $.params.repayPeriod);
        r.fee = uint128((uint256(r.amount) * $.params.feeBps + BPS - 1) / BPS); // rounded up
        r.reward = uint128(uint256(r.amount) * $.params.rewardBps / BPS);
        $.receivable += r.amount;
        _freeStake($, r);
        _credit($, r.payer, r.amount);
        emit Confirmed(id, r.payer, r.dueAt);
    }

    function _payReward(SocietyStorage storage $, Request storage r, uint128 amount) private {
        if (amount == 0) return;
        r.reward -= amount;
        _credit($, r.payer, amount);
    }

    function _unlock(SocietyStorage storage $, Request storage r) private {
        $.members[r.requester].locked -= r.ownLocked;
        for (uint256 i; i < r.pledgers.length; ++i) {
            $.members[r.pledgers[i]].locked -= r.drawn[i];
            $.pledgeDrawn[r.pledgers[i]][r.requester] -= r.drawn[i];
        }
    }

    function _penalise(SocietyStorage storage $, address who, uint128 amount) private {
        Member storage m = $.members[who];
        amount = _min(amount, m.collateral - m.locked);
        if (amount == 0) return;
        m.collateral -= amount;
        $.totalCollateral -= amount; // and so into the reserve
        emit Penalised(who, amount);
    }

    function _credit(SocietyStorage storage $, address to, uint128 amount) private {
        $.credit[to] += amount;
        $.totalCredit += amount;
    }

    /// @dev Pull exactly `amount`; a token that keeps a transfer fee would break the accounting.
    function _pull(SocietyStorage storage $, address from, uint128 amount) private {
        uint256 before = $.usdt.balanceOf(address(this));
        $.usdt.safeTransferFrom(from, address(this), amount);
        if ($.usdt.balanceOf(address(this)) - before != amount) revert BadAmount();
    }

    /// @dev Bring `amount` out of Aave if it is not idle. Returns what can be paid now.
    function _ensureIdle(SocietyStorage storage $, uint256 amount) private returns (uint256) {
        uint256 idle = $.usdt.balanceOf(address(this));
        if (idle >= amount) return amount;
        if (address($.aavePool) != address(0)) {
            try $.aavePool.withdraw(address($.usdt), amount - idle, address(this)) {} catch {}
            idle = $.usdt.balanceOf(address(this));
        }
        return idle < amount ? idle : amount;
    }

    function _setParams(Params calldata p) private {
        if (p.depositAmount == 0 || p.maxMembers == 0) revert BadParams();
        if (p.feeBps > 2_000 || p.rewardBps > p.feeBps) revert BadParams();
        if (p.idleTargetBps > BPS || p.idleBandBps > BPS) revert BadParams();
        if (p.noShowPenalty > p.depositAmount || p.falseClaimPenalty > p.depositAmount) revert BadParams();
        // A member must be able to leave, and a window must be long enough to act in.
        if (p.exitNotice > 90 days || p.repayPeriod > 365 days) revert BadParams();
        if (p.claimWindow < 5 minutes || p.claimWindow > 30 days || p.payWindow < 5 minutes || p.payWindow > 30 days) {
            revert BadParams();
        }
        _s().params = p;
        emit ParamsSet(p);
    }

    function _setAave(address pool, address aToken) private {
        if ((pool == address(0)) != (aToken == address(0))) revert BadParams();
        SocietyStorage storage $ = _s();
        $.aavePool = IAaveV3Pool(pool);
        $.aToken = IERC20(aToken);
        emit AaveSet(pool, aToken);
    }

    function _min(uint128 a, uint128 b) private pure returns (uint128) {
        return a < b ? a : b;
    }

    function _min256(uint256 a, uint256 b) private pure returns (uint256) {
        return a < b ? a : b;
    }
}
