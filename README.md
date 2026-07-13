# Dental Recommendation System

Project bàn giao năm recommendation module độc lập cho application bán hàng:

| Engine | Mục đích | Nguồn dữ liệu |
|---|---|---|
| Frequently-Bought-Together (FBT) | Gợi ý mua kèm theo từng sản phẩm | Order lines |
| User-based Collaborative Filtering | Cá nhân hóa từ khách hàng có lịch sử mua tương tự | Order lines có customer ID |
| Weighted Multi-behaviour | Phản ánh intent hiện tại từ view/cart/remove-cart | Behaviour events |
| Top Seller | Discovery chung và baseline | Order lines |
| Reorder | Nhắc mua lại sản phẩm đã mua gần chu kỳ dự kiến | Order lines có customer ID |

FBT không phải fallback của User-CF. Mỗi engine phục vụ một recommendation
slot riêng. Top Seller được dùng làm baseline hoặc discovery fallback khi chưa
đủ tín hiệu cá nhân hóa.

## 1. Thành phần bàn giao

```text
recommendation_platform/   Schema, source adapters, serving và operational runner
fbt/production/            FBT association, evaluation và refresh SQL
personalized_cf/           User-CF Python model và SQL publisher
multi_behaviour/           Weighted behaviour model và SQL publisher
top_seller/                Top Seller SQL view và serving function
reorder/                   Reorder rules, artifact builder và SQL publisher
docs/                      Runbook và backend API contract
docs/                      Runbook, implementation plan và API contract
```

## 2. Yêu cầu môi trường

- PostgreSQL 14 trở lên.
- `psql` có thể kết nối đến database đích.
- Python 3.11 trở lên.
- Quyền tạo schema, table, view, function và procedure trong database test.
- Password PostgreSQL được quản lý bằng `.pgpass`, biến môi trường hoặc secret
  manager; không ghi password vào source code.

Ví dụ kiểm tra kết nối:

```bash
psql -h HOST -p PORT -U USER -d DATABASE \
  -c "SELECT current_database(), version();"
```

## 3. Cài Python dependencies

Khuyến nghị dùng virtual environment:

```bash
python3 -m venv .venv
source .venv/bin/activate
python3 -m pip install --upgrade pip
python3 -m pip install -e './personalized_cf[dev]' -e './multi_behaviour' -e './reorder'
```

Chạy unit tests:

```bash
PYTHONPATH=personalized_cf/src python3 -m pytest personalized_cf/tests -q
PYTHONPATH=multi_behaviour/src python3 -m pytest multi_behaviour/tests -q
PYTHONPATH=reorder/src python3 -m pytest reorder/tests -q
```

Kết quả đã xác minh: User-CF `8 passed`, Multi-behaviour `5 passed`,
Reorder `3 passed`.

## 4. Data contract

### Order-line source

Database công ty cần expose được các trường tương đương:

```text
order_id, product_id, customer_id, quantity, unit_price,
ordered_at, order_status/is_completed
```

### Product source

```text
product_id, product_name, image_url, is_active
```

### Behaviour-event source

```text
event_id, customer_id, session_id, product_id,
event_type, event_at, source_page
```

Hai nguồn dữ liệu cần được cung cấp ngoài repository qua storage nội bộ:

- File order lines: dùng cho FBT, User-CF, Top Seller và Reorder.
- File behaviour events: dùng cho Multi-behaviour, nhưng không
  commit lên GitHub vì chứa customer ID, fingerprint và số điện thoại trong
  metadata. Người chạy cần nhận file này qua storage/kênh nội bộ được phê duyệt
  rồi đặt vào thư mục `data/`.

File event hiện không có product-level linkage cho event đặt đơn. Vì vậy bài
test Multi-behaviour chỉ đánh giá target `next add-to-cart`, chưa đánh giá
purchase conversion.

## 5. Cài database schema

Chạy từ thư mục gốc project vì installer sử dụng đường dẫn tương đối:

```bash
psql -h HOST -p PORT -U USER -d DATABASE \
  -v ON_ERROR_STOP=1 \
  -f recommendation_platform/sql/install_mvp.sql
```

Installer có tính idempotent và tạo bốn bảng vật lý thuộc feature:

```text
recommendation.product_associations
recommendation.customer_recommendations
recommendation.behaviour_item_similarities
recommendation.refresh_runs
```

## 6. Map bảng công ty vào source adapters

Recommendation không sao chép raw tables. DBA thay tên bảng/cột trong các lệnh
dưới đây để map database hiện có vào contract chung.

```sql
CALL recommendation.configure_order_source(
    'public.company_order_lines'::regclass,
    'order_id',
    'product_id',
    'customer_id',
    'quantity',
    'unit_price',
    'ordered_at',
    'order_status',
    ARRAY['paid', 'completed', 'delivered']
);

CALL recommendation.configure_product_source(
    'public.company_products'::regclass,
    'product_id',
    'product_name',
    'image_url',
    'is_active'
);

CALL recommendation.configure_behaviour_source(
    'public.company_events'::regclass,
    'event_id',
    'customer_id',
    'session_id',
    'product_id',
    'event_type',
    'event_at',
    'source_page'
);
```

Nếu source chỉ chứa đơn hoàn tất, truyền `NULL` cho cột trạng thái. Nếu chưa có
event table, có thể cài và test FBT/User-CF trước; Multi-behaviour chỉ chạy sau
khi event adapter có dữ liệu.

## 7. Chạy Top Seller

Top Seller được cài tự động bởi `install_mvp.sql` và không tạo bảng vật lý mới.
Kết quả được tính từ completed positive-quantity orders và eligible products:

```sql
SELECT * FROM recommendation.get_top_sellers(10);
```

## 8. Chạy FBT

Đánh giá rolling windows:

```sql
SELECT *
FROM recommendation.evaluate_rolling_windows(4, 5, 0.15);
```

Refresh bảng serving bằng cấu hình đã được phê duyệt:

```sql
CALL recommendation.refresh_fbt_mvp(
    18,                 -- lookback months
    5,                  -- min support
    0.15,               -- min confidence
    interval '36 hours'
);
```

Query thử:

```sql
SELECT *
FROM recommendation.get_product_recommendations('PRODUCT_ID', 5, 0.15);
```

Với giỏ hàng nhiều sản phẩm, backend gọi FBT riêng cho từng seed product; không
gộp các seed không liên quan thành một danh sách.

## 9. Chạy User-CF evaluation

```bash
PYTHONPATH=personalized_cf/src python3 -m personalized_cf \
  --input data/data_2026.csv \
  --output personalized_cf/artifacts/latest \
  --top-k 5 \
  --output-top-n 20
```

Output:

```text
personalized_cf/artifacts/latest/summary.json
personalized_cf/artifacts/latest/evaluation_results.csv
personalized_cf/artifacts/latest/recommendations.csv
personalized_cf/artifacts/latest/sample_recommendations.csv
```

Trên `data_2026.csv`, User-CF đạt HR@5 `36,26%`, thấp hơn Top Seller
`37,36%`. Vì vậy quality gate hiện là `not_passed` và production artifact
builder sẽ chủ động chặn publish. Đây là cơ chế bảo vệ, không phải lỗi chạy.

Chỉ build và publish khi evaluation summary của một dataset được phê duyệt có
`quality_gate = "passed"`:

```bash
PYTHONPATH=personalized_cf/src python3 \
  personalized_cf/scripts/build_mvp_artifact.py \
  --input PATH_TO_APPROVED_ORDER_CSV \
  --evaluation-summary PATH_TO_APPROVED_USER_CF_SUMMARY.json \
  --output personalized_cf/artifacts/mvp

psql -h HOST -p PORT -U USER -d DATABASE \
  -v model_version='MODEL_VERSION_FROM_MANIFEST' \
  -v source_watermark='SOURCE_WATERMARK_FROM_MANIFEST' \
  -v source_sha256='SOURCE_SHA256_FROM_MANIFEST' \
  -f personalized_cf/sql/publish_mvp.sql
```

Query serving:

```sql
SELECT *
FROM recommendation.get_user_cf_recommendations('CUSTOMER_ID', 20);
```

## 10. Chạy Multi-behaviour

Chuẩn hóa file event:

```bash
mkdir -p output/evaluation/company_event_replay

PYTHONPATH=multi_behaviour/src python3 \
  multi_behaviour/tools/prepare_company_events.py \
  --input data/data-view-addtocard-purchase.csv \
  --output output/evaluation/company_event_replay/normalized_events.csv \
  --summary output/evaluation/company_event_replay/data_profile.json
```

Đánh giá temporal next add-to-cart:

```bash
PYTHONPATH=multi_behaviour/src python3 \
  multi_behaviour/tools/evaluate_temporal.py \
  --events output/evaluation/company_event_replay/normalized_events.csv \
  --output output/evaluation/company_event_replay/multi_behaviour \
  --target-event-type add_to_cart \
  --novel-target-only \
  --evidence-scope company_analytics_next_add_to_cart
```

Nếu `offline_quality_gate` bằng `passed`, build artifact:

```bash
PYTHONPATH=multi_behaviour/src python3 \
  multi_behaviour/tools/build_mvp_artifact.py \
  --events output/evaluation/company_event_replay/normalized_events.csv \
  --evaluation-summary \
    output/evaluation/company_event_replay/multi_behaviour/evaluation_summary.json \
  --output multi_behaviour/artifacts/mvp
```

Publish dùng các giá trị trong `multi_behaviour/artifacts/mvp/manifest.json`:

```bash
psql -h HOST -p PORT -U USER -d DATABASE \
  -v model_version='MODEL_VERSION_FROM_MANIFEST' \
  -v source_watermark='SOURCE_WATERMARK_FROM_MANIFEST' \
  -v source_sha256='SOURCE_SHA256_FROM_MANIFEST' \
  -v weights_json='WEIGHTS_JSON_FROM_MANIFEST' \
  -v half_life_hours='HALF_LIFE_FROM_MANIFEST' \
  -f multi_behaviour/sql/publish_mvp.sql
```

Query serving:

```sql
SELECT *
FROM recommendation.get_session_recommendations('SESSION_ID', 5);
```

## 11. Chạy Reorder

Reorder chỉ build/publish khi business đã duyệt `horizon_days` và cách xử lý
nhắc sớm/muộn. Chạy evaluation POC không cần approval:

```bash
PYTHONPATH=reorder/src python3 -m reorder \
  --input data/data_2026.csv \
  --output reorder/artifacts/latest \
  --horizon-days 30 \
  --top-n 5
```

Sau khi được duyệt, build versioned artifact:

```bash
PYTHONPATH=reorder/src python3 reorder/scripts/build_mvp_artifact.py \
  --input data/data_2026.csv \
  --output reorder/artifacts/mvp \
  --horizon-days 30 \
  --top-n 5 \
  --business-approved
```

Publish dùng manifest vừa tạo:

```bash
psql -h HOST -p PORT -U USER -d DATABASE \
  -v model_version='MODEL_VERSION_FROM_MANIFEST' \
  -v source_watermark='SOURCE_WATERMARK_FROM_MANIFEST' \
  -v source_sha256='SOURCE_SHA256_FROM_MANIFEST' \
  -v horizon_days='30' \
  -v business_approved='1' \
  -f reorder/sql/publish_mvp.sql
```

Query serving:

```sql
SELECT * FROM recommendation.get_reorder_recommendations('CUSTOMER_ID', 5);
```

Reorder và User-CF dùng chung bảng `customer_recommendations` nhưng tách bằng
`recommendation_type`; publish engine này không xóa output engine kia.

## 12. Chạy operational runner

Các module được chọn độc lập bằng `--algorithms`; module không được chọn sẽ
không chạy và không chặn module khác:

```bash
python3 recommendation_platform/tools/run_mvp_jobs.py \
  --host HOST \
  --port PORT \
  --database DATABASE \
  --psql /absolute/path/to/psql \
  --algorithms fbt,top_seller,user_cf,multi_behaviour \
  --order-csv PATH_TO_ORDER_CSV \
  --user-cf-evaluation PATH_TO_APPROVED_USER_CF_SUMMARY.json \
  --events-csv PATH_TO_NORMALIZED_EVENTS.csv \
  --multi-evaluation PATH_TO_APPROVED_MULTI_SUMMARY.json \
  --install
```

Để chạy Reorder sau business approval, thêm `reorder` vào `--algorithms` và
truyền `--reorder-business-approved --reorder-horizon-days 30`.

Scheduler có thể gọi lệnh này theo lịch. Khuyến nghị chạy nightly sau khi dữ
liệu nguồn đã hoàn tất ingestion; không để hai job cùng algorithm chạy chồng.

## 13. Acceptance và health check

```sql
SELECT * FROM recommendation.validate_mvp_state();
SELECT * FROM recommendation.v_mvp_health ORDER BY algorithm;
SELECT * FROM recommendation.v_mvp_serving_counts ORDER BY algorithm;
```

Demo query:

```bash
psql -h HOST -p PORT -U USER -d DATABASE \
  -f recommendation_platform/demo/01_random_user_three_engines.sql
```

Latency benchmark:

```bash
psql -h HOST -p PORT -U USER -d DATABASE \
  -f recommendation_platform/demo/02_latency_benchmark.sql
```

Top Seller và Reorder demo:

```bash
psql -h HOST -p PORT -U USER -d DATABASE \
  -f recommendation_platform/demo/04_top_seller_and_reorder.sql
```

## 14. Trạng thái kết quả hiện tại

| Engine | Kết quả offline hiện tại | Cách diễn giải |
|---|---|---|
| FBT | Pass 4/4 rolling windows tại support 5 | Candidate cho shadow test |
| User-CF | Chưa vượt Top Seller | Chưa publish từ dataset hiện tại |
| Multi-behaviour | Pass rule-based checks cho next add-to-cart | Candidate cho shadow test; mẫu đánh giá còn nhỏ |
| Top Seller | Serving baseline có sẵn | Discovery utility; cần online KPI |
| Reorder | 387 rows/140 khách; MAE 10,89 ngày; 74,1% trong 14 ngày | Technical publish path có guard; chờ business approval |

Offline evaluation không chứng minh tăng doanh thu hoặc conversion. Production
acceptance vẫn cần recommendation exposure logging, shadow traffic và A/B test.

Tài liệu bàn giao:

- `docs/mvp_runbook.md`
- `docs/backend_api_contract.md`
