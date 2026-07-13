CREATE OR REPLACE PROCEDURE recommendation.refresh_fbt_mvp(
    p_window_months integer DEFAULT 18,
    p_min_support integer DEFAULT 5,
    p_min_confidence numeric DEFAULT 0.15,
    p_expiry interval DEFAULT interval '36 hours'
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_run_id bigint;
    v_start timestamptz;
    v_end timestamptz;
    v_count bigint;
BEGIN
    IF p_window_months < 1 OR p_min_support < 1
       OR p_min_confidence NOT BETWEEN 0 AND 1 OR p_expiry <= interval '0' THEN
        RAISE EXCEPTION 'Invalid FBT refresh parameters';
    END IF;
    IF NOT pg_try_advisory_xact_lock(hashtext('recommendation.refresh_fbt_mvp')) THEN
        RAISE EXCEPTION 'FBT refresh is already running';
    END IF;

    SELECT MIN(ordered_at), MAX(ordered_at) + interval '1 microsecond'
      INTO v_start, v_end
    FROM recommendation.v_order_lines
    WHERE is_completed AND quantity > 0;
    IF v_end IS NULL THEN
        RAISE EXCEPTION 'No completed order data available';
    END IF;
    v_start := GREATEST(v_start, v_end - make_interval(months => p_window_months));
    v_run_id := recommendation.start_run(
        'fbt',
        'fbt-sql-v1',
        jsonb_build_object(
            'window_months', p_window_months,
            'min_support', p_min_support,
            'min_confidence', p_min_confidence
        ),
        v_end
    );

    CREATE TEMP TABLE tmp_fbt_publish ON COMMIT DROP AS
    SELECT a.*
    FROM recommendation.calc_product_associations(v_start, v_end, p_min_support) a
    JOIN recommendation.v_eligible_products p ON p.product_id = a.related_product_id
    WHERE a.confidence >= p_min_confidence;

    SELECT COUNT(*) INTO v_count FROM tmp_fbt_publish;
    IF v_count = 0 THEN
        RAISE EXCEPTION 'FBT publish stopped because candidate set is empty';
    END IF;

    INSERT INTO recommendation.product_associations AS target
        (product_id, related_product_id, score, confidence,
         support_order_count, updated_at, run_id, expires_at)
    SELECT product_id, related_product_id, score, confidence,
           support_order_count, clock_timestamp(), v_run_id,
           clock_timestamp() + p_expiry
    FROM tmp_fbt_publish
    ON CONFLICT (product_id, related_product_id) DO UPDATE SET
        score = EXCLUDED.score,
        confidence = EXCLUDED.confidence,
        support_order_count = EXCLUDED.support_order_count,
        updated_at = EXCLUDED.updated_at,
        run_id = EXCLUDED.run_id,
        expires_at = EXCLUDED.expires_at;

    DELETE FROM recommendation.product_associations p
    WHERE p.run_id IS DISTINCT FROM v_run_id;

    UPDATE recommendation.refresh_runs
    SET window_start = v_start,
        window_end = v_end,
        min_support = p_min_support,
        min_confidence = p_min_confidence,
        association_count = v_count
    WHERE refresh_run_id = v_run_id;
    CALL recommendation.finish_run(
        v_run_id,
        'succeeded',
        jsonb_build_object('association_count', v_count)
    );
END;
$$;
