# Recommendation Backend Contract

Backend wraps database functions; clients never query serving tables directly.
Each slot remains independent and returns algorithm/model/rank metadata for
exposure logging.

## Top Seller

`GET /recommendations/top-sellers?limit=10`

Calls `recommendation.get_top_sellers`. This is discovery, never label it
"For you". It is the fallback for slots with insufficient personal/session
evidence, not a silent replacement inside another algorithm response.

## FBT

`GET /recommendations/fbt?productId={id}&limit=5`

For carts, return one group per seed product. Include algorithm `fbt`, run
version and generated recommendation ID in exposure logs.

## User-CF

`GET /recommendations/personalized?customerId={id}&limit=20`

An empty result means insufficient profile evidence or no unseen candidate.
User-CF excludes previously purchased products. Metadata includes
`neighborSupportCount` and `eligibilityReason`.

## Multi-behaviour

`GET /recommendations/session?sessionId={id}&limit=5`

Application persists session events before requesting. Serving uses recent
context and excludes products already present. Purchase is a training outcome,
not an online intent input.

## Reorder

`GET /recommendations/reorder?customerId={id}&limit=5`

Returns only previously purchased products near their expected repurchase
date. Response includes `expectedNextPurchaseAt`, `daysUntilDue`,
`averageQuantity`, `purchaseCount` and rule version. Empty output is valid.
This slot must remain visually distinct from User-CF discovery.

## Routing policy

| Customer state | Slot/engine |
|---|---|
| No history and no session intent | Top Seller |
| Session behaviour exists | Multi-behaviour |
| Purchase history exists | User-CF discovery |
| Previously purchased item is due | Reorder |
| Product selected/cart/checkout | FBT per seed product |

The router selects a slot; it does not merge raw scores from different engines.

## Shared filters and logging

`v_eligible_products` enforces active/inventory/tenant/business policy. Every
response logs exposure with recommendation ID, algorithm, model/rule version,
product, rank, customer/session, experiment and timestamp. API authorization,
rate limit and tenant isolation remain application responsibilities.
