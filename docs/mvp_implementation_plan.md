# Recommendation Modules - POC to MVP Plan

## Architecture decision

The application owns independent UI slots and endpoints for Top Seller, FBT,
User-CF, Weighted Multi-behaviour and Reorder. Algorithms do not fallback to
or silently change one another's scores. Shared source adapters live in
`recommendation_platform/`.

## Current implementation status

| Module | Current level | Evidence | MVP gate |
|---|---|---|---|
| Platform | MVP foundation implemented | Four-table migration, adapters, serving, health and runner | Company permissions/source mapping |
| Top Seller | Technical serving path implemented | Live eligible-product view/function, installed idempotently | Window/category policy, latency and online KPI |
| FBT | MVP technical path implemented | Rolling 4/4 pass at support 5; atomic refresh | Company domain review and A/B test |
| User-CF | MVP technical path implemented | Synthetic temporal pass; quality-gated atomic publisher | Company data replay and online test |
| Multi-behaviour | MVP technical path implemented | Synthetic temporal gate, versioned publisher and SQL session serving | Real event mapping and online test |
| Reorder | Guarded technical publish path | 397 histories; MAE 10.89 days; atomic shared-table publisher | Business horizon approval, longer data and conversion test |

## Phase 1 - Data approval

1. Approve UI slots, endpoint ownership and KPIs per module.
2. Supply schema/data dictionary and anonymized samples.
3. Confirm order statuses, returns, product availability and timezone.
4. Approve behaviour event taxonomy, retention and privacy.
5. Approve reorder reminder horizon and early/late error cost.

## Phase 2 - Offline quality

1. Freeze global temporal train/test windows.
2. Establish per-module baselines and metrics.
3. Tune only on train/validation; report final test once.
4. Require domain review and seen/inactive/stock exclusion tests.
5. Do not weaken gates to promote a module.

## Phase 3 - MVP integration

Only a module that passes Phase 2 receives:

- Versioned migration and serving schema/cache.
- Atomic publish with rollback and source watermark.
- Independent endpoint and UI slot.
- Scheduler with retry, timeout, alert and freshness checks.
- Model/rule version, parameter and metric traceability.
- Exposure/click/cart/purchase logging.

## Phase 4 - Controlled rollout

1. Shadow output without customer exposure.
2. Internal/domain review.
3. Small A/B cohort with module-specific KPI.
4. Capacity and P95 latency test.
5. Gradual rollout with rollback criteria.

## Non-negotiable boundaries

- FBT is purchase-only and has no behaviour/view boost.
- Cart FBT returns one independent recommendation group per seed product.
- User-CF excludes previously purchased products; Reorder includes only them.
- Multi-behaviour is weighted-only for the current POC.
- Top Seller is never labeled personalized.
- New-product advertising and multi-device identity stitching are out of scope.
