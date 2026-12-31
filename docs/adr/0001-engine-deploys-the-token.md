# 1. The engine deploys the token and nobody owns either

Status: accepted

## Context

The usual wiring for an engine-plus-token system is three transactions: deploy the token with the
deployer as `Ownable` owner, deploy the engine with the token address, transfer ownership to the
engine. Until the third transaction lands the deployer can mint. After it lands the token still
carries `transferOwnership` and `renounceOwnership`, which the engine can never call but every
reader has to reason about. And if the token also inherits `ERC20Burnable`, overriding
`burn(uint256)` with `onlyOwner` leaves `burnFrom` open to everyone.

Repaying debt in that setup costs the user an `approve` first, because the engine pulls the DSC
with `transferFrom` and then burns its own balance.

## Decision

- `DSCEngine`'s constructor deploys `DecentralizedStableCoin`. The token stores `msg.sender` of
  its own constructor as the immutable `ENGINE`. There is no `Ownable`.
- The token exposes exactly two privileged functions, `mint(to, amount)` and `burn(from, amount)`,
  both `onlyEngine`. It does not inherit `ERC20Burnable`.
- The engine only ever calls `burn(msg.sender, ...)`, so "burn from anyone" in the token is in
  practice "burn from whoever is repaying".
- The collateral list, the feeds and every parameter are constructor arguments or constants.
  There is no setter anywhere.

## Consequences

- Deployment is one transaction and there is no window in which someone other than the engine
  can mint.
- Supply can only change together with debt in the engine. `totalSupply == sum of debts` is a
  property of the code layout, and the invariant suite checks it.
- Repaying and liquidating need no allowance.
- The engine's initcode contains the token's, which makes it larger (about 15 kB, still well
  under the 49 kB initcode limit).
- Nothing can be fixed after deployment: a wrong feed address or a bug means a redeploy and a
  migration. That is the price of having no admin, and it is why the constructor validates as
  much as it can: zero addresses, duplicates, decimals, and an actual price read through every
  feed, which catches a retired feed and a token and feed passed in the wrong order.
- Holders cannot burn their own DSC outside the engine. Nothing in the protocol needs that.
