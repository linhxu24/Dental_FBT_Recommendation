-- ============================================================
-- 03_production_load_and_refresh.sql
-- NHIỆM VỤ:   (a) Đổ dữ liệu production lần đầu vào product_associations,
--             (b) định nghĩa stored procedure refresh_product_associations()
--             để Hangfire gọi định kỳ (Bước 4-5 đề bài).
-- INPUT:      Hàm calc_product_associations(...) đã tồn tại (file 02
--             hoặc 02_compute_function_dic.sql); bảng product_associations
--             đã tồn tại (file 01); ngưỡng p_min_support/p_min_confidence
--             đã CHỐT từ kết quả sweep ở file 04 — không dùng số mặc định
--             mà chưa kiểm chứng.
-- OUTPUT:     Bảng product_associations có dữ liệu thật; procedure
--             refresh_product_associations(p_window_months, p_min_support,
--             p_min_confidence).
-- PHỤ THUỘC:  Chạy sau 01, 02(_dic), và SAU KHI đã tune ngưỡng ở 04.
-- TRẠNG THÁI: active
-- ============================================================

-- --- Đổ dữ liệu lần đầu (full load) ---
-- Chỉnh p_window_months / p_min_support / p_min_confidence theo kết quả
-- tune ở bước eval. Khi chạy bằng runner, đoạn full load này sẽ được
-- procedure bên dưới load lại bằng đúng ngưỡng đã chọn.
TRUNCATE product_associations;

INSERT INTO product_associations
    (product_id, related_product_id, score, confidence, support_order_count, updated_at)
SELECT
    product_id, related_product_id, score, confidence, support_order_count, now()
FROM calc_product_associations(
    now() - INTERVAL '18 months',  -- rolling window, xem giải thích bên dưới
    now(),
    30                              -- ngưỡng min support đã chốt sau bước eval
)
WHERE confidence >= 0.10;            -- ví dụ min_confidence; thay bằng ngưỡng đã chốt

-- --- Stored procedure để Hangfire gọi định kỳ ---
CREATE OR REPLACE PROCEDURE refresh_product_associations(
    p_window_months INT DEFAULT 18,
    p_min_support   INT DEFAULT 30,
    p_min_confidence NUMERIC DEFAULT 0
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_row_count INT;
BEGIN
    -- Full rebuild trong 1 transaction. Vì số cặp sản phẩm bị chặn bởi
    -- min_support (không tăng vô hạn theo số đơn), full rebuild vẫn rẻ
    -- hơn nhiều so với việc cài incremental update.
    TRUNCATE product_associations;

    INSERT INTO product_associations
        (product_id, related_product_id, score, confidence, support_order_count, updated_at)
    SELECT
        product_id, related_product_id, score, confidence, support_order_count, now()
    FROM calc_product_associations(
        now() - (p_window_months || ' months')::interval,
        now(),
        p_min_support
    )
    WHERE confidence >= p_min_confidence;

    GET DIAGNOSTICS v_row_count = ROW_COUNT;
    RAISE NOTICE
        'refresh_product_associations: min_support=%, min_confidence=%, đã đổ % dòng',
        p_min_support, p_min_confidence, v_row_count;
END;
$$;

-- --- Stored procedure cho dữ liệu snapshot/demo CSV ---
-- Dùng khi chạy file dữ liệu lịch sử/static như data/data_2026.csv.
-- Khác với production rolling window, procedure này lấy đúng khoảng ngày
-- có trong bảng orders nên không phụ thuộc vào ngày hiện tại của máy chạy.
CREATE OR REPLACE PROCEDURE refresh_product_associations_for_data_range(
    p_start_date  TIMESTAMPTZ DEFAULT NULL,
    p_end_date    TIMESTAMPTZ DEFAULT NULL,
    p_min_support INT DEFAULT 30,
    p_min_confidence NUMERIC DEFAULT 0
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_start_date TIMESTAMPTZ;
    v_end_date   TIMESTAMPTZ;
    v_row_count  INT;
BEGIN
    SELECT
        COALESCE(p_start_date, MIN(created_at)),
        COALESCE(p_end_date, MAX(created_at) + INTERVAL '1 second')
    INTO v_start_date, v_end_date
    FROM orders;

    IF v_start_date IS NULL OR v_end_date IS NULL THEN
        RAISE EXCEPTION 'Không có dữ liệu trong orders để refresh product_associations';
    END IF;

    TRUNCATE product_associations;

    INSERT INTO product_associations
        (product_id, related_product_id, score, confidence, support_order_count, updated_at)
    SELECT
        product_id, related_product_id, score, confidence, support_order_count, now()
    FROM calc_product_associations(
        v_start_date,
        v_end_date,
        p_min_support
    )
    WHERE confidence >= p_min_confidence;

    GET DIAGNOSTICS v_row_count = ROW_COUNT;
    RAISE NOTICE
        'refresh_product_associations_for_data_range: range=[%, %), min_support=%, min_confidence=%, đã đổ % dòng',
        v_start_date, v_end_date, p_min_support, p_min_confidence, v_row_count;
END;
$$;

-- Hangfire (qua Dapper) gọi định kỳ bằng:
--   CALL refresh_product_associations(18, 30, 0.10);
--
-- Demo/static CSV gọi bằng:
--   CALL refresh_product_associations_for_data_range(NULL, NULL, 30, 0.10);
-- hoặc truyền khoảng ngày cụ thể nếu muốn tái lập đúng một experiment.
--
-- Gợi ý: chạy 1 lần/đêm, giờ traffic thấp (RecurringJob.AddOrUpdate).
--
-- Ghi chú về việc data lớn dần:
-- - Dùng rolling window (p_window_months) thay vì toàn bộ lịch sử, để số
--   dòng basket không phình vô hạn theo thời gian -> self-join ở bước
--   tính association vẫn nhanh.
-- - Số dòng product_associations bị chặn trên bởi min_support (cặp
--   hiếm bị loại), nên bảng đích không tăng tuyến tính theo số đơn.
-- - Nếu sau này thấy job refresh chậm dần, cân nhắc: (a) giảm window,
--   (b) tăng min_support, (c) build 1 bảng "basket" trung gian có index
--   sẵn trên (order_id, product_id) thay vì join thẳng order_items.
