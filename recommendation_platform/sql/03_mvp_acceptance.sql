CREATE OR REPLACE FUNCTION recommendation.validate_mvp_state()
RETURNS TABLE (check_name text, passed boolean, details text)
LANGUAGE sql
STABLE
AS $$
    SELECT 'physical_table_count_max_4', COUNT(*) <= 4,
           format('%s recommendation-owned tables', COUNT(*))
    FROM information_schema.tables
    WHERE table_schema = 'recommendation' AND table_type = 'BASE TABLE'
    UNION ALL
    SELECT 'fbt_no_invalid_rows', NOT EXISTS (
        SELECT 1 FROM recommendation.product_associations
        WHERE product_id = related_product_id OR confidence NOT BETWEEN 0 AND 1
           OR support_order_count < 1
    ), 'self-pair/confidence/support integrity'
    UNION ALL
    SELECT 'user_cf_rank_valid', NOT EXISTS (
        SELECT 1 FROM recommendation.customer_recommendations
        WHERE recommendation_type = 'user_cf'
          AND (recommendation_rank < 1 OR recommendation_score <= 0)
    ), 'positive score and rank'
    UNION ALL
    SELECT 'multi_similarity_valid', NOT EXISTS (
        SELECT 1 FROM recommendation.behaviour_item_similarities
        WHERE product_id = related_product_id OR similarity_score <= 0
           OR support_session_count < 1
    ), 'self-pair/similarity/support integrity'
    UNION ALL
    SELECT 'reorder_rank_and_timing_valid', NOT EXISTS (
        SELECT 1 FROM recommendation.customer_recommendations
        WHERE recommendation_type = 'reorder'
          AND (recommendation_rank < 1 OR recommendation_score <= 0
               OR purchase_count < 2 OR average_quantity <= 0
               OR expected_next_purchase_at IS NULL)
    ), 'positive rank/score, repeat history and expected date'
    UNION ALL
    SELECT 'top_seller_rank_valid', NOT EXISTS (
        SELECT 1 FROM recommendation.v_top_selling_products
        WHERE sales_rank < 1 OR order_count < 1 OR total_quantity <= 0
    ), 'completed positive-quantity sales only';
$$;
