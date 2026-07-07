-- ============================================================
-- 02_compute_function.sql   [PHIÊN BẢN CŨ - v1, ĐÃ THAY THẾ]
-- NHIỆM VỤ:   Tính support/confidence/lift bằng self-join trực tiếp,
--             KHÔNG lọc theo downward closure trước khi self-join.
-- INPUT:      Bảng orders, order_items; tham số p_start_date,
--             p_end_date, p_min_support.
-- OUTPUT:     Hàm calc_product_associations(...) — bản v1.
-- PHỤ THUỘC:  -
-- TRẠNG THÁI: DEPRECATED. Đã được thay thế bởi 02_compute_function_dic.sql
--             (v2, áp dụng nguyên lý downward closure của DIC). Chỉ giữ
--             file này lại để đối chiếu/so sánh hiệu năng trong báo cáo
--             (vd: đo thời gian chạy v1 vs v2 trên cùng dữ liệu để minh
--             họa lợi ích của việc tỉa bớt sản phẩm trước khi self-join).
--             KHÔNG chạy file này SAU 02_compute_function_dic.sql — cùng
--             tên hàm, file chạy sau cùng sẽ ghi đè file chạy trước
--             (CREATE OR REPLACE), dễ gây nhầm lẫn "đang chạy bản nào".
--
-- Tham số:
--   p_start_date / p_end_date : khung thời gian đơn hàng dùng để tính
--   p_min_support             : ngưỡng support tối thiểu (mặc định 5)
-- ============================================================

CREATE OR REPLACE FUNCTION calc_product_associations(
    p_start_date  TIMESTAMPTZ,
    p_end_date    TIMESTAMPTZ,
    p_min_support INT DEFAULT 5
)
RETURNS TABLE (
    product_id           INT,
    related_product_id   INT,
    score                NUMERIC,   -- lift
    confidence           NUMERIC,
    support_order_count  INT
) AS $$
BEGIN
RETURN QUERY
WITH scoped_orders AS (
    -- chỉ lấy đơn trong khung thời gian, và có >=2 sản phẩm khác nhau
    -- (đơn 1 sản phẩm vô dụng cho FBT, lọc sớm để self-join ở dưới nhẹ hơn)
    SELECT oi.order_id
    FROM orders o
    JOIN order_items oi ON oi.order_id = o.order_id
    WHERE o.created_at >= p_start_date AND o.created_at < p_end_date
    GROUP BY oi.order_id
    HAVING COUNT(DISTINCT oi.product_id) >= 2
),
basket AS (
    SELECT DISTINCT oi.order_id, oi.product_id
    FROM order_items oi
    JOIN scoped_orders so ON so.order_id = oi.order_id
),
total_orders AS (
    SELECT COUNT(DISTINCT order_id)::numeric AS n FROM basket
),
product_order_count AS (
    -- số đơn có chứa product_id này -> dùng làm mẫu số cho confidence và P(B)
    SELECT product_id, COUNT(DISTINCT order_id) AS order_count
    FROM basket
    GROUP BY product_id
),
pair_counts AS (
    -- self-join theo order_id để lấy từng cặp (A,B) cùng xuất hiện
    -- a.product_id <> b.product_id -> kết quả có hướng: (A,B) và (B,A) là 2 dòng khác nhau
    SELECT
        a.product_id         AS product_id,
        b.product_id         AS related_product_id,
        COUNT(DISTINCT a.order_id) AS support_order_count
    FROM basket a
    JOIN basket b
        ON a.order_id = b.order_id
       AND a.product_id <> b.product_id
    GROUP BY a.product_id, b.product_id
    HAVING COUNT(DISTINCT a.order_id) >= p_min_support   -- lọc nhiễu mẫu nhỏ
)
SELECT
    pc.product_id,
    pc.related_product_id,
    -- lift(A->B) = confidence(A->B) / P(B)
    --            = [support(A,B)/orders_with_A] / [orders_with_B/N]
    ROUND(
        (pc.support_order_count::numeric / poc_a.order_count)
        / (poc_b.order_count::numeric / t.n)
    , 4) AS score,
    ROUND(pc.support_order_count::numeric / poc_a.order_count, 4) AS confidence,
    pc.support_order_count
FROM pair_counts pc
JOIN product_order_count poc_a ON poc_a.product_id = pc.product_id
JOIN product_order_count poc_b ON poc_b.product_id = pc.related_product_id
CROSS JOIN total_orders t;
END;
$$ LANGUAGE plpgsql;

-- Ví dụ gọi thử: tính trên toàn bộ lịch sử, ngưỡng support = 5
-- SELECT * FROM calc_product_associations(
--     (SELECT MIN(created_at) FROM orders), now(), 5
-- )
-- ORDER BY score DESC
-- LIMIT 20;
