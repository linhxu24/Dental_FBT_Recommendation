-- ============================================================
-- 04_evaluation_hitrate.sql
-- NHIỆM VỤ:   Đánh giá offline BẮT BUỘC (Bước 6 đề bài) — đo hit-rate@5
--             của model so với baseline top-bán-chạy bằng leave-one-out
--             trên tập test (đơn sau mốc cutoff).
-- INPUT:      Hàm calc_product_associations(...) (file 02); bảng orders,
--             order_items; mốc cutoff (điền tay hoặc truyền từ runner).
-- OUTPUT:     Bảng tạm product_associations_train, baseline_top5,
--             evaluation_min_support_results (CHỈ dùng để eval, KHÔNG phải
--             bảng production); mỗi cặp ngưỡng min_support/min_confidence
--             trả về 1 dòng kết quả.
-- PHỤ THUỘC:  Chạy sau 00 (biết mốc cutoff) và 02. Chạy TRƯỚC 03 — ngưỡng
--             dùng ở 03/runner phải lấy từ kết quả sweep ở đây.
-- TRẠNG THÁI: active — đây là bước quyết định "đạt hay chưa đạt" theo
--             tiêu chí nghiệm thu (model_hit_rate_at_5 phải > baseline).
--
-- Cải thiện hiện tại:
-- 1. Leave-one-out công bằng hơn: với mỗi đơn test có >=2 sản phẩm,
--    lần lượt giấu TỪNG sản phẩm, không còn chỉ giấu product_id nhỏ nhất.
-- 2. Ranking top-5 dùng ranking_score =
--    score * confidence * LN(support_order_count + 1), thay vì chỉ dùng lift.
-- 3. Sweep thêm min_confidence bên cạnh min_support.
--
-- CHỈNH LẠI: mốc cutoff bên dưới ('2026-04-01') theo dữ liệu thật của
-- bạn -- dùng kết quả suggested_cutoff_80pct từ 00_exploration.sql.
-- ============================================================

\if :{?cutoff}
\else
\set cutoff '''2026-04-01'''
\endif

-- Bước A: tính association CHỈ trên train (tránh leak thông tin tương lai).
-- Vì min_support thấp nhất theo đề bài là 5, chỉ cần tính association
-- một lần ở min_support=5 rồi derive các ngưỡng cao hơn bằng filter.
DROP TABLE IF EXISTS product_associations_train;
CREATE TABLE product_associations_train AS
WITH threshold_grid(min_support, min_confidence) AS (
    VALUES
        (5,  0.05::numeric), (5,  0.10::numeric), (5,  0.15::numeric), (5,  0.20::numeric),
        (10, 0.05::numeric), (10, 0.10::numeric), (10, 0.15::numeric), (10, 0.20::numeric),
        (15, 0.05::numeric), (15, 0.10::numeric), (15, 0.15::numeric), (15, 0.20::numeric),
        (20, 0.05::numeric), (20, 0.10::numeric), (20, 0.15::numeric), (20, 0.20::numeric),
        (30, 0.05::numeric), (30, 0.10::numeric), (30, 0.15::numeric), (30, 0.20::numeric)
),
base_associations AS (
    SELECT *
    FROM calc_product_associations(
        (SELECT MIN(created_at) FROM orders),
        :cutoff::timestamptz,
        5
    )
)
SELECT
    tg.min_support,
    tg.min_confidence,
    pa.product_id,
    pa.related_product_id,
    pa.score,
    pa.confidence,
    pa.support_order_count,
    ROUND(
        (pa.score * pa.confidence * LN(pa.support_order_count + 1))::numeric,
        4
    ) AS ranking_score
FROM threshold_grid tg
JOIN base_associations pa
    ON pa.support_order_count >= tg.min_support
   AND pa.confidence >= tg.min_confidence;
CREATE INDEX ON product_associations_train
    (min_support, min_confidence, product_id, ranking_score DESC);

-- Bước B: baseline top-5 bán chạy, cũng tính trên train (fair comparison)
DROP TABLE IF EXISTS baseline_top5;
CREATE TABLE baseline_top5 AS
SELECT oi.product_id, COUNT(DISTINCT oi.order_id) AS order_count
FROM order_items oi
JOIN orders o ON o.order_id = oi.order_id
WHERE o.created_at < :cutoff::timestamptz
GROUP BY oi.product_id
ORDER BY order_count DESC
LIMIT 5;

-- Bước C: chạy test trên đơn sau cutoff cho từng cặp ngưỡng.
-- Mỗi dòng trong evaluation_samples là một bài test item-level:
-- giấu 1 product trong đơn, dùng các product còn lại để recommend.
DROP TABLE IF EXISTS evaluation_min_support_results;
CREATE TABLE evaluation_min_support_results AS
WITH threshold_grid(min_support, min_confidence) AS (
    VALUES
        (5,  0.05::numeric), (5,  0.10::numeric), (5,  0.15::numeric), (5,  0.20::numeric),
        (10, 0.05::numeric), (10, 0.10::numeric), (10, 0.15::numeric), (10, 0.20::numeric),
        (15, 0.05::numeric), (15, 0.10::numeric), (15, 0.15::numeric), (15, 0.20::numeric),
        (20, 0.05::numeric), (20, 0.10::numeric), (20, 0.15::numeric), (20, 0.20::numeric),
        (30, 0.05::numeric), (30, 0.10::numeric), (30, 0.15::numeric), (30, 0.20::numeric)
),
test_orders AS (
    SELECT order_id FROM orders WHERE created_at >= :cutoff::timestamptz
),
test_basket AS (
    SELECT DISTINCT oi.order_id, oi.product_id
    FROM order_items oi
    JOIN test_orders t ON t.order_id = oi.order_id
),
basket_size AS (
    SELECT order_id, COUNT(*) AS n
    FROM test_basket
    GROUP BY order_id
    HAVING COUNT(*) >= 2
),
evaluation_samples AS (
    SELECT
        tb.order_id,
        tb.product_id AS hidden_product
    FROM test_basket tb
    JOIN basket_size bs ON bs.order_id = tb.order_id
),
seen_items AS (
    SELECT
        es.order_id,
        es.hidden_product,
        tb.product_id AS seen_product
    FROM evaluation_samples es
    JOIN test_basket tb
        ON tb.order_id = es.order_id
       AND tb.product_id <> es.hidden_product
),
model_candidates AS (
    SELECT
        tg.min_support,
        tg.min_confidence,
        si.order_id,
        si.hidden_product,
        pa.related_product_id,
        MAX(pa.ranking_score) AS best_ranking_score,
        MAX(pa.score) AS best_score,
        MAX(pa.confidence) AS best_confidence,
        MAX(pa.support_order_count) AS best_support_order_count
    FROM threshold_grid tg
    JOIN seen_items si ON TRUE
    JOIN product_associations_train pa
        ON pa.min_support = tg.min_support
       AND pa.min_confidence = tg.min_confidence
       AND pa.product_id = si.seen_product
    WHERE NOT EXISTS (
        SELECT 1
        FROM seen_items si2
        WHERE si2.order_id = si.order_id
          AND si2.hidden_product = si.hidden_product
          AND si2.seen_product = pa.related_product_id
    )
    GROUP BY
        tg.min_support,
        tg.min_confidence,
        si.order_id,
        si.hidden_product,
        pa.related_product_id
),
model_top5 AS (
    SELECT
        min_support,
        min_confidence,
        order_id,
        hidden_product,
        related_product_id,
        ROW_NUMBER() OVER (
            PARTITION BY min_support, min_confidence, order_id, hidden_product
            ORDER BY best_ranking_score DESC, best_score DESC,
                     best_confidence DESC, best_support_order_count DESC,
                     related_product_id
        ) AS rk
    FROM model_candidates
),
model_hit AS (
    SELECT
        tg.min_support,
        tg.min_confidence,
        es.order_id,
        es.hidden_product,
        MAX(CASE WHEN mt.related_product_id = es.hidden_product
                 THEN 1 ELSE 0 END) AS hit,
        MAX(CASE WHEN mt.related_product_id IS NOT NULL
                 THEN 1 ELSE 0 END) AS has_recommendation
    FROM threshold_grid tg
    CROSS JOIN evaluation_samples es
    LEFT JOIN model_top5 mt
        ON mt.min_support = tg.min_support
       AND mt.min_confidence = tg.min_confidence
       AND mt.order_id = es.order_id
       AND mt.hidden_product = es.hidden_product
       AND mt.rk <= 5
    GROUP BY tg.min_support, tg.min_confidence, es.order_id, es.hidden_product
),
baseline_hit AS (
    SELECT
        es.order_id,
        es.hidden_product,
        CASE WHEN es.hidden_product IN (SELECT product_id FROM baseline_top5)
             THEN 1 ELSE 0 END AS hit
    FROM evaluation_samples es
),
baseline_summary AS (
    SELECT ROUND(AVG(hit)::numeric, 4) AS baseline_hit_rate_at_5
    FROM baseline_hit
),
association_stats AS (
    SELECT
        tg.min_support,
        tg.min_confidence,
        COUNT(pa.related_product_id) AS association_count,
        COUNT(DISTINCT pa.product_id) AS seed_product_count,
        COUNT(DISTINCT pa.related_product_id) AS recommended_product_count
    FROM threshold_grid tg
    LEFT JOIN product_associations_train pa
        ON pa.min_support = tg.min_support
       AND pa.min_confidence = tg.min_confidence
    GROUP BY tg.min_support, tg.min_confidence
)
SELECT
    tg.min_support,
    tg.min_confidence,
    ROUND(AVG(mh.hit)::numeric, 4) AS model_hit_rate_at_5,
    bs.baseline_hit_rate_at_5,
    ROUND(AVG(mh.hit)::numeric - bs.baseline_hit_rate_at_5, 4) AS delta_vs_baseline,
    ROUND(AVG(mh.has_recommendation)::numeric, 4) AS model_coverage_at_5,
    COUNT(*) AS n_test_samples,
    ast.association_count,
    ast.seed_product_count,
    ast.recommended_product_count
FROM threshold_grid tg
LEFT JOIN model_hit mh
    ON mh.min_support = tg.min_support
   AND mh.min_confidence = tg.min_confidence
CROSS JOIN baseline_summary bs
JOIN association_stats ast
    ON ast.min_support = tg.min_support
   AND ast.min_confidence = tg.min_confidence
GROUP BY
    tg.min_support,
    tg.min_confidence,
    bs.baseline_hit_rate_at_5,
    ast.association_count,
    ast.seed_product_count,
    ast.recommended_product_count
ORDER BY tg.min_support, tg.min_confidence;

SELECT *
FROM evaluation_min_support_results
ORDER BY min_support, min_confidence;

-- Gợi ý chọn ngưỡng:
--   1) Chỉ xét các dòng có model_hit_rate_at_5 > baseline_hit_rate_at_5.
--   2) Ưu tiên hit-rate@5 cao; nếu các ngưỡng gần nhau, chọn ngưỡng có
--      model_coverage_at_5 tốt hơn.
--   3) Nếu hit-rate và coverage tương đương, chọn min_support cao hơn
--      rồi min_confidence cao hơn để giảm nhiễu và giảm chi phí refresh.
--   4) Dùng min_support/min_confidence đã chọn cho production/demo load.
--
-- Nếu mọi dòng đều có model_hit_rate_at_5 <= baseline_hit_rate_at_5:
--   -> chưa nên claim production đạt yêu cầu; có thể dùng demo mode để
--      xem output business, nhưng cần ghi rõ model chưa thắng baseline.
