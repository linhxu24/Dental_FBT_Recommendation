-- ============================================================
-- 02_compute_function_dic.sql   [BẢN CHÍNH THỨC - v2]
-- NHIỆM VỤ:   Tính support/confidence/lift cho từng cặp sản phẩm
--             (Bước 2-3 đề bài), áp dụng nguyên lý downward closure
--             của DIC (Dynamic Itemset Counting, Brin et al. 1997) để
--             tỉa sản phẩm không đạt ngưỡng TRƯỚC khi self-join, tránh
--             tính toán lãng phí trên sản phẩm đuôi dài (long-tail).
-- INPUT:      Bảng orders, order_items; tham số p_start_date,
--             p_end_date, p_min_support.
-- OUTPUT:     Hàm calc_product_associations(...) trả về (product_id,
--             related_product_id, score, confidence, support_order_count)
--             — dùng chung cho cả eval (file 04) và production load (file 03).
-- PHỤ THUỘC:  Chạy sau 00 (đã hiểu dữ liệu), trước 03 và 04.
-- TRẠNG THÁI: active — bản DUY NHẤT nên dùng. Nếu 02_compute_function.sql
--             (v1) từng được chạy trước đó trên cùng DB, chạy lại file
--             này để ghi đè (CREATE OR REPLACE sẽ tự cập nhật hàm).
--
-- Giá trị support/confidence/lift trả về giống hệt bản v1 — 2-pass chỉ
-- thay đổi hiệu năng, không thay đổi kết quả/con số trong báo cáo.
-- ============================================================

-- Lấy đơn trong khoảng thời gian p_start_date đến p_end_date.
-- Loại đơn chỉ có 1 sản phẩm.
-- Tạo basket (order_id, product_id) duy nhất.
-- Đếm số đơn chứa từng sản phẩm.
-- Loại sản phẩm có support nhỏ hơn p_min_support.
-- Self-join basket để tạo cặp sản phẩm A -> B.
-- Loại cặp có support nhỏ hơn p_min_support.
-- Tính:support(A,B), confidence(A -> B), score = lift(A -> B)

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
    SELECT oi.order_id
    FROM orders o
    JOIN order_items oi ON oi.order_id = o.order_id
    WHERE o.created_at >= p_start_date AND o.created_at < p_end_date
    GROUP BY oi.order_id
    HAVING COUNT(DISTINCT oi.product_id) >= 2
),
basket_all AS (
    SELECT DISTINCT oi.order_id, oi.product_id
    FROM order_items oi
    JOIN scoped_orders so ON so.order_id = oi.order_id
),
total_orders AS (
    SELECT COUNT(DISTINCT order_id)::numeric AS n FROM basket_all
),

-- ===== PASS 1: đếm 1-itemset (support của từng sản phẩm đứng riêng) =====
item_1_count AS (
    SELECT b.product_id, COUNT(DISTINCT b.order_id) AS order_count
    FROM basket_all b
    GROUP BY b.product_id
),

-- Downward closure: support(A,B) <= support(A) và <= support(B).
-- Sản phẩm không đạt min_support khi đứng riêng thì KHÔNG cặp nào
-- chứa nó có thể đạt min_support -> loại khỏi vòng tính cặp ngay
-- từ đây, tương đương "dashed circle không bao giờ thành dashed box"
-- trong DIC.
large_1_itemsets AS (
    SELECT i.product_id, i.order_count
    FROM item_1_count i
    WHERE i.order_count >= p_min_support
),

-- Basket đã "tỉa": chỉ còn các dòng có sản phẩm đã confirmed "large"
-- ở Pass 1. Đây là basket dùng cho self-join ở Pass 2, nhỏ hơn hẳn
-- basket_all khi catalog có nhiều sản phẩm hiếm.
basket_pruned AS (
    SELECT b.order_id, b.product_id
    FROM basket_all b
    JOIN large_1_itemsets l ON l.product_id = b.product_id
),

-- ===== PASS 2: đếm 2-itemset (cặp), chỉ trong không gian đã tỉa =====
pair_counts AS (
    SELECT
        a.product_id         AS product_id,
        b.product_id         AS related_product_id,
        COUNT(DISTINCT a.order_id)::int AS support_order_count
    FROM basket_pruned a
    JOIN basket_pruned b
        ON a.order_id = b.order_id
       AND a.product_id <> b.product_id
    GROUP BY a.product_id, b.product_id
    HAVING COUNT(DISTINCT a.order_id) >= p_min_support   -- lọc ở cấp cặp
)
SELECT
    pc.product_id,
    pc.related_product_id,
    ROUND(
        (pc.support_order_count::numeric / l_a.order_count)
        / (l_b.order_count::numeric / t.n)
    , 4) AS score,
    ROUND(pc.support_order_count::numeric / l_a.order_count, 4) AS confidence,
    pc.support_order_count
FROM pair_counts pc
JOIN large_1_itemsets l_a ON l_a.product_id = pc.product_id
JOIN large_1_itemsets l_b ON l_b.product_id = pc.related_product_id
CROSS JOIN total_orders t;
END;
$$ LANGUAGE plpgsql;

-- ------------------------------------------------------------
-- Ghi chú khi viết vào báo cáo 1 trang (giải thích lựa chọn kỹ thuật):
--
-- "Nhóm áp dụng nguyên lý downward closure của thuật toán DIC (Dynamic
-- Itemset Counting - Brin et al., SIGMOD 1997): một itemset không đạt
-- ngưỡng support ở cấp 1 thì chắc chắn không itemset lớn hơn nào chứa
-- nó đạt ngưỡng được. Vì bài toán FBT chỉ cần itemset cấp 2 (cặp sản
-- phẩm), lợi ích chính của DIC được hiện thực hóa bằng 2 pass SQL:
-- Pass 1 xác định sản phẩm đạt ngưỡng đứng riêng, Pass 2 chỉ self-join
-- trong tập đã lọc đó. Nhóm không cài lại nguyên bản thuật toán
-- streaming tuần tự (đánh dấu dashed/solid theo từng lô M giao dịch)
-- vì bản gốc được thiết kế để giảm số lượt quét đĩa trên file giao
-- dịch phẳng (bối cảnh 1997); trên PostgreSQL hiện đại, phép GROUP BY/
-- JOIN có index đã tính tổng hợp chính xác trong một lượt, nên việc
-- mô phỏng lại vòng lặp tuần tự bằng PL/pgSQL sẽ chậm hơn, không
-- nhanh hơn, một câu truy vấn tập hợp (set-based) duy nhất."
-- ------------------------------------------------------------
