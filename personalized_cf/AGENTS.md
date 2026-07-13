# Personalized User-CF

## Role

Personalized discovery of products a customer has not purchased, based on
similar users. It never falls back to FBT; application slots are independent.

## Files

- `src/personalized_cf/data.py`: CSV contract and strict global temporal split.
- `model.py`: sparse exact cosine User-KNN.
- `evaluation.py`: Hit-rate/Recall/NDCG/coverage versus popularity.
- `pipeline.py`: parameter sweep and research artifact generation.
- `scripts/build_mvp_artifact.py`: quality-gated serving artifact.
- `sql/publish_mvp.sql`: atomic PostgreSQL publisher.
- `tests/`: leakage and seen-item exclusion tests.

## Current status

MVP publishing path is implemented. Synthetic temporal quality gate passes;
the smaller original transaction snapshot remains historical `not_passed`
evidence and must not be presented as company production quality.

Serving eligibility requires at least two unique products and enough valid
neighbors. Order count controls confidence labels; a one-order rich basket can
qualify as `single_order_rich_profile`.

## MVP upgrades

- Obtain a longer transaction window and rerun the frozen benchmark.
- Add implicit ALS/BPR challenger while retaining User-KNN as explainable baseline.
- Define minimum-history eligibility and empty-result UI behavior.
- Add model/data versioning, atomic publish and offline-to-online parity tests.
- Review recommendations with business/domain users.
- Pass offline quality gate and then run controlled online A/B test.
