# Mock Data Cho Pipeline FBT

Folder này chứa dữ liệu giả lập để test pipeline recommendation "mua kèm" khi chưa có dữ liệu thật.

## Nội dung

- `00_create_mock_data.sql`: tạo schema `mock_data` và các bảng:
  - `orders(order_id, clinic_id, created_at)`
  - `order_items(order_id, product_id, quantity)`
  - `product_catalog(product_id, product_name, category)`
  - `clinics(clinic_id, clinic_name, city)`

Dữ liệu có 1,000 đơn từ `2025-01-01` tới khoảng giữa `2026`, nên cutoff mặc định trong `04_evaluation_hitrate.sql` là `2026-04-01` sẽ có cả train và test.

## Cách chạy

Chạy trong `psql` từ root project:

```sql
\i mock_data/00_create_mock_data.sql
SET search_path TO mock_data, public;

\i 01_schema.sql
\i 02_compute_function_dic.sql
\i 04_evaluation_hitrate.sql
```

Sau đó xem kết quả sweep ngưỡng:

```sql
SELECT *
FROM evaluation_min_support_results
ORDER BY min_support;
```

Khi đã chọn được `min_support`, sửa tham số tương ứng trong `03_production_load_and_refresh.sql`, rồi chạy:

```sql
SET search_path TO mock_data, public;
\i 03_production_load_and_refresh.sql
```

## Ghi chú

- Script chỉ tạo/xóa schema `mock_data`, không đụng schema khác.
- Các nhóm sản phẩm được thiết kế có quan hệ mua kèm rõ ràng, ví dụ:
  - Composite resin universal -> Dental bonding agent, Etching gel
  - Dental needle 30G -> Local anesthetic cartridge
  - Endodontic file set -> Sodium hypochlorite irrigant, Paper point
  - Impression material VPS -> Tray adhesive, Disposable impression tray
- Một số sản phẩm long-tail được thêm vào với tần suất rất thấp để test tác dụng của `min_support`.
