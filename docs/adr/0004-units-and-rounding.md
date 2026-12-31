# 4. Units, decimals and rounding

Status: accepted

## Context

The simplest pricing code multiplies an amount by a price and assumes the amount has 18 decimals
and the feed has 8. WBTC has 8 decimals. Under that assumption one whole bitcoin at $60,000 is
valued at $0.000006, and converting a dollar amount back to WBTC yields 10^10 times too many
tokens, which a liquidation would then try to pay out. Not all USD feeds have 8 decimals either.

Separately, every division in the engine has to round one way or the other, and the direction
decides who gets the leftover wei.

## Decision

Units:

- USD values and DSC amounts are 18-decimal fixed point. 1 DSC is accounted as 1 USD.
- Collateral amounts stay in the token's own decimals.
- Ratios (health factor, liquidation threshold, bonus) are 18-decimal, `1e18` = 100%.

At listing the engine reads `decimals()` from the token and from the feed, stores both, and
rejects anything above 18. Pricing normalises the feed answer to an 18-decimal price per whole
token and then does a single `mulDiv`:

```
usdValue    = amount    * price / 10^tokenDecimals
tokenAmount = usdAmount * 10^tokenDecimals / price
```

`Math.mulDiv` keeps the intermediate product at 512 bits, so there is no overflow before the
division and no precision lost by dividing early.

Rounding is always down:

- collateral value rounds down, so borrowing power is never overstated;
- the collateral owed to a liquidator rounds down, so a seizure never takes more than it should;
- the health factor rounds down, so a position exactly on the edge is judged conservatively;
- the minimum that a liquidator's price limit implies rounds down, so the limit holds to within
  one unit of the token.

## Consequences

- Any ERC-20 with 0 to 18 decimals and any feed with 0 to 18 decimals prices correctly. A fuzz
  test covers the whole grid, and a fork test checks real WBTC against the live BTC/USD feed.
- The party that loses a fraction of a wei is always the one interacting, never the system.
  Repeating an operation cannot extract rounding dust.
- Very small liquidations can round the seized amount to zero (1 wei of DSC is far less than
  1 satoshi). The price limit has one unit of slack and does not catch them: such a call burns
  its dust for nothing.
- Tokens whose balances change on their own (rebasing) or that take a fee on transfer break the
  assumption that the recorded amount is the held amount. They are not supported, and nothing in
  the engine tries to detect them.
