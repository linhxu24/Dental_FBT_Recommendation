\set ON_ERROR_STOP on
\set artifact 'personalized_cf/artifacts/mvp/customer_recommendations.csv'
\if :{?model_version}
\else
  \set model_version 'user-knn-mvp-manual'
\endif
\if :{?source_watermark}
\else
  \set source_watermark '1970-01-01T00:00:00Z'
\endif
\if :{?source_sha256}
\else
  \set source_sha256 'unknown'
\endif

BEGIN;
SELECT pg_advisory_xact_lock(hashtext('recommendation.publish_user_cf'));
CREATE TEMP TABLE tmp_user_cf_publish (
    customer_id text,
    recommended_product_id text,
    recommendation_score numeric,
    recommendation_rank integer,
    neighbor_support_count integer,
    eligibility_reason text,
    model_version text
) ON COMMIT DROP;
\copy tmp_user_cf_publish FROM 'personalized_cf/artifacts/mvp/customer_recommendations.csv' CSV HEADER

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM tmp_user_cf_publish) THEN
        RAISE EXCEPTION 'User-CF artifact is empty';
    END IF;
    IF EXISTS (
        SELECT 1 FROM tmp_user_cf_publish
        WHERE customer_id IS NULL OR recommended_product_id IS NULL
           OR recommendation_rank < 1 OR recommendation_score <= 0
    ) THEN
        RAISE EXCEPTION 'User-CF artifact contains invalid rows';
    END IF;
END $$;

SELECT recommendation.start_run(
    'user_cf', :'model_version',
    jsonb_build_object('artifact', :'artifact', 'source_sha256', :'source_sha256'),
    :'source_watermark'::timestamptz
) AS run_id \gset

INSERT INTO recommendation.customer_recommendations AS target (
    customer_id, recommended_product_id, reason_product_id,
    recommendation_score, association_score, confidence, support_order_count,
    recommendation_type, recommendation_rank, updated_at, model_version,
    run_id, expires_at, neighbor_support_count, eligibility_reason
)
SELECT customer_id, recommended_product_id, NULL,
       recommendation_score, NULL, NULL, NULL, 'user_cf', recommendation_rank,
       clock_timestamp(), model_version, :run_id, clock_timestamp() + interval '36 hours',
       neighbor_support_count, eligibility_reason
FROM tmp_user_cf_publish
ON CONFLICT (customer_id, recommended_product_id, recommendation_type) DO UPDATE SET
    recommendation_score = EXCLUDED.recommendation_score,
    recommendation_rank = EXCLUDED.recommendation_rank,
    updated_at = EXCLUDED.updated_at,
    model_version = EXCLUDED.model_version,
    run_id = EXCLUDED.run_id,
    expires_at = EXCLUDED.expires_at,
    neighbor_support_count = EXCLUDED.neighbor_support_count,
    eligibility_reason = EXCLUDED.eligibility_reason,
    recommendation_type = 'user_cf';
DELETE FROM recommendation.customer_recommendations
WHERE recommendation_type = 'user_cf'
  AND run_id IS DISTINCT FROM :run_id;
SELECT COUNT(*) AS recommendation_count,
       COUNT(DISTINCT customer_id) AS customer_count
FROM tmp_user_cf_publish \gset
CALL recommendation.finish_run(
    :run_id, 'succeeded',
    jsonb_build_object(
        'recommendation_count', :recommendation_count,
        'customer_count', :customer_count
    )
);
COMMIT;
