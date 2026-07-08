# Validation Checklist

Checklist này dùng để chạy lại project trên mock data và xác nhận các deliverable chính vẫn hoạt động.

## 1. Chạy full mock demo

```bash
cd /Users/linh_xu/Work/Lab/Recommendation/lab
psql -h localhost -p 5431 -d dental_fbt_lab -f run_mock_demo.sql
```

## 2. Kết quả kỳ vọng

Mock data:

- `orders = 1000`
- `order_items = 3963`
- `total_products = 30`
- `evaluation_min_support_results = 5` dòng
- `product_associations > 0`
- `model_hit_rate_at_5 > baseline_hit_rate_at_5`

Với mock data hiện tại:

```text
model_hit_rate_at_5    = 0.9874
baseline_hit_rate_at_5 = 0.4025
selected min_support   = 30
```

## 3. Query kiểm tra sau khi chạy

```sql
SET search_path TO mock_data, public;

SELECT COUNT(*) AS total_orders FROM orders;
SELECT COUNT(*) AS total_order_lines FROM order_items;
SELECT COUNT(*) AS total_associations FROM product_associations;

SELECT *
FROM evaluation_min_support_results
ORDER BY min_support;
```

Không được có NULL ở các cột số:

```sql
SELECT COUNT(*) AS null_numeric_rows
FROM product_associations
WHERE score IS NULL
   OR confidence IS NULL
   OR support_order_count IS NULL;
```

Không có duplicate pair:

```sql
SELECT product_id, related_product_id, COUNT(*)
FROM product_associations
GROUP BY product_id, related_product_id
HAVING COUNT(*) > 1;
```

Confidence nằm trong `[0, 1]`:

```sql
SELECT COUNT(*) AS invalid_confidence_rows
FROM product_associations
WHERE confidence < 0 OR confidence > 1;
```

Không có self-loop:

```sql
SELECT COUNT(*) AS self_loop_rows
FROM product_associations
WHERE product_id = related_product_id;
```

## 4. Demo stakeholder

```sql
\i demo/02_single_table_comparison.sql
```

Kết quả cần cho thấy FBT gợi ý theo ngữ cảnh sản phẩm, trong khi baseline chỉ trả về các sản phẩm bán chạy toàn sàn.

## 5. Build report

```bash
/opt/homebrew/bin/tectonic report/report.tex --outdir report
```

Output:

```text
report/report.pdf
```
