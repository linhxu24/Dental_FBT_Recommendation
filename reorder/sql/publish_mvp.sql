\set ON_ERROR_STOP on
\set artifact 'reorder/artifacts/mvp/reorder_candidates.csv'
\if :{?model_version}
\else
  \set model_version 'reorder-rule-mvp-manual'
\endif
\if :{?source_watermark}
\else
  \set source_watermark '1970-01-01T00:00:00Z'
\endif
\if :{?source_sha256}
\else
  \set source_sha256 'unknown'
\endif
\if :{?horizon_days}
\else
  \set horizon_days '30'
\endif
\if :{?business_approved}
\else
  \set business_approved '0'
\endif

\if :business_approved
\else
  \echo 'Reorder publish blocked: business approval is required'
  \quit 3
\endif

BEGIN;
SELECT pg_advisory_xact_lock(hashtext('recommendation.publish_reorder'));
CREATE TEMP TABLE tmp_reorder_publish (
    customer_id text,
    product_id text,
    purchase_count integer,
    average_quantity numeric,
    median_interval_days numeric,
    interval_cv numeric,
    last_purchase_at timestamptz,
    expected_next_purchase_at timestamptz,
    days_until_due numeric,
    reorder_score numeric,
    reorder_rank integer,
    model_version text
) ON COMMIT DROP;
\copy tmp_reorder_publish FROM 'reorder/artifacts/mvp/reorder_candidates.csv' CSV HEADER

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM tmp_reorder_publish) THEN
        RAISE EXCEPTION 'Reorder artifact is empty';
    END IF;
    IF EXISTS (
        SELECT 1 FROM tmp_reorder_publish
        WHERE customer_id IS NULL OR product_id IS NULL
           OR purchase_count < 2 OR average_quantity <= 0
           OR expected_next_purchase_at IS NULL
           OR reorder_score <= 0 OR reorder_rank < 1
    ) THEN
        RAISE EXCEPTION 'Reorder artifact contains invalid rows';
    END IF;
END $$;

SELECT recommendation.start_run(
    'reorder', :'model_version',
    jsonb_build_object(
        'artifact', :'artifact',
        'source_sha256', :'source_sha256',
        'horizon_days', :'horizon_days'::integer,
        'business_approved', true
    ),
    :'source_watermark'::timestamptz
) AS run_id \gset

INSERT INTO recommendation.customer_recommendations AS target (
    customer_id, recommended_product_id, recommendation_score,
    recommendation_type, recommendation_rank, updated_at, model_version,
    run_id, expires_at, expected_next_purchase_at, days_until_due,
    average_quantity, purchase_count, eligibility_reason
)
SELECT customer_id, product_id, reorder_score, 'reorder', reorder_rank,
       clock_timestamp(), model_version, :run_id,
       clock_timestamp() + interval '36 hours', expected_next_purchase_at,
       days_until_due, average_quantity, purchase_count,
       'repeat_purchase_due'
FROM tmp_reorder_publish
ON CONFLICT (customer_id, recommended_product_id, recommendation_type) DO UPDATE SET
    recommendation_score = EXCLUDED.recommendation_score,
    recommendation_rank = EXCLUDED.recommendation_rank,
    updated_at = EXCLUDED.updated_at,
    model_version = EXCLUDED.model_version,
    run_id = EXCLUDED.run_id,
    expires_at = EXCLUDED.expires_at,
    expected_next_purchase_at = EXCLUDED.expected_next_purchase_at,
    days_until_due = EXCLUDED.days_until_due,
    average_quantity = EXCLUDED.average_quantity,
    purchase_count = EXCLUDED.purchase_count,
    eligibility_reason = EXCLUDED.eligibility_reason;

DELETE FROM recommendation.customer_recommendations
WHERE recommendation_type = 'reorder'
  AND run_id IS DISTINCT FROM :run_id;

SELECT COUNT(*) AS recommendation_count,
       COUNT(DISTINCT customer_id) AS customer_count
FROM tmp_reorder_publish \gset
CALL recommendation.finish_run(
    :run_id, 'succeeded',
    jsonb_build_object(
        'recommendation_count', :recommendation_count,
        'customer_count', :customer_count
    )
);
COMMIT;
