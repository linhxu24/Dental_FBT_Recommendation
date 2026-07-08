# Backend Handoff - Frequently Bought Together

Tài liệu này tóm tắt phần backend cần dùng để tích hợp bảng `product_associations` qua .NET 8 / Dapper. Logic recommendation production nằm trong PostgreSQL, không gọi Python/LLM service.

## Bảng production

```sql
product_associations(
    product_id int,
    related_product_id int,
    score numeric,
    confidence numeric,
    support_order_count int,
    updated_at timestamptz
)
```

`score` chính là lift và là chỉ số rank chính.

## Query top-N cho một sản phẩm

```sql
SELECT related_product_id, score, confidence, support_order_count
FROM product_associations
WHERE product_id = @ProductId
ORDER BY score DESC, confidence DESC, support_order_count DESC
LIMIT @TopN;
```

```csharp
public sealed record ProductAssociationDto(
    int RelatedProductId,
    decimal Score,
    decimal Confidence,
    int SupportOrderCount);

var sql = """
SELECT related_product_id, score, confidence, support_order_count
FROM product_associations
WHERE product_id = @ProductId
ORDER BY score DESC, confidence DESC, support_order_count DESC
LIMIT @TopN
""";

var suggestions = await connection.QueryAsync<ProductAssociationDto>(
    sql,
    new { ProductId = productId, TopN = 5 });
```

## Query top-N cho cả giỏ hàng

```sql
SELECT
    related_product_id,
    MAX(score) AS best_score,
    MAX(confidence) AS best_confidence,
    MAX(support_order_count) AS best_support_order_count
FROM product_associations
WHERE product_id = ANY(@ProductIds)
  AND related_product_id <> ALL(@ProductIds)
GROUP BY related_product_id
ORDER BY best_score DESC, best_confidence DESC, best_support_order_count DESC
LIMIT @TopN;
```

```csharp
public sealed record CartSuggestionDto(
    int RelatedProductId,
    decimal BestScore,
    decimal BestConfidence,
    int BestSupportOrderCount);

var sql = """
SELECT
    related_product_id,
    MAX(score) AS best_score,
    MAX(confidence) AS best_confidence,
    MAX(support_order_count) AS best_support_order_count
FROM product_associations
WHERE product_id = ANY(@ProductIds)
  AND related_product_id <> ALL(@ProductIds)
GROUP BY related_product_id
ORDER BY best_score DESC, best_confidence DESC, best_support_order_count DESC
LIMIT @TopN
""";

var suggestions = await connection.QueryAsync<CartSuggestionDto>(
    sql,
    new { ProductIds = cartProductIds.ToArray(), TopN = 5 });
```

## Cold-start fallback

Nếu query theo sản phẩm trả về rỗng, sản phẩm đó là sản phẩm mới/hiếm hoặc chưa đủ `min_support`. Khi đó fallback về top bán chạy toàn sàn.

```sql
SELECT product_id, COUNT(DISTINCT order_id) AS order_count
FROM order_items
GROUP BY product_id
ORDER BY order_count DESC
LIMIT @TopN;
```

Khuyến nghị cache kết quả fallback này, không tính lại mỗi request.

## Hangfire refresh

SQL procedure được tạo trong `03_production_load_and_refresh.sql`:

```sql
CALL refresh_product_associations(@WindowMonths, @MinSupport);
```

Với mock data hiện tại, ngưỡng đang chọn là `30`. Khi có dữ liệu thật, dùng ngưỡng thắng từ `04_evaluation_hitrate.sql`.

```csharp
public async Task RefreshProductAssociationsAsync(
    IDbConnection connection,
    int windowMonths = 18,
    int minSupport = 30)
{
    await connection.ExecuteAsync(
        "CALL refresh_product_associations(@WindowMonths, @MinSupport)",
        new { WindowMonths = windowMonths, MinSupport = minSupport });
}
```

```csharp
RecurringJob.AddOrUpdate(
    "refresh-product-associations",
    () => recommendationJob.RefreshProductAssociationsAsync(18, 30),
    Cron.Daily);
```

## Demo local với mock_data

PostgreSQL local đang dùng:

```bash
psql -h localhost -p 5431 -d dental_fbt_lab
```

Trong `psql`:

```sql
\i run_mock_demo.sql
```

Hoặc chỉ chạy demo so sánh một bảng:

```sql
\i demo/02_single_table_comparison.sql
```
