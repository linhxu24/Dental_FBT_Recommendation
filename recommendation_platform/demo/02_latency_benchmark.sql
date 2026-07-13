\set ON_ERROR_STOP on
\pset pager off

-- Warm-cache database benchmark for recommendation lookups.
-- This measures PostgreSQL execution inside the current lab only. It excludes
-- network, backend serialization, authentication, cache, and UI rendering.
-- FBT uses the production serving function. User-CF and Multi use their indexed
-- artifact lookup because their synthetic product IDs are not mapped to the
-- current v_eligible_products / v_behaviour_events sources.

CREATE TEMP TABLE latency_samples (
    algorithm text NOT NULL,
    sample_no integer NOT NULL,
    elapsed_ms double precision NOT NULL,
    returned_rows integer NOT NULL
);

DO $benchmark$
DECLARE
    iterations constant integer := 2000;
    fbt_keys text[];
    cf_keys text[];
    multi_keys text[];
    started_at timestamptz;
    elapsed double precision;
    rows_found integer;
    i integer;
    key text;
BEGIN
    SELECT array_agg(product_id ORDER BY product_id)
      INTO fbt_keys
      FROM (
          SELECT product_id
          FROM recommendation.product_associations
          GROUP BY product_id
          HAVING COUNT(*) >= 5
      ) candidates;

    SELECT array_agg(customer_id ORDER BY customer_id)
      INTO cf_keys
      FROM (
          SELECT customer_id
          FROM recommendation.customer_recommendations
          WHERE recommendation_type = 'user_cf'
          GROUP BY customer_id
          HAVING COUNT(*) >= 5
      ) candidates;

    SELECT array_agg(product_id ORDER BY product_id)
      INTO multi_keys
      FROM (
          SELECT product_id
          FROM recommendation.behaviour_item_similarities
          GROUP BY product_id
          HAVING COUNT(*) >= 5
      ) candidates;

    IF coalesce(array_length(fbt_keys, 1), 0) = 0
       OR coalesce(array_length(cf_keys, 1), 0) = 0
       OR coalesce(array_length(multi_keys, 1), 0) = 0 THEN
        RAISE EXCEPTION 'Benchmark requires non-empty artifacts for all algorithms';
    END IF;

    -- Warm the relevant indexes and pages before collecting samples.
    PERFORM count(*) FROM recommendation.get_product_recommendations(fbt_keys[1], 5, 0.15);
    PERFORM count(*) FROM recommendation.customer_recommendations
     WHERE customer_id = cf_keys[1] AND recommendation_type = 'user_cf';
    PERFORM count(*) FROM recommendation.behaviour_item_similarities
     WHERE product_id = multi_keys[1];

    FOR i IN 1..iterations LOOP
        key := fbt_keys[1 + ((i * 37) % array_length(fbt_keys, 1))];
        started_at := clock_timestamp();
        SELECT count(*) INTO rows_found
        FROM recommendation.get_product_recommendations(key, 5, 0.15);
        elapsed := extract(epoch FROM clock_timestamp() - started_at) * 1000.0;
        INSERT INTO latency_samples VALUES ('fbt_sql_serving', i, elapsed, rows_found);

        key := cf_keys[1 + ((i * 41) % array_length(cf_keys, 1))];
        started_at := clock_timestamp();
        SELECT count(*) INTO rows_found
        FROM (
            SELECT recommended_product_id
            FROM recommendation.customer_recommendations
            WHERE customer_id = key
              AND recommendation_type = 'user_cf'
              AND (expires_at IS NULL OR expires_at > now())
            ORDER BY recommendation_rank
            LIMIT 5
        ) output;
        elapsed := extract(epoch FROM clock_timestamp() - started_at) * 1000.0;
        INSERT INTO latency_samples VALUES ('user_cf_artifact_lookup', i, elapsed, rows_found);

        key := multi_keys[1 + ((i * 43) % array_length(multi_keys, 1))];
        started_at := clock_timestamp();
        SELECT count(*) INTO rows_found
        FROM (
            SELECT related_product_id
            FROM recommendation.behaviour_item_similarities
            WHERE product_id = key
              AND (expires_at IS NULL OR expires_at > now())
            ORDER BY recommendation_rank
            LIMIT 5
        ) output;
        elapsed := extract(epoch FROM clock_timestamp() - started_at) * 1000.0;
        INSERT INTO latency_samples VALUES ('multi_similarity_lookup', i, elapsed, rows_found);
    END LOOP;
END
$benchmark$;

SELECT
    algorithm,
    count(*) AS samples,
    round(avg(returned_rows), 2) AS avg_rows,
    round(percentile_cont(0.50) WITHIN GROUP (ORDER BY elapsed_ms)::numeric, 4) AS p50_ms,
    round(percentile_cont(0.95) WITHIN GROUP (ORDER BY elapsed_ms)::numeric, 4) AS p95_ms,
    round(percentile_cont(0.99) WITHIN GROUP (ORDER BY elapsed_ms)::numeric, 4) AS p99_ms,
    round(max(elapsed_ms)::numeric, 4) AS max_ms
FROM latency_samples
GROUP BY algorithm
ORDER BY algorithm;

SELECT
    'warm-cache PostgreSQL execution only' AS measurement_scope,
    2000 AS samples_per_path,
    'User-CF/Multi are artifact lookups until catalog/event IDs are mapped' AS limitation;
