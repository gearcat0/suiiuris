# Suiiuris

A mutual aid society as a DAO, for use with [Souspli](../souspli). Members of one local area each
deposit the same USDT collateral; when one is stuck, another pays the bill off chain and is made
whole from the pool. A committee rules on disputes, the members can veto, and every vote is a signed
Souspli letter verified on chain.

**Experimental. Unaudited. Testnet only.** The design is in [docs/DESIGN.md](docs/DESIGN.md).

There is a talk that explains the idea, the protocol, the contracts and each transaction of the
Sepolia run: [Suiiuris: a friendly society on chain](https://claude.ai/artifact/6FgeL4CRfiq7dZVduvGrJJ).
Its source is in `talk/`.

Every transaction of that run, with its decoded arguments and the letters it carried, is listed in
[Suiiuris Sepolia transactions](https://claude.ai/artifact/UXkXnDm4qEKQTPTy5DUhWq).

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
| `letters/` | The vote letters of the Sepolia run, rebuilt as Souspli bundles |
| `talk/` | Source of the slide deck; `python3 talk/gen.py` regenerates `talk/project/` |
| `yieldnest-vault/` | Reference only; not built |

## Use

    make test                 # unit + invariant tests
    make fork                 # Aave fork tests
    make verify-deployment    # check the Sepolia deployment

Deploy (the key only signs as owner of the Safe; see the header of `script/Deploy.s.sol`):

    COMMITTEE=0x…,0x…,0x… forge script script/Deploy.s.sol --rpc-url sepolia \
      --account <name> --password-file <file> --sender <address> --broadcast --slow

## Sepolia deployment

| Contract | Address |
|---|---|
| Society (proxy) | [`0xf1D2145dE3Bb4C6F697792C0Dfe4459bf3a73483`](https://sepolia.etherscan.io/address/0xf1D2145dE3Bb4C6F697792C0Dfe4459bf3a73483) |
| Assembly (proxy) | [`0x1CA924C121aCDb3cfF60bc54E45c1B2823e4D4C5`](https://sepolia.etherscan.io/address/0x1CA924C121aCDb3cfF60bc54E45c1B2823e4D4C5) |
| Timelock (1 hour) | [`0xF3Df2B04756df0a47e38dee851F95A3a252Ed400`](https://sepolia.etherscan.io/address/0xF3Df2B04756df0a47e38dee851F95A3a252Ed400) |
| Admin Safe | [`0x39f17200AdbDE6A6E6b5c2dD67046ee8E4E130f4`](https://sepolia.etherscan.io/address/0x39f17200AdbDE6A6E6b5c2dD67046ee8E4E130f4) |
| Eligibility verifier | [`0x00fC754435e3cbb3344659cB644b2D4AA3da14C2`](https://sepolia.etherscan.io/address/0x00fC754435e3cbb3344659cB644b2D4AA3da14C2) |
| Society implementation | [`0x454BBD3513fadA73749a9f2B1017F8C7dF403DBe`](https://sepolia.etherscan.io/address/0x454BBD3513fadA73749a9f2B1017F8C7dF403DBe) |
| Assembly implementation | [`0xdfe3FB7A7160AD5799B1D708641f67D9c055C876`](https://sepolia.etherscan.io/address/0xdfe3FB7A7160AD5799B1D708641f67D9c055C876) |
| Society ProxyAdmin | [`0x564C2cA10ddC55463A4D0A0F36347088C1d95D8B`](https://sepolia.etherscan.io/address/0x564C2cA10ddC55463A4D0A0F36347088C1d95D8B) |
| Assembly ProxyAdmin | [`0xE9bc0027CEFeCa597bb3cf7866C9955791DB0dfF`](https://sepolia.etherscan.io/address/0xE9bc0027CEFeCa597bb3cf7866C9955791DB0dfF) |

The source is verified on Etherscan and Sourcify. To call the society or the assembly from
Etherscan, open the proxy's page and use the "Read as Proxy" and "Write as Proxy" tabs. The same
addresses are in `deployments/suiiuris-11155111.json`.
