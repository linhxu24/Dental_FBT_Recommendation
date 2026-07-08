-- ============================================================
-- data_ingestion.sql
-- NHIỆM VỤ:   Nạp CSV thật (bảng phẳng, 1 dòng = 1 order line) vào
--             Postgres, chuẩn hóa thành fact table (order_lines) +
--             dimension table (product_dim), và tạo 2 view adapter
--             (orders, order_items) để pipeline cũ chạy được KHÔNG
--             CẦN sửa gì.
-- INPUT:      File CSV cột: order_id, product_id, product_variant_id,
--             product_name, product_variant_name, product_unit,
--             image_url, quantity, price, customer_id, ship_to_name,
--             created_date.
-- OUTPUT:     Bảng order_lines, product_dim, product_catalog;
--             view orders, order_items.
-- PHỤ THUỘC:  KHÔNG có — đây là bước ĐẦU TIÊN, chạy trước cả
--             00_exploration.sql. Không đánh số theo dãy 00-08 vì đây
--             là bước setup dữ liệu, không phải bước tính toán/mô hình.
-- TRẠNG THÁI: active
--
-- QUYẾT ĐỊNH ĐÃ CHỐT (xác nhận bởi chủ dự án):
-- 1. Association/cross-sell tính ở cấp product_id (gộp biến thể), không
--    phải product_variant_id. Nếu sau này cần đổi sang variant-level,
--    chỉ cần sửa view order_items ở BƯỚC 6, phần còn lại không đổi.
-- 2. customer_id = clinic_id (1 customer_id = 1 phòng khám). Đã map
--    thẳng trong view orders ở BƯỚC 6, không còn là giả định cần xác minh.
-- 3. created_date có format ISO kèm microsecond + offset timezone (vd:
--    '2026-05-06 10:07:23.650448+07') — cast ::timestamptz ở BƯỚC 4
--    hoạt động trực tiếp, không cần to_timestamp() với pattern tùy chỉnh.
--    Khi query để đọc số liệu bằng mắt, chạy trước:
--      SET timezone = 'Asia/Ho_Chi_Minh';
--    để hiển thị đúng giờ Việt Nam (không ảnh hưởng logic tính toán,
--    vì timestamptz luôn so sánh chính xác theo UTC nội bộ).
-- ============================================================


-- ============================================================
-- BƯỚC 1: Staging table — giữ nguyên text, chưa ép kiểu
-- ============================================================
DROP TABLE IF EXISTS staging_order_lines;
CREATE TABLE staging_order_lines (
    order_id              text,
    product_id             text,
    product_variant_id     text,
    product_name           text,
    product_variant_name   text,
    product_unit           text,
    image_url              text,
    quantity                text,
    price                    text,
    customer_id             text,
    ship_to_name             text,
    created_date             text
);

-- Nạp CSV. \copy chạy phía client (psql) nên path là trên máy bạn đang
-- chạy psql, không phải trên server Postgres. Nếu dùng công cụ khác
-- (pgAdmin, DBeaver...), dùng chức năng "Import CSV" tương đương thay
-- cho lệnh này.
\copy staging_order_lines FROM '/Users/linh_xu/Work/Lab/Recommendation/lab/data/data_2026.csv' WITH (FORMAT csv, HEADER true);

-- Xem thử vài dòng để biết ĐỊNH DẠNG THẬT của từng cột trước khi ép
-- kiểu ở Bước 3 (ID có phải số nguyên thuần không, hay có prefix như
-- "ORD-00123"? created_date theo format nào?)
SELECT * FROM staging_order_lines LIMIT 5;


-- ============================================================
-- BƯỚC 2: Kiểm tra chất lượng dữ liệu TRƯỚC khi ép kiểu
-- ============================================================

-- 2a. Gom quality checks vào 1 bảng tạm để vừa đọc được bằng mắt,
-- vừa chặn script nếu dữ liệu không đủ an toàn để ép kiểu.
DROP TABLE IF EXISTS ingestion_quality_checks;
CREATE TEMP TABLE ingestion_quality_checks AS
SELECT 'empty_file' AS check_name, COUNT(*) AS bad_rows
FROM staging_order_lines
HAVING COUNT(*) = 0
UNION ALL
SELECT 'order_id_not_integer', COUNT(*)
FROM staging_order_lines
WHERE NULLIF(TRIM(order_id), '') IS NULL OR TRIM(order_id) !~ '^[0-9]+$'
UNION ALL
SELECT 'product_id_not_integer', COUNT(*)
FROM staging_order_lines
WHERE NULLIF(TRIM(product_id), '') IS NULL OR TRIM(product_id) !~ '^[0-9]+$'
UNION ALL
SELECT 'product_variant_id_not_integer', COUNT(*)
FROM staging_order_lines
WHERE NULLIF(TRIM(product_variant_id), '') IS NULL OR TRIM(product_variant_id) !~ '^[0-9]+$'
UNION ALL
SELECT 'customer_id_not_integer', COUNT(*)
FROM staging_order_lines
WHERE NULLIF(TRIM(customer_id), '') IS NULL OR TRIM(customer_id) !~ '^[0-9]+$'
UNION ALL
SELECT 'quantity_not_numeric', COUNT(*)
FROM staging_order_lines
WHERE NULLIF(TRIM(quantity), '') IS NULL OR TRIM(quantity) !~ '^-?[0-9]+(\.[0-9]+)?$'
UNION ALL
SELECT 'price_not_numeric', COUNT(*)
FROM staging_order_lines
WHERE NULLIF(TRIM(price), '') IS NULL OR TRIM(price) !~ '^[0-9]+(\.[0-9]+)?$'
UNION ALL
SELECT 'created_date_not_iso_timestamptz', COUNT(*)
FROM staging_order_lines
WHERE NULLIF(TRIM(created_date), '') IS NULL
   OR TRIM(created_date) !~ '^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}(\.\d+)?[+-]\d{2}$'
UNION ALL
SELECT 'order_id_has_multiple_customers', COUNT(*)
FROM (
    SELECT order_id
    FROM staging_order_lines
    WHERE NULLIF(TRIM(order_id), '') IS NOT NULL
      AND NULLIF(TRIM(customer_id), '') IS NOT NULL
    GROUP BY order_id
    HAVING COUNT(DISTINCT customer_id) > 1
) s
UNION ALL
SELECT 'negative_price', COUNT(*)
FROM staging_order_lines
WHERE TRIM(price) ~ '^-?[0-9]+(\.[0-9]+)?$'
  AND TRIM(price)::numeric < 0;

SELECT * FROM ingestion_quality_checks ORDER BY check_name;

DO $$
DECLARE
    v_bad_rows bigint;
BEGIN
    SELECT COALESCE(SUM(bad_rows), 0)
    INTO v_bad_rows
    FROM ingestion_quality_checks;

    IF v_bad_rows > 0 THEN
        RAISE EXCEPTION
            'data_ingestion.sql dừng lại: có % lỗi quality check. Xem bảng tạm ingestion_quality_checks và dữ liệu staging_order_lines.',
            v_bad_rows;
    END IF;
END $$;

-- 2b. Dòng quantity <= 0 không dùng cho FBT. Các dòng này không làm
-- script fail vì có thể là hoàn/hủy/điều chỉnh, nhưng sẽ bị loại khỏi
-- order_lines ở Bước 4.
SELECT COUNT(*) AS non_positive_quantity_rows
FROM staging_order_lines
WHERE quantity::numeric <= 0;

-- 2c. Nếu cùng 1 order_id có nhiều created_date khác nhau, vẫn gom được
-- bằng MAX(created_date), nhưng cần biết để đối chiếu nguồn export.
SELECT
    COUNT(*) AS orders_with_multiple_created_dates
FROM (
    SELECT order_id
    FROM staging_order_lines
    GROUP BY order_id
    HAVING COUNT(DISTINCT created_date) > 1
) s;


-- ============================================================
-- BƯỚC 3: Kiểm tra trùng lặp trước khi tạo PRIMARY KEY
-- ============================================================

-- Có (order_id, product_variant_id) nào bị lặp không? Nếu có, cần hiểu
-- vì sao (2 dòng riêng cho cùng 1 biến thể trong 1 đơn là hợp lệ hay
-- lỗi export?) trước khi quyết định gộp hay giữ nguyên.
SELECT order_id, product_variant_id, COUNT(*) AS n
FROM staging_order_lines
GROUP BY order_id, product_variant_id
HAVING COUNT(*) > 1
LIMIT 50;


-- ============================================================
-- BƯỚC 4: Tạo order_lines (fact table, đã ép kiểu + gộp trùng lặp)
-- Giả định ID là số nguyên thuần dựa trên Bước 2a. Nếu Bước 2a phát
-- hiện ID không phải dạng số, đổi ::int thành ::text (hoặc ::uuid) bên dưới.
-- ============================================================
DROP VIEW IF EXISTS order_items;
DROP VIEW IF EXISTS orders;
DROP VIEW IF EXISTS product_catalog;
DROP TABLE IF EXISTS order_lines;
CREATE TABLE order_lines AS
SELECT
    TRIM(order_id)::int                    AS order_id,
    TRIM(product_id)::int                  AS product_id,
    TRIM(product_variant_id)::int          AS product_variant_id,
    TRIM(customer_id)::int                 AS customer_id,
    SUM(TRIM(quantity)::numeric)           AS quantity,
    MAX(TRIM(price)::numeric)              AS price,
    MAX(TRIM(created_date)::timestamptz)   AS created_date
FROM staging_order_lines
WHERE TRIM(quantity)::numeric > 0
GROUP BY
    TRIM(order_id)::int,
    TRIM(product_id)::int,
    TRIM(product_variant_id)::int,
    TRIM(customer_id)::int;

ALTER TABLE order_lines ADD PRIMARY KEY (order_id, product_variant_id);
CREATE INDEX idx_order_lines_product ON order_lines (product_id);
CREATE INDEX idx_order_lines_customer ON order_lines (customer_id);
CREATE INDEX idx_order_lines_order ON order_lines (order_id);
CREATE INDEX idx_order_lines_created_date ON order_lines (created_date);

SELECT
    (SELECT COUNT(*) FROM staging_order_lines) AS staging_rows,
    (SELECT COUNT(*) FROM order_lines) AS kept_order_lines,
    (SELECT COUNT(*) FROM staging_order_lines WHERE quantity::numeric <= 0) AS excluded_non_positive_quantity_rows;


-- ============================================================
-- BƯỚC 5: Tạo product_dim (dimension — tách phần mô tả lặp lại ra)
-- Lấy bản mô tả GẦN NHẤT cho mỗi variant, phòng trường hợp tên/ảnh sản
-- phẩm đổi theo thời gian trong dữ liệu export.
-- ============================================================
DROP TABLE IF EXISTS product_dim;
CREATE TABLE product_dim AS
SELECT DISTINCT ON (product_variant_id::int)
    product_id::int             AS product_id,
    product_variant_id::int     AS product_variant_id,
    product_name,
    product_variant_name,
    product_unit,
    image_url
FROM staging_order_lines
ORDER BY product_variant_id::int, created_date::timestamptz DESC;

ALTER TABLE product_dim ADD PRIMARY KEY (product_variant_id);


-- ============================================================
-- BƯỚC 5b: Product catalog cấp product_id — phục vụ demo/report/backend
-- join tên sản phẩm khi product_associations chỉ chứa ID.
-- ============================================================
CREATE OR REPLACE VIEW product_catalog AS
SELECT DISTINCT ON (pd.product_id)
    pd.product_id,
    pd.product_name,
    pd.image_url,
    MAX(ol.created_date) OVER (PARTITION BY pd.product_id) AS latest_seen_at
FROM product_dim pd
JOIN order_lines ol ON ol.product_variant_id = pd.product_variant_id
ORDER BY pd.product_id, ol.created_date DESC, pd.product_variant_id;


-- ============================================================
-- BƯỚC 6: View adapter — để 00_exploration.sql trở đi CHẠY NGUYÊN,
-- không cần sửa. Đây là chỗ QUYẾT ĐỊNH gộp variant -> product được áp
-- dụng (order_items group theo product_id, bỏ variant).
-- ============================================================
CREATE OR REPLACE VIEW orders AS
SELECT
    order_id,
    MIN(customer_id) AS clinic_id,   -- đã validate: 1 order_id chỉ thuộc 1 customer
    MAX(created_date) AS created_at
FROM order_lines
GROUP BY order_id;

CREATE OR REPLACE VIEW order_items AS
SELECT
    order_id,
    product_id,
    SUM(quantity) AS quantity
FROM order_lines
GROUP BY order_id, product_id;

-- Từ đây, chạy 00_exploration.sql -> ... -> 05_dotnet_dapper_queries.sql
-- như bình thường, không cần đổi tên bảng/cột trong các file đó nữa.

-- order_lines (giữ customer_id, product_id ở granularity gốc) chính là
-- input cho phần customer-level trong CODEX_TASK.md (06_customer_product_stats.sql
-- trở đi) — dùng thẳng bảng này, không cần view riêng cho phần đó.
-- ============================================================
