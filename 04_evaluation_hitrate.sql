-- ============================================================
-- 04_evaluation_hitrate.sql
-- NHIỆM VỤ:   Đánh giá offline BẮT BUỘC (Bước 6 đề bài) — đo hit-rate@5
--             của model so với baseline top-bán-chạy bằng leave-one-out
--             trên tập test (đơn sau mốc cutoff).
-- INPUT:      Hàm calc_product_associations(...) (file 02); bảng orders,
--             order_items; mốc cutoff (điền tay — xem ghi chú CHỈNH LẠI
--             bên dưới).
-- OUTPUT:     Bảng tạm product_associations_train, baseline_top5,
--             evaluation_min_support_results (CHỈ dùng để eval, KHÔNG phải
--             bảng production); mỗi ngưỡng min_support trả về 1 dòng kết quả.
-- PHỤ THUỘC:  Chạy sau 00 (biết mốc cutoff) và 02. Chạy TRƯỚC 03 — ngưỡng
--             p_min_support dùng ở 03 phải lấy từ kết quả sweep ở đây.
-- TRẠNG THÁI: active — đây là bước quyết định "đạt hay chưa đạt" theo
--             tiêu chí nghiệm thu (model_hit_rate_at_5 phải > baseline).
--
-- Cách làm: chia đơn theo mốc thời gian (train = cũ, test = mới). Với
-- mỗi đơn test có >=2 sản phẩm, giấu đi 1 sản phẩm, xem gợi ý từ các
-- sản phẩm còn lại có "đoán trúng" sản phẩm bị giấu không.
--
-- CHỈNH LẠI: mốc cutoff bên dưới ('2026-04-01') theo dữ liệu thật của
-- bạn -- dùng kết quả suggested_cutoff_80pct từ 00_exploration.sql.
-- ============================================================

\set cutoff '''2026-04-01'''

-- Bước A: tính association CHỈ trên train (tránh leak thông tin tương lai)
--         cho nhiều ngưỡng min_support để chọn ngưỡng có hit-rate@5 tốt nhất.
--         Vì 5 là ngưỡng thấp nhất theo đề bài, chỉ cần tính 1 lần ở min_support=5;
--         các ngưỡng cao hơn là tập con theo support_order_count.
DROP TABLE IF EXISTS product_associations_train;
CREATE TABLE product_associations_train AS
WITH min_support_grid(min_support) AS (
    VALUES (5), (10), (15), (20), (30)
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
    msg.min_support,
    pa.product_id,
    pa.related_product_id,
    pa.score,
    pa.confidence,
    pa.support_order_count
FROM min_support_grid msg
JOIN base_associations pa
    ON pa.support_order_count >= msg.min_support;
CREATE INDEX ON product_associations_train (min_support, product_id, score DESC);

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

-- Bước C: chạy test trên đơn sau cutoff cho từng ngưỡng min_support
DROP TABLE IF EXISTS evaluation_min_support_results;
CREATE TABLE evaluation_min_support_results AS
WITH min_support_grid(min_support) AS (
    VALUES (5), (10), (15), (20), (30)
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
    HAVING COUNT(*) >= 2   -- chỉ test được nếu đơn có >=2 sản phẩm
),
-- giấu đi 1 sản phẩm 1 cách xác định (deterministic, để kết quả tái lặp được)
ranked AS (
    SELECT tb.order_id, tb.product_id,
           ROW_NUMBER() OVER (PARTITION BY tb.order_id ORDER BY tb.product_id) AS rn
    FROM test_basket tb
    JOIN basket_size bs ON bs.order_id = tb.order_id
),
held_out AS (
    SELECT order_id, product_id AS hidden_product
    FROM ranked WHERE rn = 1
),
seen_items AS (
    SELECT order_id, product_id AS seen_product
    FROM ranked WHERE rn > 1
),
-- gợi ý model: gộp top liên kết của từng sản phẩm còn thấy được, rank lại theo score
model_candidates AS (
    SELECT
        msg.min_support,
        si.order_id,
        pa.related_product_id,
        MAX(pa.score) AS best_score,
        MAX(pa.confidence) AS best_confidence,
        MAX(pa.support_order_count) AS best_support_order_count
    FROM min_support_grid msg
    JOIN seen_items si ON TRUE
    JOIN product_associations_train pa
        ON pa.min_support = msg.min_support
       AND pa.product_id = si.seen_product
    WHERE NOT EXISTS (
        SELECT 1 FROM seen_items si2
        WHERE si2.order_id = si.order_id AND si2.seen_product = pa.related_product_id
    )
    GROUP BY msg.min_support, si.order_id, pa.related_product_id
),
model_top5 AS (
    SELECT
        min_support,
        order_id,
        related_product_id,
        ROW_NUMBER() OVER (
            PARTITION BY min_support, order_id
            ORDER BY best_score DESC, best_confidence DESC,
                     best_support_order_count DESC, related_product_id
        ) AS rk
    FROM model_candidates
),
model_hit AS (
    SELECT
        msg.min_support,
        h.order_id,
        MAX(CASE WHEN mt.related_product_id = h.hidden_product
                 THEN 1 ELSE 0 END) AS hit,
        MAX(CASE WHEN mt.related_product_id IS NOT NULL
                 THEN 1 ELSE 0 END) AS has_recommendation
    FROM min_support_grid msg
    CROSS JOIN held_out h
    LEFT JOIN model_top5 mt
        ON mt.min_support = msg.min_support
       AND mt.order_id = h.order_id
       AND mt.rk <= 5
    GROUP BY msg.min_support, h.order_id
),
baseline_hit AS (
    SELECT h.order_id,
           CASE WHEN h.hidden_product IN (SELECT product_id FROM baseline_top5)
                THEN 1 ELSE 0 END AS hit
    FROM held_out h
),
baseline_summary AS (
    SELECT ROUND(AVG(hit)::numeric, 4) AS baseline_hit_rate_at_5
    FROM baseline_hit
),
association_stats AS (
    SELECT
        msg.min_support,
        COUNT(pa.related_product_id) AS association_count,
        COUNT(DISTINCT pa.product_id) AS seed_product_count,
        COUNT(DISTINCT pa.related_product_id) AS recommended_product_count
    FROM min_support_grid msg
    LEFT JOIN product_associations_train pa
        ON pa.min_support = msg.min_support
    GROUP BY msg.min_support
)
SELECT
    msg.min_support,
    ROUND(AVG(mh.hit)::numeric, 4) AS model_hit_rate_at_5,
    bs.baseline_hit_rate_at_5,
    ROUND(AVG(mh.hit)::numeric - bs.baseline_hit_rate_at_5, 4) AS delta_vs_baseline,
    ROUND(AVG(mh.has_recommendation)::numeric, 4) AS model_coverage_at_5,
    COUNT(mh.order_id) AS n_test_samples,
    ast.association_count,
    ast.seed_product_count,
    ast.recommended_product_count
FROM min_support_grid msg
LEFT JOIN model_hit mh ON mh.min_support = msg.min_support
CROSS JOIN baseline_summary bs
JOIN association_stats ast ON ast.min_support = msg.min_support
GROUP BY
    msg.min_support,
    bs.baseline_hit_rate_at_5,
    ast.association_count,
    ast.seed_product_count,
    ast.recommended_product_count
ORDER BY msg.min_support;

SELECT *
FROM evaluation_min_support_results
ORDER BY min_support;

-- Gợi ý chọn ngưỡng:
--   1) Chỉ xét các dòng có model_hit_rate_at_5 > baseline_hit_rate_at_5.
--   2) Ưu tiên hit-rate@5 cao; nếu các ngưỡng gần nhau, chọn ngưỡng có
--      model_coverage_at_5 tốt hơn.
--   3) Nếu hit-rate và coverage tương đương, chọn ngưỡng cao hơn để giảm
--      nhiễu và giảm chi phí refresh production.
--   4) Dùng min_support đã chọn cho 03_production_load_and_refresh.sql.
--
-- Nếu mọi dòng đều có model_hit_rate_at_5 <= baseline_hit_rate_at_5:
--   -> cân nhắc mở rộng train window / điều chỉnh cutoff / xem lại dữ liệu
--      long-tail, chưa nên tiến sang production load.
