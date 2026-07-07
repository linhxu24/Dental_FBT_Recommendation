-- ============================================================
-- 03_production_load_and_refresh.sql
-- NHIỆM VỤ:   (a) Đổ dữ liệu production lần đầu vào product_associations,
--             (b) định nghĩa stored procedure refresh_product_associations()
--             để Hangfire gọi định kỳ (Bước 4-5 đề bài).
-- INPUT:      Hàm calc_product_associations(...) đã tồn tại (file 02
--             hoặc 02_compute_function_dic.sql); bảng product_associations
--             đã tồn tại (file 01); ngưỡng p_min_support đã CHỐT từ kết
--             quả sweep ở file 04 — không dùng số mặc định mà chưa kiểm chứng.
-- OUTPUT:     Bảng product_associations có dữ liệu thật; procedure
--             refresh_product_associations(p_window_months, p_min_support).
-- PHỤ THUỘC:  Chạy sau 01, 02(_dic), và SAU KHI đã tune ngưỡng ở 04.
-- TRẠNG THÁI: active
-- ============================================================

-- --- Đổ dữ liệu lần đầu (full load) ---
-- Chỉnh p_window_months / p_min_support theo kết quả tune ở bước eval
TRUNCATE product_associations;

INSERT INTO product_associations
    (product_id, related_product_id, score, confidence, support_order_count, updated_at)
SELECT
    product_id, related_product_id, score, confidence, support_order_count, now()
FROM calc_product_associations(
    now() - INTERVAL '18 months',  -- rolling window, xem giải thích bên dưới
    now(),
    5                               -- ngưỡng min support đã chốt sau bước eval
);

-- --- Stored procedure để Hangfire gọi định kỳ ---
CREATE OR REPLACE PROCEDURE refresh_product_associations(
    p_window_months INT DEFAULT 18,
    p_min_support   INT DEFAULT 5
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
    );

    GET DIAGNOSTICS v_row_count = ROW_COUNT;
    RAISE NOTICE 'refresh_product_associations: đã đổ % dòng', v_row_count;
END;
$$;

-- Hangfire (qua Dapper) gọi định kỳ bằng:
--   CALL refresh_product_associations(18, 5);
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
