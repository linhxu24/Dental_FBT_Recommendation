-- ============================================================
-- 01_schema.sql
-- NHIỆM VỤ:   Tạo bảng đích product_associations + index phục vụ đúng
--             truy vấn .NET/Dapper cần (lookup theo product_id).
-- INPUT:      Không cần dữ liệu, chỉ cần quyền CREATE TABLE.
-- OUTPUT:     Bảng product_associations (rỗng) + index
--             idx_product_associations_lookup.
-- PHỤ THUỘC:  Không có. Chạy 1 lần khi setup (IF NOT EXISTS nên chạy
--             lại nhiều lần vẫn an toàn, không lỗi).
-- TRẠNG THÁI: active
-- ============================================================

-- product_id: sản phẩm khách đang xem/thêm vào giỏ.
-- related_product_id: sản phẩm được gợi ý mua kèm.
-- score: lift, dùng để rank.
-- confidence: xác suất mua sản phẩm gợi ý khi đã mua sản phẩm đầu vào.
-- support_order_count: số đơn chứa cả 2 sản phẩm.
-- updated_at: thời điểm refresh.

CREATE TABLE IF NOT EXISTS product_associations (
    product_id           INT NOT NULL,
    related_product_id   INT NOT NULL,
    score                 NUMERIC NOT NULL,   -- lift, dùng để rank gợi ý
    confidence            NUMERIC NOT NULL,
    support_order_count   INT NOT NULL,       -- số đơn cả 2 sản phẩm cùng xuất hiện
    updated_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (product_id, related_product_id)
);

-- Index phục vụ đúng truy vấn chính: "cho product_id X, lấy top-N gợi ý theo score"
CREATE INDEX IF NOT EXISTS idx_product_associations_lookup
    ON product_associations (product_id, score DESC);
