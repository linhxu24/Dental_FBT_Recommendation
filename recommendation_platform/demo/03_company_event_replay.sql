\set ON_ERROR_STOP on
\pset pager off

-- Required psql variables:
--   events_csv       absolute path to normalized_events.csv
--   similarities_csv absolute path to item_similarities.csv
--
-- The replay changes the source view and active similarity rows only inside a
-- transaction. ROLLBACK restores the previous state and leaves no raw table.

BEGIN;

CREATE TABLE recommendation.__company_event_replay_test (
    event_id text,
    customer_id text,
    session_id text,
    product_id text,
    event_type text,
    event_at timestamptz,
    source_page text,
    device text,
    product_variant_id text
);
COPY recommendation.__company_event_replay_test
FROM :'events_csv' WITH (FORMAT csv, HEADER true);

CREATE OR REPLACE VIEW recommendation.v_behaviour_events AS
SELECT event_id, customer_id, session_id, product_id, event_type, event_at,
       source_page
FROM recommendation.__company_event_replay_test;

CREATE TEMP TABLE tmp_multi_replay (
    product_id text,
    related_product_id text,
    similarity_score numeric,
    support_session_count integer,
    recommendation_rank integer,
    model_version text
) ON COMMIT DROP;
COPY tmp_multi_replay
FROM :'similarities_csv' WITH (FORMAT csv, HEADER true);

SELECT recommendation.start_run(
    'multi_behaviour',
    (SELECT model_version FROM tmp_multi_replay LIMIT 1),
    jsonb_build_object(
        'test_mode', 'transactional_company_event_replay',
        'weights', jsonb_build_object(
            'search_result_click', 1, 'product_click', 2, 'product_view', 3,
            'add_to_wishlist', 5, 'add_to_cart', 8, 'begin_checkout', 10,
            'purchase', 12, 'remove_from_cart', -5
        ),
        'half_life_hours', 6
    ),
    (SELECT MAX(event_at) FROM recommendation.v_behaviour_events)
) AS replay_run_id \gset

DELETE FROM recommendation.behaviour_item_similarities;
INSERT INTO recommendation.behaviour_item_similarities (
    product_id, related_product_id, similarity_score, support_session_count,
    recommendation_rank, model_version, run_id, updated_at, expires_at
)
SELECT product_id, related_product_id, similarity_score, support_session_count,
       recommendation_rank, model_version, :replay_run_id, clock_timestamp(),
       clock_timestamp() + interval '1 hour'
FROM tmp_multi_replay;

CREATE TEMP TABLE tmp_replay_candidate_sessions AS
WITH bounds AS (
    SELECT session_id, MAX(event_at) AS reference_at
    FROM recommendation.v_behaviour_events
    GROUP BY session_id
), candidate_sessions AS (
    SELECT e.session_id, COUNT(*) AS candidate_edges
    FROM recommendation.v_behaviour_events e
    JOIN bounds b ON b.session_id = e.session_id
    JOIN recommendation.behaviour_item_similarities s
      ON s.product_id = e.product_id
    JOIN recommendation.v_eligible_products p
      ON p.product_id = s.related_product_id
    WHERE e.event_at >= b.reference_at - interval '30 minutes'
      AND e.event_type <> 'purchase'
    GROUP BY e.session_id
)
SELECT session_id, candidate_edges
FROM candidate_sessions;

SELECT session_id AS replay_session_id
FROM tmp_replay_candidate_sessions
ORDER BY candidate_edges DESC, session_id
LIMIT 1
\gset

\echo 'Company event replay profile'
SELECT
    (SELECT COUNT(*) FROM recommendation.v_behaviour_events) AS event_rows,
    (SELECT COUNT(DISTINCT session_id) FROM recommendation.v_behaviour_events) AS sessions,
    (SELECT COUNT(*) FROM tmp_multi_replay) AS similarity_rows,
    :'replay_session_id' AS selected_session;

\echo 'Company event replay SQL Top 5'
SELECT *
FROM recommendation.get_session_recommendations(:'replay_session_id', 5);

\echo 'Company event replay serving assertion'
SELECT
    COUNT(*) AS returned_rows,
    COUNT(*) BETWEEN 1 AND 5 AS passed
FROM recommendation.get_session_recommendations(:'replay_session_id', 5);

CREATE TEMP TABLE tmp_replay_latency (
    sample_no integer,
    elapsed_ms numeric,
    returned_rows integer
) ON COMMIT DROP;

DO $benchmark$
DECLARE
    session_keys text[];
    selected_session text;
    started_at timestamptz;
    elapsed numeric;
    rows_found integer;
    sample_no integer;
BEGIN
    SELECT ARRAY_AGG(session_id ORDER BY candidate_edges DESC, session_id)
      INTO session_keys
    FROM (
        SELECT session_id, candidate_edges
        FROM tmp_replay_candidate_sessions
        ORDER BY candidate_edges DESC, session_id
        LIMIT 200
    ) samples;
    IF COALESCE(array_length(session_keys, 1), 0) = 0 THEN
        RAISE EXCEPTION 'No replay session is eligible for latency benchmark';
    END IF;

    FOR sample_no IN 1..500 LOOP
        selected_session := session_keys[
            1 + ((sample_no * 37) % array_length(session_keys, 1))
        ];
        started_at := clock_timestamp();
        SELECT COUNT(*) INTO rows_found
        FROM recommendation.get_session_recommendations(selected_session, 5);
        elapsed := EXTRACT(EPOCH FROM (clock_timestamp() - started_at)) * 1000;
        INSERT INTO tmp_replay_latency VALUES (sample_no, elapsed, rows_found);
    END LOOP;
END
$benchmark$;

\echo 'Company event replay SQL latency (500 warm-cache samples)'
SELECT
    ROUND(percentile_cont(0.50) WITHIN GROUP (ORDER BY elapsed_ms)::numeric, 4)
        AS p50_ms,
    ROUND(percentile_cont(0.95) WITHIN GROUP (ORDER BY elapsed_ms)::numeric, 4)
        AS p95_ms,
    ROUND(percentile_cont(0.99) WITHIN GROUP (ORDER BY elapsed_ms)::numeric, 4)
        AS p99_ms,
    ROUND(MAX(elapsed_ms), 4) AS max_ms,
    ROUND(AVG(returned_rows), 2) AS avg_rows
FROM tmp_replay_latency;

ROLLBACK;

\echo 'Rollback verification'
SELECT
    to_regclass('recommendation.__company_event_replay_test') IS NULL
        AS replay_table_removed,
    (SELECT COUNT(*) FROM recommendation.v_behaviour_events) AS restored_event_rows,
    (SELECT COUNT(*) FROM recommendation.behaviour_item_similarities)
        AS restored_similarity_rows;
