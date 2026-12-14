# Suiiuris — design

A mutual aid society as a DAO, for use with [Souspli](../../souspli). Experimental; testnet only.

Members live in the same area and have each deposited the same amount of USDT. When one of them
is stuck — a card that stopped working — another member pays the bill off chain (PromptPay) and
is made whole in USDT from the pool. The member who was helped repays with a small fee, or loses
the collateral that stood behind the request.

## Contracts

| Contract | What it is |
|---|---|
| `MutualAidSociety` | Members, collateral, pledges, requests, debts, and the treasury (idle USDT + Aave). Upgradeable. |
| `Assembly` | Decisions. Signed Souspli letters are the votes: committee rulings, member vetoes, member majorities. Upgradeable. |
| `CommitteeAttestedVerifier` | First eligibility verifier: records the committee's admission of an address and its passport nullifier. Replaceable. |
| `SocietyTimelock` | OpenZeppelin `TimelockController`. Delay in front of every admin action; the assembly can cancel. |
| `SouspliLetter` (library) | Verifies a Souspli envelope and rebuilds an `aid-voice` manifest hash on chain. |

Decisions live in their own contract because one contract holding everything would exceed the
24 KB code limit; it also keeps the money and the voting separately upgradeable.

## Who controls what

| Who | Power | How |
|---|---|---|
| Admin Safe | Upgrades, parameters, Aave configuration, verifier, reserve spending | Proposes and executes on the timelock; nothing takes effect before the delay |
| Admin Safe | Pause | Directly. Pausing stops new joins, new requests, and taking or assigning a request. Filing a receipt, repaying, collecting and leaving stay open, since the pay window keeps running. Unpausing goes through the timelock |
| Committee (n addresses, threshold k) | Rules on disputed payments, admissions, expulsions | k letters "for" pass a decision; it executes after the veto window |
| Members | Veto | Letters "veto" from 20% of active members (never fewer than 2) block a committee decision |
| Members | Veto admin actions | The same veto on a timelock operation id cancels it (the assembly holds the timelock's canceller role) |
| Members | Decide directly | Letters "for" from more than half of the active members execute any decision at once, vetoed or not — including seating a new committee, which only they can do |

No plain key holds any role at any time. Contracts are created by the Safe itself and every admin
is fixed at construction: the timelock owns both proxy admins and is the admin of both contracts;
nobody administers the timelock but the timelock.

## Collateral and pledges

- Every member deposits `depositAmount` (500 USDT). `free = collateral − locked`.
- `setPledge(beneficiary, cap)` lets a chosen member draw up to `cap` of your collateral. You may
  pledge to several members and the caps may add up to more than you have.
- A request locks the requester's own free collateral first, then draws on the pledgers she names,
  each up to `min(cap − already drawn, pledger's free collateral)`. Locks are taken when the request
  is made, so collateral cannot be overdrawn and overlapping pledges are first come, first served.

The examples from the brief are tests: Charlie requests 750 with David's 250
(`test_pledge_charlieCanRequest750WithDavids250`); David pledges 250 to Charlie and all 500 to two
others, and the first to ask gets it (`test_pledge_overlappingPledgesAreFirstComeFirstServed`).

## A request, step by step

| Step | Call | Result |
|---|---|---|
| 1 | `request(amount, pledgers, letter)` | Collateral locked. `letter` is the hash of the Souspli letter with the payee and payment details. **Open** |
| 2 | `claim(id)` | Any eligible member volunteers within the claim window (10 min). **Taken** |
| 2′ | `assign(id)` | After the window anyone may have the next member in turn picked; members marked away are skipped |
| 2″ | `release(id)` | A payer who lets the pay window (30 min) lapse loses the no-show penalty; the request reopens. An open request left for 30 days can be cancelled by anyone |
| 3 | `submitReceipt(id, receipt)` | The payer says the payment is made; `receipt` is the hash of their receipt letter. **Receipted** |
| 4 | `acknowledge(id)` | The requester agrees. **Confirmed** — no committee needed |
| 4′ | Assembly decision | In a dispute the committee confirms or rejects by letter, subject to veto. The decision names the receipt it rules on. A rejected payer loses the false-claim penalty |
| 5 | — | On confirmation the payer is credited `amount`. The requester owes `amount + fee` within 14 days |
| 6 | `repay(id)` | Locks released, payer credited the reward. **Repaid** |
| 6′ | `seize(id)` | Past due: the locked collateral is taken, the requester's own first, then pledgers'. The requester is suspended. The payer's reward waits until she settles. **Seized** |
| 7 | `repay(id)` on a seized request | The requester pays the fee and what the pledgers lost; pledgers are credited; she is restored. **Settled** |

Money owed to anyone (payment made, reward, returned collateral) is a credit withdrawn with
`collect()`.

**Fee and reward.** Fee 2%, reward 2% (configurable; reward ≤ fee). The lock covers the principal,
so a member can ask for the whole 500. The fee is unsecured, so the payer's reward is paid when the
fee arrives. After a default it is paid only when the requester settles. The fee is rounded up.

**The payer's stake.** Taking a request locks the larger of the two penalties from the payer's
collateral until the request is confirmed or reopened, so a penalty always has something to take.

**Accounting identity**, checked by invariant tests after random sequences of every action:

    USDT held + aUSDT + principal receivable  ==  collateral + credits + reserve,   reserve ≥ 0

The reserve is fees above rewards, penalties and Aave interest. It is the society's loss buffer;
only the timelock can spend it, and never more than it holds.

## Deciding whether a payment happened

The payment is off chain, so its truth is a matter of agreement. In order of strength:

1. The requester acknowledges it. She carries the debt, so her word settles it.
2. Otherwise the committee rules by letter, and members can veto.
3. A majority of members can overrule both.

TLSNotary proofs or DKIM proofs over a bank's receipt e-mail can later replace step 2 for the
payments they cover, without changing the rest.

## Letters are the votes

A Souspli letter is signed with an Ethereum key (EIP-191) over

    "thing-envelope-v1:" ‖ base64url(sha256(canonical CBOR of the envelope without its signature))

and the envelope names the sha256 of the manifest, which holds the program hash and the args. So a
contract can check a letter with the `sha256` precompile and `ecrecover`.

A vote is a letter of type **`aid-voice`** (`souspli/aid-voice.html`) with exactly four args:

| arg | value |
|---|---|
| `chain` | chain id, integer |
| `society` | the society's address, 40 lowercase hex characters |
| `subject` | the decision id, 64 lowercase hex characters |
| `stance` | `for` or `veto` |

`Assembly.submitLetters(decisionId, letters)` takes envelopes from anyone — voters need no gas. For
each it verifies the signature, rebuilds the manifest those four args must produce and compares its
hash with the one the envelope signed, checks the program hash is an allowed one, and counts one
voice per author per decision. Because the letter names the chain, the society and the decision, it
cannot be replayed anywhere else, and a relayer cannot relabel a veto as support.

The Solidity verifier is tested against letters built and admitted by Souspli's own format library
(`souspli/gen-fixtures.sh` → `test/fixtures/letters.json`) and against Souspli's conformance vector.

**Contract wallets.** Souspli's specification forbids contract-wallet authors, because checking
them needs a chain. Here the checker is a chain, so an author address with code is checked through
ERC-1271. A member can therefore be a Safe. The stock Souspli app will show such a letter as
unverifiable; the assembly counts it.

Other letters are referenced by hash only: the request letter, the receipt letter, the
passport-proof letter behind an admission, and the Souspli group root of the society. They are the
record and the discussion; the chain holds the money and the tally.

## Admission: nationality and age

`MutualAidSociety.join(proof)` asks an `IEligibilityVerifier` for a **nullifier** — one value per
passport — and refuses a nullifier already in use, so one passport is one member.

Souspli already has `passport-proof` letters: zkPassport proofs of age and nationality, bound to
the author's address, with one nullifier per passport per scope (`souspli:group:<root>`). In this
first version the committee checks that letter in Souspli and admits the applicant by an `Admit`
decision naming the address, the nullifier and the letter's hash; members can veto it like any
other decision. The society stores the Souspli group root and the rule text
(`passport age>=18 nationality=THA`).

An on-chain proof verifier can replace `CommitteeAttestedVerifier` through the timelock. Two things
to know before building it: Souspli pins its own certificate roots rather than zkPassport's
on-chain registry, and it supports only Canadian and Dutch passports today.

## Treasury

Half of the assets stay idle (`idleTargetBps = 5000`, ±5% band); `rebalance()`, callable by anyone,
supplies the excess to Aave v3 or withdraws the shortfall. A payout larger than the idle balance
pulls the difference out of Aave. If Aave refuses a deposit the funds stay idle and nothing fails.
USDT is handled as Tether really behaves: no return values, allowance reset before approval, and
deposits checked by balance difference.

## Parameters (defaults)

| Parameter | Value | | Parameter | Value |
|---|---|---|---|---|
| Deposit | 500 USDT | | Claim window | 10 min |
| Fee / reward | 2% / 2% | | Pay window | 30 min |
| No-show penalty | 5 USDT | | Repayment period | 14 days |
| False-claim penalty | 25 USDT | | Exit notice | 7 days |
| Idle target / band | 50% / 5% | | Veto window | 1 day (10 min on Sepolia) |
| Committee threshold | 2 of 3 | | Veto threshold | 20% of members, min 2 |
| Timelock delay | 1 day (1 hour on Sepolia) | | Max members | 200 |

## Known limits

- **A very small society is ruled by very few.** "More than half" of one member is one member: the
  first member admitted can admit others alone. This is how the founders bootstrap; it stops
  mattering once there are several members.
- **Assignment is in turn, not random.** A cursor walks the member list, so nobody can choose who
  is picked, but the order is predictable.
- **Aave can hold money up.** If the pool will not pay out, `collect` pays what is idle and the
  rest stays owed until it does.
- **Windows are read when used.** A change to the claim or pay window applies to requests already
  open. The timelock can set them only between 5 minutes and 30 days; the exit notice is at most
  90 days.
- Nobody is paid to call `assign`, `seize`, `release` or `rebalance`.
- **The exchange rate is a claim.** The requester states the THB amount in her letter and the USDT
  amount on chain; the payer checks them before volunteering.
- **Pledging is trust.** A requester colluding with a payer can acknowledge a payment that never
  happened and default, costing her pledgers what they pledged. She loses her own collateral first.
- **Committee admission is trusted.** Until an on-chain passport verifier exists, the committee
  (checked by member veto) vouches for nationality, age and the nullifier.
- **Stale pledges.** Pledges made by a member who leaves are inert, but revive if the same address rejoins.
- **Not independently audited.** A self-review in December 2026 found and fixed the defects listed
  in [the review report](https://claude.ai/artifact/8JberDCFy4hg6Ym5R4byNp). Sepolia only.
