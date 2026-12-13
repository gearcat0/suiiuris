// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

interface ISociety {
    enum Status {
        None,
        Active,
        Suspended, // defaulted on a debt; restored by settling it
        Expelled
    }

    enum RequestState {
        None,
        Open, // waiting for a payer
        Taken, // a payer has claimed it or been assigned
        Receipted, // the payer says they paid
        Confirmed, // payment accepted; the requester owes amount + fee
        Repaid,
        Seized, // defaulted; collateral taken; fee and pledgers still owed
        Settled, // defaulted, later made good
        Cancelled
    }

    struct Params {
        uint128 depositAmount; // collateral every member puts in
        uint128 noShowPenalty; // payer who takes a request and lets the pay window lapse
        uint128 falseClaimPenalty; // payer whose receipt is rejected
        uint16 feeBps; // charged to the requester
        uint16 rewardBps; // paid to the payer; at most feeBps
        uint16 idleTargetBps; // share of assets kept out of Aave
        uint16 idleBandBps; // tolerance around the target before rebalancing
        uint32 claimWindow; // seconds a new request is open to volunteers
        uint32 payWindow; // seconds a payer has to submit a receipt
        uint32 repayPeriod; // seconds the requester has to repay
        uint32 exitNotice; // seconds between giving notice and leaving
        uint32 maxMembers;
    }

    struct Member {
        Status status;
        bool away; // not to be assigned payments
        uint48 exitNoticeAt;
        uint32 index; // position in the member list
        uint32 duties; // requests this member is still party to
        uint32 unsettled; // seized requests not yet made good
        uint128 collateral;
        uint128 locked;
        bytes32 nullifier;
    }

    struct Request {
        address requester;
        RequestState state;
        uint48 openedAt;
        address payer;
        uint48 takenAt;
        uint48 dueAt;
        address lastPayer; // penalised or rejected; not picked again
        uint128 amount;
        uint128 ownLocked; // part of amount locked from the requester's own collateral
        uint128 fee;
        uint128 reward; // still owed to the payer
        bytes32 letter; // Souspli envelope hash of the request letter
        bytes32 receipt; // Souspli envelope hash of the payer's receipt letter
        address[] pledgers;
        uint128[] drawn; // locked from each pledger
        uint128 stake; // locked from the payer while the request is in their hands
    }

    struct Init {
        address admin; // the timelock
        address guardian; // may pause
        address usdt;
        address assemblyAddr;
        address verifier;
        address aavePool; // zero to keep everything idle
        address aToken;
        bytes32 groupRoot; // Souspli group root envelope hash
        string locality;
        string requires; // Souspli admission rule, e.g. "passport age>=18 nationality=THA"
        Params params;
    }

    event Joined(address indexed member, bytes32 indexed nullifier);
    event ToppedUp(address indexed member, uint256 amount);
    event PledgeSet(address indexed pledger, address indexed beneficiary, uint256 cap);
    event AwaySet(address indexed member, bool away);
    event ExitNoticed(address indexed member, uint256 at);
    event Exited(address indexed member, uint256 collateral);
    event Expelled(address indexed member);
    event Requested(uint256 indexed id, address indexed requester, uint256 amount, bytes32 letter);
    event Cancelled(uint256 indexed id);
    event Taken(uint256 indexed id, address indexed payer, bool assigned);
    event Released(uint256 indexed id, address indexed payer);
    event Receipted(uint256 indexed id, address indexed payer, bytes32 receipt);
    event Rejected(uint256 indexed id, address indexed payer);
    event Confirmed(uint256 indexed id, address indexed payer, uint256 dueAt);
    event Repaid(uint256 indexed id, address indexed by, uint256 paid);
    event Seized(uint256 indexed id, uint256 fromRequester, uint256 fromPledgers);
    event Settled(uint256 indexed id, address indexed by, uint256 paid);
    event Penalised(address indexed member, uint256 amount);
    event Collected(address indexed account, uint256 amount);
    event Rebalanced(uint256 idle, uint256 inAave);
    event AaveSupplyFailed(uint256 amount);
    event ParamsSet(Params params);
    event VerifierSet(address verifier);
    event AssemblySet(address assemblyAddr);
    event AaveSet(address pool, address aToken);
    event ReserveSwept(address to, uint256 amount);

    error NotMember();
    error NotAllowed();
    error WrongState();
    error BadAmount();
    error BadParams();
    error TooEarly();
    error Insufficient();
    error NullifierUsed();
    error NoEligiblePayer();
    error Obligations();
    error Full();

    function isActive(address account) external view returns (bool);
    function activeCount() external view returns (uint256);
    function ruleOnReceipt(uint256 id, bytes32 receipt, bool paid) external;
    function expel(address member) external;
}
