# 3. Liquidation rules

Status: accepted

## Context

The textbook rule is: when a position's health factor drops below 1, anyone may repay some of its
debt and take collateral worth the repayment plus a 10% bonus. Implemented literally, it has four
problems, and fixing the first and the third creates a fifth.

1. **It stops working when it matters most.** Once collateral is worth less than 110% of the
   debt there is not enough to pay the bonus on a full repayment. If the engine insists on the
   full bonus the subtraction underflows, the call reverts, and the position cannot be liquidated
   at all on its way to becoming bad debt.
2. **Partial fills can make things worse.** Below 110%, paying out 1.10 per 1.00 repaid lowers
   the collateral ratio of what is left. A liquidator can take the bonus on half the position and
   leave the other half in worse shape than before.
3. **Exact amounts are fragile.** If `debtToCover` has to be at most the current debt, a borrower
   who repays 1 wei just before a full liquidation makes it revert.
4. **Checking the liquidator's own health factor is pointless.** The liquidator pays with DSC it
   already holds and takes on no new debt. The check only removes liquidators exactly when prices
   are falling and many positions, possibly including theirs, are under pressure.
5. **A minimum amount is the wrong guard for the liquidator.** Once seizures are capped at what
   the account holds, a liquidator can be handed less collateral than the oracle price promises
   and needs a way to refuse. The familiar `minAmountOut` does not survive capping the debt: a
   borrower repays a little just before the liquidation lands, the fill gets proportionally
   smaller, falls below the minimum and reverts. That is problem 3 again.

## Decision

`liquidate(account, token, debtToCover, maxDscPerToken)`:

- requires the account's health factor to be below 1;
- caps `debtToCover` at the account's debt, so `type(uint256).max` means "all of it";
- seizes collateral worth the covered debt plus 10%, capped at the account's balance of `token`.
  When the cap applies the liquidator gets everything there is and a smaller bonus;
- reverts with `PriceLimitExceeded` if the fill would cost the caller more than `maxDscPerToken`
  DSC per whole token. A fill that shrinks on both sides keeps its price and goes through, one
  that shrinks only on the collateral side does not;
- reverts with `HealthFactorNotImproved` unless the account's health factor strictly increases;
- does not look at the liquidator's position.

There is no close factor: a liquidator may repay the entire debt of any position with a health
factor below 1.

## Consequences

For a position with a single collateral there are three zones, by collateral value relative to
debt:

| Zone | Partial liquidation | Full liquidation |
| --- | --- | --- |
| 110% and above | allowed, full bonus | allowed, full bonus |
| 100% to 110% | reverts (would worsen the position) | allowed, liquidator takes all collateral, bonus between 0 and 10% |
| below 100% | reverts | allowed, but at a loss to the liquidator |

- With several collaterals the zones describe the position as a whole, not each token. A
  partial fill may empty a small leg at a reduced bonus, or even above the market price, and
  still be accepted, because the health factor of the whole position goes up. The price limit is
  what protects the liquidator there.
- A position can always be closed while someone is willing to and its collateral can be priced
  (ADR 2). Between 100% and 110% that someone still profits, so no bad debt has to appear there.
- Below 100% nobody is paid to act. The shortfall stays in the system as DSC that is not fully
  backed until a volunteer burns DSC to close it. There is no insurance fund, no stability pool
  and no socialisation of losses. This is the main thing missing for real money.
- The capped seizure means a liquidator can receive less collateral per DSC than the oracle
  price suggests: because another liquidator got there first, or because the account simply
  holds little of the requested token. `maxDscPerToken` is the guard. It works like a limit
  order rather than a swap's minimum output, since here the input can shrink as well.
  `type(uint256).max` switches it off, and then even a fill that seizes nothing is accepted.
- Seizure is per token. A multi-collateral position below 110% overall may need several calls,
  and the last ones are subject to the "must improve" rule.
- Without a close factor a borrower who is barely under water can lose the 10% on the whole
  position. It keeps the rules simple and leaves no dust behind; a production system would
  likely limit the first fill.
- Without a debt floor, positions too small to be worth the gas of liquidating can exist.
