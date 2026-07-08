-- ============================================================
-- 00_exploration.sql
-- NHIỆM VỤ:   Thăm dò dữ liệu (Bước 1 đề bài) — đo quy mô đơn hàng,
--             phân bố số sản phẩm/đơn, % đơn 1-sản-phẩm (vô dụng cho
--             FBT), top bán chạy (baseline), mốc cutoff train/test.
-- INPUT:      Bảng orders, order_items đã có dữ liệu thật.
-- OUTPUT:     Không tạo bảng/hàm mới — chỉ in số liệu để đọc bằng mắt
--             và chốt mốc cutoff dùng ở 04_evaluation_hitrate.sql.
-- PHỤ THUỘC:  Không có gì — chạy đầu tiên.
-- TRẠNG THÁI: active
--
-- Giả định tên bảng/cột (đổi lại cho khớp schema thật):
--   orders(order_id, clinic_id, created_at, ...)
--   order_items(order_id, product_id, quantity, ...)
-- ============================================================

-- Đếm tổng số đơn.
-- Đếm tổng số sản phẩm.
-- Đếm tổng số clinic.
-- Xem phân bố số sản phẩm trên mỗi đơn.
-- Tính tỷ lệ đơn chỉ có 1 sản phẩm.
-- Lấy top sản phẩm bán chạy.
-- Xác định khoảng thời gian dữ liệu và gợi ý cutoff train/test.

-- 1. Quy mô dữ liệu tổng quan
SELECT
    (SELECT COUNT(*) FROM orders)                          AS total_orders,
    (SELECT COUNT(DISTINCT product_id) FROM order_items)   AS total_products,
    (SELECT COUNT(DISTINCT clinic_id) FROM orders)         AS total_clinics;

-- 2. Phân bố số sản phẩm khác nhau trên mỗi đơn
--    (đơn càng nhiều sản phẩm khác nhau càng hữu ích cho FBT)
WITH lines_per_order AS (
    SELECT order_id, COUNT(DISTINCT product_id) AS n_products
    FROM order_items
    GROUP BY order_id
)
SELECT
    n_products,
    COUNT(*) AS num_orders,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct_of_all_orders
FROM lines_per_order
GROUP BY n_products
ORDER BY n_products;

-- 3. % đơn chỉ có 1 sản phẩm -> vô dụng cho FBT, cần biết tỷ lệ này
--    lớn thì dataset thật sự dùng để mine association sẽ nhỏ hơn total_orders nhiều
WITH lines_per_order AS (
    SELECT order_id, COUNT(DISTINCT product_id) AS n_products
    FROM order_items
    GROUP BY order_id
)
SELECT
    SUM(CASE WHEN n_products = 1 THEN 1 ELSE 0 END) AS single_item_orders,
    COUNT(*) AS total_orders,
    ROUND(
        100.0 * SUM(CASE WHEN n_products = 1 THEN 1 ELSE 0 END) / COUNT(*)
    , 2) AS pct_single_item_orders
FROM lines_per_order;

-- 4. Top sản phẩm bán chạy nhất theo số đơn -> dùng làm baseline "top bán chạy"
SELECT
    product_id,
    COUNT(DISTINCT order_id) AS order_count
FROM order_items
GROUP BY product_id
ORDER BY order_count DESC
LIMIT 20;

-- 5. Khoảng thời gian dữ liệu -> dùng để chọn mốc chia train/test
SELECT
    MIN(created_at) AS first_order_at,
    MAX(created_at) AS last_order_at,
    -- gợi ý mốc cutoff = mốc 80% thời gian (train 80%, test 20% gần nhất)
    TO_TIMESTAMP(
        PERCENTILE_CONT(0.8) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM created_at))
    ) AS suggested_cutoff_80pct
FROM orders;

