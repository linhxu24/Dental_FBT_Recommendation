-- MVP-owned physical tables: exactly four.
CREATE SCHEMA IF NOT EXISTS recommendation;

CREATE TABLE IF NOT EXISTS recommendation.product_associations (
    product_id text NOT NULL,
    related_product_id text NOT NULL,
    score numeric NOT NULL,
    confidence numeric NOT NULL,
    support_order_count integer NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT now(),
    run_id bigint,
    expires_at timestamptz,
    PRIMARY KEY (product_id, related_product_id),
    CHECK (product_id <> related_product_id),
    CHECK (confidence BETWEEN 0 AND 1),
    CHECK (support_order_count > 0)
);

CREATE TABLE IF NOT EXISTS recommendation.customer_recommendations (
    customer_id text NOT NULL,
    recommended_product_id text NOT NULL,
    reason_product_id text,
    recommendation_score numeric NOT NULL,
    association_score numeric,
    confidence numeric,
    support_order_count integer,
    recommendation_type text NOT NULL DEFAULT 'user_cf',
    recommendation_rank integer NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT now(),
    model_version text,
    run_id bigint,
    expires_at timestamptz,
    neighbor_support_count integer,
    eligibility_reason text,
    expected_next_purchase_at timestamptz,
    days_until_due numeric,
    average_quantity numeric,
    purchase_count integer,
    PRIMARY KEY (customer_id, recommended_product_id, recommendation_type),
    CHECK (customer_id <> ''),
    CHECK (recommendation_rank > 0)
);

CREATE TABLE IF NOT EXISTS recommendation.refresh_runs (
    refresh_run_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    started_at timestamptz NOT NULL DEFAULT now(),
    finished_at timestamptz,
    algorithm text NOT NULL DEFAULT 'fbt',
    model_version text,
    status text NOT NULL DEFAULT 'running',
    parameters jsonb NOT NULL DEFAULT '{}'::jsonb,
    metrics jsonb NOT NULL DEFAULT '{}'::jsonb,
    source_watermark timestamptz,
    error_message text,
    window_start timestamptz,
    window_end timestamptz,
    min_support integer,
    min_confidence numeric,
    top_n_per_customer integer,
    source_order_count bigint,
    association_count bigint,
    customer_reco_count bigint,
    CHECK (algorithm IN ('fbt', 'user_cf', 'multi_behaviour', 'top_seller', 'reorder')),
    CHECK (status IN ('running', 'succeeded', 'failed', 'rolled_back'))
);

CREATE TABLE IF NOT EXISTS recommendation.behaviour_item_similarities (
    product_id text NOT NULL,
    related_product_id text NOT NULL,
    similarity_score numeric NOT NULL,
    support_session_count integer NOT NULL,
    recommendation_rank integer NOT NULL,
    model_version text NOT NULL,
    run_id bigint NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL,
    PRIMARY KEY (product_id, related_product_id),
    CHECK (product_id <> related_product_id),
    CHECK (similarity_score > 0),
    CHECK (support_session_count > 0),
    CHECK (recommendation_rank > 0)
);

-- Idempotent upgrade from the previous three-table FBT schema.
ALTER TABLE recommendation.product_associations
    ADD COLUMN IF NOT EXISTS run_id bigint,
    ADD COLUMN IF NOT EXISTS expires_at timestamptz;
ALTER TABLE recommendation.customer_recommendations
    ALTER COLUMN reason_product_id DROP NOT NULL,
    ALTER COLUMN association_score DROP NOT NULL,
    ALTER COLUMN confidence DROP NOT NULL,
    ALTER COLUMN support_order_count DROP NOT NULL,
    ALTER COLUMN recommendation_type SET DEFAULT 'user_cf',
    ADD COLUMN IF NOT EXISTS model_version text,
    ADD COLUMN IF NOT EXISTS run_id bigint,
    ADD COLUMN IF NOT EXISTS expires_at timestamptz,
    ADD COLUMN IF NOT EXISTS neighbor_support_count integer,
    ADD COLUMN IF NOT EXISTS eligibility_reason text,
    ADD COLUMN IF NOT EXISTS expected_next_purchase_at timestamptz,
    ADD COLUMN IF NOT EXISTS days_until_due numeric,
    ADD COLUMN IF NOT EXISTS average_quantity numeric,
    ADD COLUMN IF NOT EXISTS purchase_count integer;

DO $$
DECLARE c record;
BEGIN
    FOR c IN
        SELECT conname FROM pg_constraint
        WHERE conrelid = 'recommendation.customer_recommendations'::regclass
          AND contype = 'c'
    LOOP
        EXECUTE format(
            'ALTER TABLE recommendation.customer_recommendations DROP CONSTRAINT %I',
            c.conname
        );
    END LOOP;
END $$;
UPDATE recommendation.customer_recommendations
SET recommendation_type = 'legacy_fbt'
WHERE recommendation_type NOT IN ('user_cf', 'reorder', 'legacy_fbt');

DO $$
DECLARE v_primary_key name;
BEGIN
    SELECT conname INTO v_primary_key
    FROM pg_constraint
    WHERE conrelid = 'recommendation.customer_recommendations'::regclass
      AND contype = 'p';
    IF v_primary_key IS NOT NULL THEN
        EXECUTE format(
            'ALTER TABLE recommendation.customer_recommendations DROP CONSTRAINT %I',
            v_primary_key
        );
    END IF;
    ALTER TABLE recommendation.customer_recommendations
        ADD PRIMARY KEY (customer_id, recommended_product_id, recommendation_type);
END $$;

ALTER TABLE recommendation.refresh_runs
    ADD COLUMN IF NOT EXISTS algorithm text DEFAULT 'fbt',
    ADD COLUMN IF NOT EXISTS model_version text,
    ADD COLUMN IF NOT EXISTS parameters jsonb DEFAULT '{}'::jsonb,
    ADD COLUMN IF NOT EXISTS metrics jsonb DEFAULT '{}'::jsonb,
    ADD COLUMN IF NOT EXISTS source_watermark timestamptz,
    ADD COLUMN IF NOT EXISTS error_message text;
ALTER TABLE recommendation.refresh_runs ALTER COLUMN finished_at DROP NOT NULL;
ALTER TABLE recommendation.refresh_runs ALTER COLUMN window_start DROP NOT NULL;
ALTER TABLE recommendation.refresh_runs ALTER COLUMN window_end DROP NOT NULL;
ALTER TABLE recommendation.refresh_runs ALTER COLUMN min_support DROP NOT NULL;
ALTER TABLE recommendation.refresh_runs ALTER COLUMN min_confidence DROP NOT NULL;
ALTER TABLE recommendation.refresh_runs ALTER COLUMN top_n_per_customer DROP NOT NULL;
ALTER TABLE recommendation.refresh_runs ALTER COLUMN source_order_count DROP NOT NULL;
ALTER TABLE recommendation.refresh_runs ALTER COLUMN association_count DROP NOT NULL;
ALTER TABLE recommendation.refresh_runs ALTER COLUMN customer_reco_count DROP NOT NULL;

DO $$
DECLARE c record;
BEGIN
    FOR c IN
        SELECT conname FROM pg_constraint
        WHERE conrelid = 'recommendation.refresh_runs'::regclass
          AND contype = 'c'
    LOOP
        EXECUTE format('ALTER TABLE recommendation.refresh_runs DROP CONSTRAINT %I', c.conname);
    END LOOP;
END $$;

ALTER TABLE recommendation.refresh_runs
    ALTER COLUMN started_at SET DEFAULT now(),
    ALTER COLUMN algorithm SET NOT NULL,
    ALTER COLUMN algorithm SET DEFAULT 'fbt',
    ALTER COLUMN parameters SET NOT NULL,
    ALTER COLUMN parameters SET DEFAULT '{}'::jsonb,
    ALTER COLUMN metrics SET NOT NULL,
    ALTER COLUMN metrics SET DEFAULT '{}'::jsonb,
    ALTER COLUMN status SET DEFAULT 'running';
UPDATE recommendation.refresh_runs SET algorithm = 'fbt' WHERE algorithm IS NULL;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'recommendation.customer_recommendations'::regclass
          AND conname = 'customer_recommendations_mvp_check'
    ) THEN
        ALTER TABLE recommendation.customer_recommendations
        ADD CONSTRAINT customer_recommendations_mvp_check CHECK (
            customer_id <> '' AND recommendation_rank > 0
            AND recommendation_type IN ('user_cf', 'reorder', 'legacy_fbt')
            AND (confidence IS NULL OR confidence BETWEEN 0 AND 1)
            AND (purchase_count IS NULL OR purchase_count >= 2)
            AND (average_quantity IS NULL OR average_quantity > 0)
        );
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'recommendation.refresh_runs'::regclass
          AND conname = 'refresh_runs_mvp_check'
    ) THEN
        ALTER TABLE recommendation.refresh_runs
        ADD CONSTRAINT refresh_runs_mvp_check CHECK (
            algorithm IN ('fbt', 'user_cf', 'multi_behaviour', 'top_seller', 'reorder')
            AND status IN ('running', 'succeeded', 'failed', 'rolled_back')
        );
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_fbt_serving
    ON recommendation.product_associations (product_id, score DESC, confidence DESC);
CREATE INDEX IF NOT EXISTS idx_user_cf_serving
    ON recommendation.customer_recommendations (customer_id, recommendation_rank);
CREATE INDEX IF NOT EXISTS idx_behaviour_similarity_serving
    ON recommendation.behaviour_item_similarities
    (product_id, recommendation_rank, similarity_score DESC);
CREATE INDEX IF NOT EXISTS idx_recommendation_runs_health
    ON recommendation.refresh_runs (algorithm, started_at DESC);

CREATE OR REPLACE FUNCTION recommendation.start_run(
    p_algorithm text,
    p_model_version text,
    p_parameters jsonb DEFAULT '{}'::jsonb,
    p_source_watermark timestamptz DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE v_run_id bigint;
BEGIN
    IF p_algorithm NOT IN ('fbt', 'user_cf', 'multi_behaviour', 'top_seller', 'reorder') THEN
        RAISE EXCEPTION 'Unsupported recommendation algorithm: %', p_algorithm;
    END IF;
    INSERT INTO recommendation.refresh_runs
        (algorithm, model_version, status, parameters, source_watermark)
    VALUES (p_algorithm, p_model_version, 'running', p_parameters, p_source_watermark)
    RETURNING refresh_run_id INTO v_run_id;
    RETURN v_run_id;
END;
$$;

CREATE OR REPLACE PROCEDURE recommendation.finish_run(
    p_run_id bigint,
    p_status text,
    p_metrics jsonb DEFAULT '{}'::jsonb,
    p_error_message text DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_status NOT IN ('succeeded', 'failed', 'rolled_back') THEN
        RAISE EXCEPTION 'Invalid terminal run status: %', p_status;
    END IF;
    UPDATE recommendation.refresh_runs
    SET status = p_status,
        finished_at = clock_timestamp(),
        metrics = COALESCE(p_metrics, '{}'::jsonb),
        error_message = p_error_message
    WHERE refresh_run_id = p_run_id AND status = 'running';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Run % is missing or already terminal', p_run_id;
    END IF;
END;
$$;
