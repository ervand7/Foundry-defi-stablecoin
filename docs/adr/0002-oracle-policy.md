# 2. What happens when a price cannot be trusted

Status: accepted

## Context

Every decision the engine makes about solvency depends on Chainlink. Feeds fail in a few known
ways: they stop updating, they report zero or a negative number, a round is started but never
answered, and on rollups they keep serving the last pre-outage answer while the sequencer is down.
Acting on any of those is worse than not acting, but freezing the whole protocol is also a cost,
and it lands on users who did nothing wrong.

Two details from the Chainlink documentation shape the checks:

- `answeredInRound` is deprecated and always equals `roundId` on OCR aggregators, so the
  classic `answeredInRound >= roundId` check verifies nothing.
- Heartbeats differ per feed and per chain. A single global timeout is either too loose for the
  fast feeds or freezes the slow ones.

## Decision

`OracleLib.latestPrice` reverts unless the answer is positive and `updatedAt` is not in the future
and at most `maxPriceAge` old. An unanswered round (`updatedAt == 0`) fails that as the oldest
possible answer. `maxPriceAge` is set per collateral at construction.

If the engine is given a sequencer uptime feed (rollups), every price read also requires the
sequencer to be up and to have been up for longer than `SEQUENCER_GRACE_PERIOD` (1 hour). An
uptime feed with `startedAt == 0` counts as down. On L1 the feed is the zero address and the
check is skipped.

The engine reads a price only where a price can change the outcome:

| Action | Needs a price |
| --- | --- |
| `burnDsc` | never |
| `depositCollateral` by an account without debt, or into a balance that already exists | never |
| `depositCollateral` by an account with debt, of a token it holds none of | yes, for that token |
| `redeemCollateral` with no debt | never |
| `mintDsc`, `redeemCollateral` with debt, `liquidate` | yes, for every collateral the account holds |

An account is priced only through the feeds of tokens it actually has a balance in.

That rule has a sharp edge, and it is the reason one kind of deposit is priced. A position that
holds any amount of a token cannot be valued while that token's feed is down, and a position that
cannot be valued cannot be liquidated. If deposits never looked at the oracle, a borrower about to
be liquidated could deposit one unit of a collateral whose feed is stale and stay out of reach
until the feed comes back. So an account with debt may only start holding a token that can be
priced at that moment. Topping up a balance adds no new dependency and stays free of the oracle.

The constructor applies the same checks once to every feed it is given, and calls the uptime feed
if there is one. A deployment that points at a retired feed fails instead of producing an engine
that can never price one of its collaterals.

## Consequences

- A bad feed freezes borrowing, leveraged withdrawals and liquidations of the positions that
  hold that collateral. Everyone can still top up and repay, and anyone without debt can leave.
  A WETH-only position does not notice a broken BTC feed.
- The deposit rule only helps once a feed is already down. A token that was added while its
  feed worked ties the position to that feed: if it stops, the position cannot be liquidated
  until it returns, however small the balance. Valuing an unpriceable collateral at zero would avoid that,
  and would let healthy positions be liquidated during an outage instead. A system with
  governance would delist the token; this one has to sit the outage out.
- On a rollup the same rule keeps a borrower from adding a new collateral while the sequencer is
  down or inside the grace period.
- Liquidations pause together with borrowing. During an outage the protocol can accumulate
  positions that should have been liquidated; the alternative is liquidating at a price known to
  be wrong.
- After a sequencer outage borrowers get the grace period to repair their positions before
  liquidators can act.
- There is no fallback oracle and no sanity bound on the answer. If Chainlink reports a wrong
  but fresh and positive price, the engine uses it. This includes the legacy `minAnswer` /
  `maxAnswer` clamps on older aggregators.
- WBTC is listed with the BTC/USD feed, which prices bitcoin and not the wrapper. A depeg would
  go unnoticed. Multiplying in a WBTC/BTC feed would fix that at the cost of a second feed per
  collateral.
- Because nobody can change `maxPriceAge` later, a feed whose heartbeat is lengthened by
  Chainlink would freeze its collateral permanently (top-ups and repayments excepted).
