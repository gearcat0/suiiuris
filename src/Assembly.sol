// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";

import {ISociety} from "./interfaces/ISociety.sol";
import {IAdmissions, ITimelock} from "./interfaces/IExternal.sol";
import {SouspliLetter} from "./lib/SouspliLetter.sol";

/// @title Assembly
/// @notice The society's decision-making, where signed Souspli letters are the votes.
///         A leadership committee decides; the general members can veto; a majority of members
///         can decide anything directly, including who sits on the committee.
/// @dev    A vote is an `aid-voice` letter whose args name this chain, the society, the decision
///         (`subject`) and a stance. Anyone may relay letters, so voters need no gas.
///
///         Committee path: `threshold` committee letters "for" pass a decision; it can be executed
///         once the veto window has run. Enough member letters "veto" before execution block it.
///         Members' path: letters "for" from more than half of the active members execute a
///         decision at once, vetoed or not.
contract Assembly is AccessControlUpgradeable {
    enum Kind {
        ConfirmPayment, // payload: abi.encode(uint256 requestId, bytes32 receipt)
        RejectPayment, // payload: abi.encode(uint256 requestId, bytes32 receipt)
        Admit, // payload: abi.encode(address member, bytes32 nullifier, bytes32 passportProofLetter)
        Expel, // payload: abi.encode(address member)
        SetCommittee, // payload: abi.encode(address[] committee, uint32 threshold); members only
        CancelTimelockOp // payload: abi.encode(bytes32 operationId); passes on veto letters alone
    }

    enum State {
        None,
        Open,
        Passed, // by the committee; waiting out the veto window
        Vetoed, // the committee path is closed; only a majority of members can carry it
        Executed
    }

    enum Stance {
        For,
        Veto
    }

    struct Decision {
        Kind kind;
        State state;
        uint48 passedAt;
        uint32 committeeFor;
        uint32 membersFor;
        uint32 vetoes;
        uint48 deadline; // letters and execution stop here
        bytes payload;
    }

    struct Letter {
        bytes envelope; // the letter's envelope.cbor
        bytes32 prog; // sha256 of the aid-voice program the letter was written with
        Stance stance;
    }

    /// @custom:storage-location erc7201:suiiuris.storage.Assembly
    struct AssemblyStorage {
        ISociety society;
        ITimelock timelock;
        IAdmissions admissions;
        uint32 threshold;
        uint32 vetoWindow;
        uint16 vetoBps; // share of active members whose veto blocks
        uint16 vetoMin; // and never fewer than this many
        address[] committee;
        mapping(address => bool) isCommittee;
        mapping(bytes32 => bool) program; // allowed aid-voice program hashes
        mapping(bytes32 => Decision) decisions;
        mapping(bytes32 => mapping(address => bool)) voiced;
    }

    struct Init {
        address admin; // the timelock
        address timelock;
        address society;
        address admissions;
        address[] committee;
        uint32 threshold;
        uint32 vetoWindow;
        uint16 vetoBps;
        uint16 vetoMin;
        bytes32[] programs;
    }

    // keccak256(abi.encode(uint256(keccak256("suiiuris.storage.Assembly")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_SLOT = 0xa62bb15eaaced969ff4694cfca8e9ed8c9b553f203c1160ff3017ec6e2368e00;

    /// @notice How long a decision stays open to letters and to execution.
    uint48 public constant DECISION_LIFE = 30 days;

    event Proposed(bytes32 indexed id, Kind kind, bytes payload, address indexed by);
    event LetterCounted(bytes32 indexed id, address indexed author, Stance stance, bytes32 letter);
    event Passed(bytes32 indexed id, uint256 executableAt);
    event Vetoed(bytes32 indexed id);
    event Executed(bytes32 indexed id);
    event CommitteeSet(address[] committee, uint32 threshold);
    event ProgramSet(bytes32 indexed prog, bool allowed);
    event VetoRulesSet(uint32 vetoWindow, uint16 vetoBps, uint16 vetoMin);
    event AdmissionsSet(address admissions);

    error WrongState();
    error NotEntitled(address author);
    error AlreadyVoiced(address author);
    error WrongLetter();
    error UnknownProgram();
    error TooEarly();
    error BadParams();
    error Expired();

    function _s() private pure returns (AssemblyStorage storage $) {
        assembly {
            $.slot := STORAGE_SLOT
        }
    }

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(Init calldata init) external initializer {
        if (init.admin == address(0) || init.society == address(0) || init.timelock == address(0)) revert BadParams();
        __AccessControl_init();
        _grantRole(DEFAULT_ADMIN_ROLE, init.admin);
        AssemblyStorage storage $ = _s();
        $.society = ISociety(init.society);
        $.timelock = ITimelock(init.timelock);
        $.admissions = IAdmissions(init.admissions);
        _setCommittee(init.committee, init.threshold);
        _setVetoRules(init.vetoWindow, init.vetoBps, init.vetoMin);
        for (uint256 i; i < init.programs.length; ++i) {
            $.program[init.programs[i]] = true;
            emit ProgramSet(init.programs[i], true);
        }
    }

    // ── Deciding ─────────────────────────────────────────────────────────────

    /// @notice Open a decision. Anyone may; it does nothing until letters arrive.
    /// @param salt lets the same question be put again after a veto
    function propose(Kind kind, bytes calldata payload, bytes32 salt) external returns (bytes32 id) {
        id = decisionId(kind, payload, salt);
        Decision storage d = _s().decisions[id];
        if (d.state != State.None) revert WrongState();
        d.kind = kind;
        d.state = State.Open;
        d.deadline = uint48(block.timestamp) + DECISION_LIFE;
        d.payload = payload;
        emit Proposed(id, kind, payload, msg.sender);
    }

    /// @notice Count signed letters towards a decision, and act if they settle it.
    function submitLetters(bytes32 id, Letter[] calldata letters) external {
        AssemblyStorage storage $ = _s();
        Decision storage d = $.decisions[id];
        if (d.state == State.None || d.state == State.Executed) revert WrongState();
        if (block.timestamp > d.deadline) revert Expired();

        for (uint256 i; i < letters.length; ++i) {
            Letter calldata l = letters[i];
            if (!$.program[l.prog]) revert UnknownProgram();
            SouspliLetter.Envelope memory e = SouspliLetter.verify(l.envelope);
            bytes32 man = SouspliLetter.voiceManifestHash(
                l.prog, block.chainid, address($.society), id, l.stance == Stance.For ? "for" : "veto"
            );
            if (e.man != man) revert WrongLetter();
            if ($.voiced[id][e.author]) revert AlreadyVoiced(e.author);
            $.voiced[id][e.author] = true;

            bool isMember = $.society.isActive(e.author);
            if (l.stance == Stance.For) {
                bool onCommittee = $.isCommittee[e.author];
                if (!isMember && !onCommittee) revert NotEntitled(e.author);
                if (onCommittee) d.committeeFor += 1;
                if (isMember) d.membersFor += 1;
            } else {
                if (!isMember) revert NotEntitled(e.author);
                d.vetoes += 1;
            }
            emit LetterCounted(id, e.author, l.stance, e.id);
        }
        _evaluate($, d, id);
    }

    /// @notice Carry out a decision the committee passed, once the veto window has run.
    function execute(bytes32 id) external {
        AssemblyStorage storage $ = _s();
        Decision storage d = $.decisions[id];
        if (d.state != State.Passed) revert WrongState();
        if (block.timestamp > d.deadline) revert Expired();
        if (block.timestamp < d.passedAt + $.vetoWindow) revert TooEarly();
        _execute($, d, id);
    }

    function _evaluate(AssemblyStorage storage $, Decision storage d, bytes32 id) private {
        Kind kind = d.kind;
        bool vetoed = d.vetoes >= vetoThreshold();

        if (kind == Kind.CancelTimelockOp) {
            if (vetoed) _execute($, d, id);
            return;
        }
        // More than half of the members carries anything.
        if (uint256(d.membersFor) * 2 > $.society.activeCount()) {
            _execute($, d, id);
            return;
        }
        if (vetoed) {
            if (d.state != State.Vetoed) {
                d.state = State.Vetoed;
                emit Vetoed(id);
            }
            return;
        }
        if (d.state == State.Open && kind != Kind.SetCommittee && d.committeeFor >= $.threshold) {
            d.state = State.Passed;
            d.passedAt = uint48(block.timestamp);
            emit Passed(id, block.timestamp + $.vetoWindow);
        }
    }

    function _execute(AssemblyStorage storage $, Decision storage d, bytes32 id) private {
        d.state = State.Executed;
        Kind kind = d.kind;
        if (kind == Kind.ConfirmPayment) {
            (uint256 req, bytes32 receipt) = abi.decode(d.payload, (uint256, bytes32));
            $.society.ruleOnReceipt(req, receipt, true);
        } else if (kind == Kind.RejectPayment) {
            (uint256 req, bytes32 receipt) = abi.decode(d.payload, (uint256, bytes32));
            $.society.ruleOnReceipt(req, receipt, false);
        } else if (kind == Kind.Admit) {
            (address who, bytes32 nullifier, bytes32 proofLetter) = abi.decode(d.payload, (address, bytes32, bytes32));
            $.admissions.approve(who, nullifier, proofLetter);
        } else if (kind == Kind.Expel) {
            $.society.expel(abi.decode(d.payload, (address)));
        } else if (kind == Kind.SetCommittee) {
            (address[] memory committee_, uint32 threshold_) = abi.decode(d.payload, (address[], uint32));
            _setCommittee(committee_, threshold_);
        } else {
            $.timelock.cancel(abi.decode(d.payload, (bytes32)));
        }
        emit Executed(id);
    }

    // ── Admin (timelock) ─────────────────────────────────────────────────────

    function setProgram(bytes32 prog, bool allowed) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _s().program[prog] = allowed;
        emit ProgramSet(prog, allowed);
    }

    function setVetoRules(uint32 vetoWindow_, uint16 vetoBps_, uint16 vetoMin_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setVetoRules(vetoWindow_, vetoBps_, vetoMin_);
    }

    function setAdmissions(address admissions_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _s().admissions = IAdmissions(admissions_);
        emit AdmissionsSet(admissions_);
    }

    // ── Views ────────────────────────────────────────────────────────────────

    function decisionId(Kind kind, bytes calldata payload, bytes32 salt) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), kind, payload, salt));
    }

    /// @notice How many member vetoes block a decision right now.
    function vetoThreshold() public view returns (uint256) {
        AssemblyStorage storage $ = _s();
        uint256 share = ($.society.activeCount() * $.vetoBps + 9_999) / 10_000;
        return share > $.vetoMin ? share : $.vetoMin;
    }

    function decision(bytes32 id) external view returns (Decision memory) {
        return _s().decisions[id];
    }

    function hasVoiced(bytes32 id, address author) external view returns (bool) {
        return _s().voiced[id][author];
    }

    function committee() external view returns (address[] memory members, uint32 threshold) {
        AssemblyStorage storage $ = _s();
        return ($.committee, $.threshold);
    }

    function isProgram(bytes32 prog) external view returns (bool) {
        return _s().program[prog];
    }

    function config()
        external
        view
        returns (
            address society,
            address timelock,
            address admissions,
            uint32 vetoWindow,
            uint16 vetoBps,
            uint16 vetoMin
        )
    {
        AssemblyStorage storage $ = _s();
        return (address($.society), address($.timelock), address($.admissions), $.vetoWindow, $.vetoBps, $.vetoMin);
    }

    /// @notice The manifest hash a letter must carry to count as `stance` on decision `id`.
    function expectedManifest(bytes32 id, bytes32 prog, Stance stance) external view returns (bytes32) {
        return SouspliLetter.voiceManifestHash(
            prog, block.chainid, address(_s().society), id, stance == Stance.For ? "for" : "veto"
        );
    }

    // ── Internals ────────────────────────────────────────────────────────────

    function _setCommittee(address[] memory committee_, uint32 threshold_) private {
        AssemblyStorage storage $ = _s();
        if (threshold_ == 0 || threshold_ > committee_.length) revert BadParams();
        for (uint256 i; i < $.committee.length; ++i) {
            $.isCommittee[$.committee[i]] = false;
        }
        for (uint256 i; i < committee_.length; ++i) {
            if (committee_[i] == address(0) || $.isCommittee[committee_[i]]) revert BadParams();
            $.isCommittee[committee_[i]] = true;
        }
        $.committee = committee_;
        $.threshold = threshold_;
        emit CommitteeSet(committee_, threshold_);
    }

    function _setVetoRules(uint32 vetoWindow_, uint16 vetoBps_, uint16 vetoMin_) private {
        // A veto must stay possible and must have time to arrive.
        if (vetoWindow_ < 5 minutes || vetoWindow_ > 30 days) revert BadParams();
        if (vetoBps_ == 0 || vetoBps_ > 5_000 || vetoMin_ == 0 || vetoMin_ > 10) revert BadParams();
        AssemblyStorage storage $ = _s();
        $.vetoWindow = vetoWindow_;
        $.vetoBps = vetoBps_;
        $.vetoMin = vetoMin_;
        emit VetoRulesSet(vetoWindow_, vetoBps_, vetoMin_);
    }
}
