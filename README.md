# Suiiuris

A mutual aid society as a DAO, for use with [Souspli](../souspli). Members of one local area each
deposit the same USDT collateral; when one is stuck, another pays the bill off chain and is made
whole from the pool. A committee rules on disputes, the members can veto, and every vote is a signed
Souspli letter verified on chain.

**Experimental. Unaudited. Testnet only.** The design is in [docs/DESIGN.md](docs/DESIGN.md).

## Layout

| Path | |
|---|---|
| `src/MutualAidSociety.sol` | Members, collateral, pledges, requests, treasury (idle USDT + Aave v3) |
| `src/Assembly.sol` | Decisions by Souspli letter: committee, member veto, member majority |
| `src/lib/SouspliLetter.sol` | On-chain verification of a Souspli envelope |
| `src/verifiers/` | Eligibility (passport) verifier, first version |
| `souspli/aid-voice.html` | The Souspli letter type that is a vote |
| `souspli/make-letter.ts` | Builds a signed vote with Souspli's format library |
| `script/Deploy.s.sol` | Deployment from a Safe |
| `script/Verify.s.sol` | Checks a live deployment's roles and wiring |
| `script/GenerateUpgradeTxData.s.sol` | Calldata for a timelocked upgrade, for the Safe |
| `script/scenario.sh` | End-to-end run against a live deployment |
| `yieldnest-vault/` | Reference only; not built |

## Use

    make test                 # unit + invariant tests
    make fork                 # Aave fork tests
    make verify-deployment    # check the Sepolia deployment

Deploy (the key only signs as owner of the Safe; see the header of `script/Deploy.s.sol`):

    COMMITTEE=0x…,0x…,0x… forge script script/Deploy.s.sol --rpc-url sepolia \
      --account <name> --password-file <file> --sender <address> --broadcast --slow

Addresses of the Sepolia deployment are in `deployments/suiiuris-11155111.json`.
