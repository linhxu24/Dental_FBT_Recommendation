\set ON_ERROR_STOP on
\set artifact 'multi_behaviour/artifacts/mvp/item_similarities.csv'
\if :{?model_version}
\else
  \set model_version 'weighted-behaviour-mvp-manual'
\endif
\if :{?source_watermark}
\else
  \set source_watermark '1970-01-01T00:00:00Z'
\endif
\if :{?source_sha256}
\else
  \set source_sha256 'unknown'
\endif
\if :{?weights_json}
\else
  \set weights_json '{"search_result_click":1,"product_click":2,"product_view":2,"add_to_wishlist":5,"add_to_cart":10,"begin_checkout":12,"purchase":14,"remove_from_cart":-5}'
\endif
\if :{?half_life_hours}
\else
  \set half_life_hours '24'
\endif

BEGIN;
SELECT pg_advisory_xact_lock(hashtext('recommendation.publish_multi_behaviour'));
CREATE TEMP TABLE tmp_behaviour_publish (
    product_id text,
    related_product_id text,
    similarity_score numeric,
    support_session_count integer,
    recommendation_rank integer,
    model_version text
) ON COMMIT DROP;
\copy tmp_behaviour_publish FROM 'multi_behaviour/artifacts/mvp/item_similarities.csv' CSV HEADER

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM tmp_behaviour_publish) THEN
        RAISE EXCEPTION 'Multi-behaviour artifact is empty';
    END IF;
    IF EXISTS (
        SELECT 1 FROM tmp_behaviour_publish
        WHERE product_id IS NULL OR related_product_id IS NULL
           OR product_id = related_product_id OR similarity_score <= 0
           OR support_session_count < 1 OR recommendation_rank < 1
    ) THEN
        RAISE EXCEPTION 'Multi-behaviour artifact contains invalid rows';
    END IF;
END $$;

SELECT recommendation.start_run(
    'multi_behaviour', :'model_version',
    jsonb_build_object(
        'artifact', :'artifact',
        'source_sha256', :'source_sha256',
        'weights', :'weights_json'::jsonb,
        'half_life_hours', :'half_life_hours'::numeric
    ),
    :'source_watermark'::timestamptz
) AS run_id \gset
INSERT INTO recommendation.behaviour_item_similarities AS target (
    product_id, related_product_id, similarity_score, support_session_count,
    recommendation_rank, model_version, run_id, updated_at, expires_at
)
SELECT product_id, related_product_id, similarity_score, support_session_count,
       recommendation_rank, model_version, :run_id, clock_timestamp(),
       clock_timestamp() + interval '36 hours'
FROM tmp_behaviour_publish
ON CONFLICT (product_id, related_product_id) DO UPDATE SET
    similarity_score = EXCLUDED.similarity_score,
    support_session_count = EXCLUDED.support_session_count,
    recommendation_rank = EXCLUDED.recommendation_rank,
    model_version = EXCLUDED.model_version,
    run_id = EXCLUDED.run_id,
    updated_at = EXCLUDED.updated_at,
    expires_at = EXCLUDED.expires_at;
DELETE FROM recommendation.behaviour_item_similarities WHERE run_id IS DISTINCT FROM :run_id;
SELECT COUNT(*) AS similarity_count FROM tmp_behaviour_publish \gset
CALL recommendation.finish_run(
    :run_id, 'succeeded',
    jsonb_build_object('similarity_count', :similarity_count)
);
COMMIT;
