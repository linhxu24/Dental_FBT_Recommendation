\set ON_ERROR_STOP on

\i recommendation_platform/sql/00_source_contract.sql

CALL recommendation.configure_order_source(
    'public.order_lines'::regclass,
    'order_id', 'product_id', 'customer_id', 'quantity', 'price', 'created_date'
);
CALL recommendation.configure_product_source(
    'public.product_catalog'::regclass,
    'product_id', 'product_name', 'image_url'
);

\i top_seller/sql/01_top_seller.sql

SELECT * FROM recommendation.get_top_sellers(10);
