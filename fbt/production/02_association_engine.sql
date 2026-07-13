-- ============================================================
-- 02_association_engine.sql
-- NHIEM VU:   Tinh association A -> B tu source adapter bang SQL set-based.
-- INPUT:      recommendation.v_order_lines (da configure o file 00).
-- OUTPUT:     Function calc_product_associations(...).
-- PHU THUOC:  recommendation_platform/sql/00_source_contract.sql.
-- TRANG THAI: active
-- ============================================================

CREATE OR REPLACE FUNCTION recommendation.calc_product_associations(
    p_start_date  timestamptz,
    p_end_date    timestamptz,
    p_min_support integer
)
RETURNS TABLE (
    product_id          text,
    related_product_id  text,
    score               numeric,
    confidence          numeric,
    support_order_count integer
)
LANGUAGE sql
STABLE
AS $$
    WITH scoped_orders AS (
        SELECT ol.order_id
        FROM recommendation.v_order_lines ol
        WHERE ol.is_completed
          AND ol.quantity > 0
          AND ol.ordered_at >= p_start_date
          AND ol.ordered_at < p_end_date
          AND ol.order_id IS NOT NULL
          AND ol.product_id IS NOT NULL
        GROUP BY ol.order_id
        HAVING COUNT(DISTINCT ol.product_id) >= 2
    ),
    basket_all AS (
        SELECT DISTINCT ol.order_id, ol.product_id
        FROM recommendation.v_order_lines ol
        JOIN scoped_orders so ON so.order_id = ol.order_id
        WHERE ol.is_completed
          AND ol.quantity > 0
          AND ol.product_id IS NOT NULL
    ),
    total_orders AS (
        SELECT COUNT(DISTINCT order_id)::numeric AS n
        FROM basket_all
    ),
    item_counts AS (
        SELECT product_id, COUNT(DISTINCT order_id)::integer AS order_count
        FROM basket_all
        GROUP BY product_id
    ),
    large_items AS (
        SELECT product_id, order_count
        FROM item_counts
        WHERE order_count >= p_min_support
    ),
    basket_pruned AS (
        SELECT b.order_id, b.product_id
        FROM basket_all b
        JOIN large_items li ON li.product_id = b.product_id
    ),
    pair_counts AS (
        SELECT
            a.product_id,
            b.product_id AS related_product_id,
            COUNT(DISTINCT a.order_id)::integer AS support_order_count
        FROM basket_pruned a
        JOIN basket_pruned b
          ON b.order_id = a.order_id
         AND b.product_id <> a.product_id
        GROUP BY a.product_id, b.product_id
        HAVING COUNT(DISTINCT a.order_id) >= p_min_support
    )
    SELECT
        pc.product_id,
        pc.related_product_id,
        ROUND(
            (pc.support_order_count::numeric / source_item.order_count)
            / (target_item.order_count::numeric / total_orders.n),
            4
        ) AS score,
        ROUND(
            pc.support_order_count::numeric / source_item.order_count,
            4
        ) AS confidence,
        pc.support_order_count
    FROM pair_counts pc
    JOIN large_items source_item ON source_item.product_id = pc.product_id
    JOIN large_items target_item ON target_item.product_id = pc.related_product_id
    CROSS JOIN total_orders
    WHERE total_orders.n > 0;
$$;
