# Decentralized Stablecoin

[![CI](https://github.com/ervand7/Foundry-defi-stablecoin/actions/workflows/ci.yml/badge.svg)](https://github.com/ervand7/Foundry-defi-stablecoin/actions/workflows/ci.yml)

A minimal over-collateralised stablecoin. Deposit WETH or WBTC, mint DSC against it, get liquidated
if the collateral stops covering the debt twice over. Two contracts, no governance, no fees, no
admin keys, nothing upgradeable.

The starting point was the stablecoin from [Cyfrin's Foundry course](https://github.com/Cyfrin/foundry-defi-stablecoin-cu).
That design went through a public [CodeHawks contest](https://codehawks.cyfrin.io/c/2023-07-foundry-defi-stablecoin)
and collected a long list of findings, which makes it a good exercise: this repository is a rewrite
from scratch that fixes them in the design rather than patching around them.
[What changed](#what-changed-from-the-reference-design) has the list.

> Not audited. Written to be read, not to hold money.

## The protocol on one screen

| | |
| --- | --- |
| Collateral | WETH and WBTC, fixed at deployment |
| Peg | 1 DSC is accounted as 1 USD |
| Minimum collateralisation | 200% (`LIQUIDATION_THRESHOLD` = 50%) |
| Liquidation bonus | 10% |
| Prices | Chainlink, staleness limit per feed, sequencer uptime check on L2 |
| Admin | none |

A position is described by its **health factor**:

```
HF = collateral value × 0.5 / debt
```

At 1 or above the position is safe. Below 1 anyone may liquidate it.

```
Alice deposits 10 WETH at $2,000          collateral $20,000
Alice mints 10,000 DSC                    HF = 20,000 × 0.5 / 10,000 = 1.0
ETH falls to $1,600                       HF = 16,000 × 0.5 / 10,000 = 0.8
Bob repays 1,600 DSC of her debt          and receives $1,760 of WETH, i.e. 1.1 WETH
Alice now has 8.9 WETH and owes 8,400     HF ≈ 0.85
```

These are the numbers in `test_PartialLiquidationPaysTenPercentBonus`.

## Design

```
                 collateral                       mint / burn
   user  ───────────────────────►  DSCEngine  ───────────────────►  DecentralizedStableCoin
                                       │
                                       └── OracleLib ──► Chainlink price feeds
                                                         (+ sequencer uptime feed on L2)
```

- **The engine deploys the token.** The token's only minter is whoever ran its constructor, and
  that is the engine. No ownership to hand over, no owner afterwards.
  [ADR 1](docs/adr/0001-engine-deploys-the-token.md)
- **Books first, tokens last.** Every state-changing function updates the accounting, then checks
  the health of whoever took on risk, then moves tokens. Tokens are only touched in the last
  step, so a transfer hook always finds the engine's books final. A transient-storage reentrancy
  lock sits on top as a seatbelt.
- **Getting safer does not wait for a price.** Repaying and topping up collateral never touch the
  oracle, an account without debt is not priced at all, and a position depends only on the feeds
  of the collateral it actually holds. A dead feed freezes as little as possible. One deposit does
  need a price, a borrower starting to hold a collateral it had none of, and the ADR explains why.
  [ADR 2](docs/adr/0002-oracle-policy.md)
- **Liquidations do not get stuck on arithmetic.** While prices are available, an unhealthy
  position can always be closed in full. The bonus shrinks when the collateral no longer covers
  it instead of making the call revert, repayments are capped at the debt, a fill must leave the
  position better off, and the liquidator names the highest price it will pay rather than an
  amount it expects, because both sides of a fill can shrink.
  [ADR 3](docs/adr/0003-liquidation-rules.md)
- **Decimals are read, not assumed.** Token and feed decimals are taken from the contracts at
  listing; all conversions are a single `mulDiv` that rounds against the caller.
  [ADR 4](docs/adr/0004-units-and-rounding.md)

## What changed from the reference design

| In the reference design | Here |
| --- | --- |
| Every token is priced as if it had 18 decimals and every feed 8. One WBTC is worth $0.000006 as collateral, and a liquidation paid in WBTC is off by 10^10. | Decimals come from the token and the feed. Covered by a fuzz test over all decimal combinations and a fork test against the real WBTC. |
| The token inherits `ERC20Burnable` and only restricts `burn`, so `burnFrom` stays open. Ownership is passed to the engine in a separate transaction. | No `ERC20Burnable`, no `Ownable`. The engine creates the token and is its immutable minter. |
| Liquidation always pays the full 10%. Under 110% collateralisation the subtraction underflows and the position cannot be liquidated at all. | The seized amount is capped at what the account has. Such a position can be closed in full, and the liquidator still profits down to 100%. |
| A liquidation fails if the liquidator's own health factor is below 1. | The liquidator's position is not checked. It takes on no risk. |
| `debtToCover` above the debt underflows, so a full liquidation needs the exact figure and reverts if anything changes it first. | Capped at the outstanding debt. `type(uint256).max` means everything. |
| Repaying needs an `approve` first, and `burnDsc` reverts for a position that is still unhealthy afterwards. | The engine burns from the caller directly, and repaying is never blocked. |
| One hard-coded 3-hour staleness timeout for all feeds, no check that the answer is positive, no L2 sequencer check. | Maximum age per feed, zero and negative answers rejected, optional sequencer uptime feed with a grace period. |
| A stale feed freezes every function that touches a health factor, including repayments. | Repayments, collateral top-ups and debt-free withdrawals keep working. |
| The same token can be listed twice and is then counted twice. Feed addresses are taken on trust. | Duplicates are rejected in the constructor, along with zero addresses, unsupported decimals and feeds that do not return a usable price. |
| `transfer` / `transferFrom` with a manual `bool` check, which reverts on tokens that return nothing. | `SafeERC20`. |
| No events for minting, burning or liquidation. | Every state change emits one. |
| The deploy script falls back to mock tokens on any chain it does not know. | Unknown chains are an error, and the script refuses to broadcast to mainnet. |
| The deployer's private key is passed on the command line from `.env`. | Encrypted keystore (`cast wallet import`). |

## Layout

```
src/
  DSCEngine.sol                 collateral, debt, liquidations
  DecentralizedStableCoin.sol   ERC-20 with permit, minted and burned by the engine only
  libraries/OracleLib.sol       Chainlink reads that revert instead of returning a doubtful price
  interfaces/                   external surface, events and errors
script/
  DeployDSC.s.sol               deploys the engine, which deploys the token
  NetworkConfig.s.sol           constructor arguments per chain
  FaucetToken.sol               stand-in collateral for Sepolia, mintable by anyone
test/
  unit/                         one file per engine operation, plus token, oracle library, deploy script
  fuzz/                         stateless properties
  invariant/                    handler-driven stateful fuzzing
  fork/                         real WETH, WBTC and Chainlink feeds on a mainnet fork
docs/adr/                       the reasoning behind the decisions above
```

## Getting started

You need a current [Foundry](https://getfoundry.sh) (`foundryup`). CI runs v1.11.0.

```bash
git clone --recurse-submodules https://github.com/ervand7/Foundry-defi-stablecoin.git
cd Foundry-defi-stablecoin
forge test
```

`make help` lists the other targets (coverage, gas report, lint, Slither, deployment).

## Tests

| Layer | What it pins down |
| --- | --- |
| Unit | Every revert and every branch. Liquidation with exact numbers in all three zones: healthy enough for the full bonus, too thin for it, and under water. Collateral tokens that return `false`, return nothing, or re-enter. |
| Fuzz | Minting stops exactly at the threshold for any amount and price. Pricing is right for any pair of token and feed decimals. A liquidation of any size either reverts or improves the position, never pays more than debt plus bonus, and never costs the liquidator more per token than its limit. A full liquidation always goes through. |
| Invariant | Five accounts deposit, mint, repay, withdraw, liquidate each other and trade DSC while prices move. The handler bounds every call so that it must succeed, and the suite runs with `fail_on_revert = true`. |
| Fork | The engine on a pinned mainnet block with the real tokens and feeds, including a WBTC position that gets liquidated. |

The invariants:

1. DSC total supply equals the sum of all recorded debts.
2. The engine holds exactly the collateral its books attribute to depositors, and that equals
   deposits minus withdrawals and seizures as counted by the handler.
3. As long as no account is liquidatable, the collateral held is worth at least twice the supply.

Line and branch coverage of `src/` is 100% (`make coverage`).

The fork tests skip themselves unless `MAINNET_RPC_URL` is set. It has to be an archive node,
because the block is pinned:

```bash
MAINNET_RPC_URL=<archive node url> make test-fork
```

## Deploying

Locally, with mock tokens and feeds. The mock prices never expire; call `updateAnswer` on a feed
to move one.

```bash
make anvil          # in one terminal
make deploy-anvil   # in another
```

On Sepolia the script uses the real Chainlink ETH/USD and BTC/USD feeds and deploys two faucet
tokens as collateral, since there is no canonical WBTC there. Anyone can mint them, up to 1,000
tokens per call.

```bash
cast wallet import deployer --interactive   # once, stores an encrypted keystore
cp .env.example .env                        # fill in SEPOLIA_RPC_URL and ETHERSCAN_API_KEY
make deploy-sepolia
```

The mainnet entry in `NetworkConfig` is there for the fork tests. The script reverts if asked to
broadcast to mainnet.

## Limitations

Things a production system would need and this one deliberately does not have:

- **No backstop for bad debt.** A position worth less than its debt can only be closed by someone
  willing to lose money on it. Until then part of the supply is not fully backed.
- **Nothing ties the market price to $1.** DSC is valued at one dollar inside the engine. There
  is no redemption at face value, no stability module and no interest rate to pull an outside
  price back.
- **One oracle.** No fallback source and no sanity bounds: a wrong but fresh Chainlink answer is
  used as is.
- **A position is frozen by any one of its feeds.** Valuing a position takes a price for every
  collateral in it. While one of those feeds is down the position can be neither borrowed
  against nor liquidated, even if it holds a single unit of that token. The engine stops a
  borrower from adding such a token once its feed is already down. It cannot do anything about
  one that was added earlier.
- **WBTC is priced as BTC.** The BTC/USD feed knows nothing about the wrapper's backing. If WBTC
  lost its peg the engine would keep valuing it as bitcoin.
- **No close factor, no debt floor, no debt ceiling.** A barely unhealthy position can be
  liquidated in full, dust positions may not be worth liquidating, and exposure to one collateral
  is unlimited.
- **Immutable.** No pause and no upgrade path. A bug or a retired feed means a new deployment.
- **Plain ERC-20s only.** Fee-on-transfer and rebasing tokens, and tokens with more than 18
  decimals, are not supported.

## License

[MIT](LICENSE)
