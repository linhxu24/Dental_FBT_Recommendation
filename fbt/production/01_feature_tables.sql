-- ============================================================
-- 01_feature_tables.sql
-- NHIEM VU:   Tao toi da ba bang vat ly cua feature recommendation.
-- INPUT:      recommendation_platform/sql/00_source_contract.sql.
-- OUTPUT:     product_associations, customer_recommendations, refresh_runs.
-- PHU THUOC:  recommendation_platform/sql/00_source_contract.sql.
-- TRANG THAI: active
-- ============================================================

CREATE TABLE IF NOT EXISTS recommendation.product_associations (
    product_id           text NOT NULL,
    related_product_id   text NOT NULL,
    score                numeric NOT NULL,
    confidence           numeric NOT NULL,
    support_order_count  integer NOT NULL,
    updated_at           timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (product_id, related_product_id),
    CHECK (product_id <> related_product_id),
    CHECK (confidence >= 0 AND confidence <= 1),
    CHECK (support_order_count > 0)
);

CREATE INDEX IF NOT EXISTS idx_recommendation_associations_lookup
    ON recommendation.product_associations
    (product_id, score DESC, confidence DESC, support_order_count DESC);

CREATE TABLE IF NOT EXISTS recommendation.customer_recommendations (
    customer_id              text NOT NULL,
    recommended_product_id   text NOT NULL,
    reason_product_id        text NOT NULL,
    recommendation_score     numeric NOT NULL,
    association_score        numeric NOT NULL,
    confidence               numeric NOT NULL,
    support_order_count      integer NOT NULL,
    recommendation_type      text NOT NULL,
    recommendation_rank      integer NOT NULL,
    updated_at               timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (customer_id, recommended_product_id),
    CHECK (customer_id <> ''),
    CHECK (recommendation_rank > 0),
    CHECK (recommendation_type IN ('new_cross_sell', 'increase_low_purchase')),
    CHECK (confidence >= 0 AND confidence <= 1)
);

CREATE INDEX IF NOT EXISTS idx_recommendation_customer_lookup
    ON recommendation.customer_recommendations
    (customer_id, recommendation_rank);

-- Chi ghi nhan cac lan refresh thanh cong. Loi SQL duoc scheduler/DB log
-- va transaction rollback giu nguyen output cu, tranh ghi nhan false success.
CREATE TABLE IF NOT EXISTS recommendation.refresh_runs (
    refresh_run_id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    started_at           timestamptz NOT NULL,
    finished_at          timestamptz NOT NULL,
    window_start         timestamptz NOT NULL,
    window_end           timestamptz NOT NULL,
    min_support          integer NOT NULL,
    min_confidence       numeric NOT NULL,
    top_n_per_customer   integer NOT NULL,
    source_order_count   bigint NOT NULL,
    association_count    bigint NOT NULL,
    customer_reco_count  bigint NOT NULL,
    status               text NOT NULL DEFAULT 'succeeded',
    CHECK (status = 'succeeded'),
    CHECK (min_support > 0),
    CHECK (min_confidence >= 0 AND min_confidence <= 1),
    CHECK (top_n_per_customer > 0)
);

CREATE INDEX IF NOT EXISTS idx_recommendation_refresh_runs_latest
    ON recommendation.refresh_runs (finished_at DESC);
