-- ============================================================
-- run_lab_demo.sql
-- NHIEM VU:   Kiem thu module production tren data lab hien co.
-- INPUT:      public.order_lines, public.product_catalog tu data_ingestion.sql.
-- OUTPUT:     Ba bang trong schema recommendation va output doc duoc.
-- PHU THUOC:  Da chay data_ingestion.sql mot lan trong database lab.
-- TRANG THAI: demo only - KHONG chay mapping public.* nay o production.
-- ============================================================

\set ON_ERROR_STOP on

\i recommendation_platform/sql/install_mvp.sql

CALL recommendation.configure_order_source(
    'public.order_lines'::regclass,
    'order_id',
    'product_id',
    'customer_id',
    'quantity',
    'price',
    'created_date'
);

CALL recommendation.configure_product_source(
    'public.product_catalog'::regclass,
    'product_id',
    'product_name',
    'image_url'
);

\i top_seller/sql/01_top_seller.sql

CALL recommendation.refresh_fbt_mvp(18, 5, 0.15, interval '36 hours');

SELECT * FROM recommendation.v_mvp_health WHERE algorithm = 'fbt';

SELECT *
FROM recommendation.v_top_selling_products
ORDER BY sales_rank
LIMIT 10;

SELECT *
FROM recommendation.v_product_association_details
ORDER BY association_ranking_score DESC, product_id, related_product_id
LIMIT 10;

-- Cutoff 80% duoc lay tu source thay vi hard-code ngay theo snapshot cu.
SELECT percentile_disc(0.80) WITHIN GROUP (ORDER BY ordered_at) AS evaluation_cutoff
FROM recommendation.v_order_lines
WHERE is_completed
  AND quantity > 0
\gset

SELECT *
FROM recommendation.evaluate_thresholds(:'evaluation_cutoff'::timestamptz)
ORDER BY min_support, min_confidence;

SELECT * FROM recommendation.validate_mvp_state();
