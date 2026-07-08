# AGENTS.md — Recommendation "Mua kèm" (FBT) cho Sàn Nha Khoa

Tài liệu này là kim chỉ nam cho bất kỳ ai (người hoặc AI agent) tiếp tục làm
việc trên project này. Đọc file này TRƯỚC KHI chạy hoặc sửa bất kỳ file `.sql`
nào trong thư mục. Đề bài gốc: `Recommendation__Mua_kem___Frequently-Bought-Together__cho_San_Nha_Khoa.pdf`.

## 0. Mục tiêu 1 câu

Khi khách (phòng khám) thêm 1 sản phẩm vào giỏ, gợi ý top-5 sản phẩm hay được
mua kèm — tính bằng SQL thuần trên PostgreSQL 16, đánh bại được baseline
"top bán chạy toàn sàn" theo hit-rate@5, và query được từ .NET 8/Dapper.

## 1. Ràng buộc cứng — KHÔNG được vi phạm

Đây là các nguyên tắc bất di bất dịch của project, không phải gợi ý:

1. **Không dùng Python/LLM API trong production.** Python chỉ được dùng ở
   bước EDA (khám phá dữ liệu). Logic sinh ra `product_associations` phải
   là SQL thuần. Nếu thấy mình đang định "gọi GPT để gợi ý" → dừng lại, đó
   là dấu hiệu đi sai hướng, không phải giải pháp.
2. **Không random split train/test.** Phải chia theo mốc thời gian (đơn cũ
   = train, đơn mới = test). Random split làm rò rỉ thông tin tương lai,
   khiến hit-rate@5 đo được cao giả tạo so với thực tế production.
3. **Không hardcode `min_support` mà chưa qua sweep.** Ngưỡng khởi điểm
   trong đề bài (5) chỉ là điểm bắt đầu thử, không phải đáp án. Phải chạy
   sweep nhiều giá trị và chọn giá trị cho hit-rate@5 cao nhất (xem mục 4,
   giai đoạn 3).
4. **Không được đổi schema bảng đích** `product_associations` (tên bảng,
   tên cột, kiểu dữ liệu) — tầng .NET/Dapper query cứng vào schema này.
5. **Không claim "đạt" nếu hit-rate@5 của model ≤ baseline.** Đây là điều
   kiện nghiệm thu cứng, không có ngoại lệ "gần đạt rồi".
6. **Không bỏ qua bước lọc đơn 1-sản-phẩm** trước khi tính association —
   những đơn này không đóng góp gì cho việc tìm cặp sản phẩm và chỉ làm
   basket phình to vô ích.

## 2. Cấu trúc file & quy ước comment header

Mọi file `.sql` trong project PHẢI có comment header ở đầu file theo đúng
5 trường sau (xem các file hiện có làm mẫu):

```sql
-- ============================================================
-- <tên_file>.sql
-- NHIỆM VỤ:   <mô tả ngắn — file này làm gì, thuộc bước nào của đề bài>
-- INPUT:      <bảng/hàm/tham số cần có SẴN trước khi chạy file này>
-- OUTPUT:     <bảng/hàm/kết quả mà file này tạo ra hoặc trả về>
-- PHỤ THUỘC:  <file nào phải chạy trước file này, hoặc "Không có">
-- TRẠNG THÁI: <active | DEPRECATED — nếu deprecated phải nói rõ thay bằng file nào>
-- ============================================================
```

Lý do bắt buộc: khi có nhiều phiên bản của cùng 1 logic (ví dụ
`02_compute_function.sql` vs `02_compute_function_dic.sql`), header là cách
DUY NHẤT để biết ngay bản nào đang là "sự thật" mà không cần đọc hết nội
dung file — quan trọng để tránh chạy nhầm bản cũ đè lên bản mới (cả hai
cùng `CREATE OR REPLACE` một hàm tên giống nhau).

## 3. Danh sách file hiện có & thứ tự chạy

| # | File | Trạng thái | Nhiệm vụ ngắn gọn |
|---|---|---|---|
| 0 | `data_ingestion.sql` | active | Nạp CSV thật, tạo `order_lines`/`product_dim` + view adapter `orders`/`order_items` |
| 1 | `00_exploration.sql` | active | EDA — quy mô data, mốc cutoff |
| 2 | `01_schema.sql` | active | Tạo bảng đích `product_associations` |
| 3 | `02_compute_function.sql` | **DEPRECATED** | v1 tính support/confidence/lift (self-join thô, giữ lại để so sánh hiệu năng) |
| 4 | `02_compute_function_dic.sql` | active | v2 — bản CHÍNH THỨC, có tỉa theo downward closure (DIC) |
| 5 | `04_evaluation_hitrate.sql` | active | Eval offline — sweep ngưỡng, đo hit-rate@5 vs baseline |
| 6 | `03_production_load_and_refresh.sql` | active | Load production + procedure refresh cho Hangfire |
| 7 | `05_dotnet_dapper_queries.sql` | active | Query mẫu cho .NET/Dapper |

`data_ingestion.sql` không đánh số theo dãy 00-05 (giống `AGENTS.md`,
`CODEX_TASK.md`) vì đây là bước setup dữ liệu, không phải bước tính
toán/mô hình — nhưng LUÔN chạy trước tất cả các file còn lại.

**Thứ tự chạy thật sự (chú ý: KHÔNG theo số thứ tự file, mà theo phụ thuộc dữ liệu):**

```
data_ingestion.sql
        │  (nạp CSV thật, tạo order_lines/product_dim + view orders/order_items)
        ▼
00_exploration.sql
        │  (đọc số liệu, chốt mốc cutoff train/test)
        ▼
01_schema.sql
        │  (tạo bảng đích, chỉ cần chạy 1 lần)
        ▼
02_compute_function_dic.sql
        │  (đăng ký hàm calc_product_associations — KHÔNG chạy 02_compute_function.sql sau bước này)
        ▼
04_evaluation_hitrate.sql
        │  (sweep min_support, đo hit-rate@5, CHỌN ngưỡng thắng baseline)
        ▼
03_production_load_and_refresh.sql
        │  (dùng đúng ngưỡng vừa chọn, đổ dữ liệu thật + tạo refresh job)
        ▼
05_dotnet_dapper_queries.sql
           (đưa cho team backend, có dữ liệu thật để test)
```

## 4. Kế hoạch thực hiện theo giai đoạn

| Giai đoạn | Việc cần làm | File liên quan | Output | Ước tính |
|---|---|---|---|---|
| 0. Chuẩn bị | Đổi placeholder tên bảng/cột (`orders`, `order_items`) khớp schema thật; xin quyền SELECT | tất cả file | Kết nối Postgres chạy được | 0.5 ngày |
| 1. EDA | Chạy `00_exploration.sql`, đọc số liệu, chốt mốc cutoff | `00_exploration.sql` | Mốc cutoff train/test | 0.5–1 ngày |
| 2. Setup schema + hàm tính | Chạy `01_schema.sql`, rồi `02_compute_function_dic.sql` | `01`, `02_compute_function_dic.sql` | Bảng đích + hàm sẵn sàng | 0.5 ngày |
| 3. Tune ngưỡng + eval | Sweep `min_support` (3,5,8,10,15,20...) bằng `04_evaluation_hitrate.sql`, ghi lại hit-rate@5 mỗi giá trị, chọn ngưỡng tối ưu | `04_evaluation_hitrate.sql` | Bảng ngưỡng vs hit-rate@5, ngưỡng CHỐT | 1–2 ngày |
| 4. Load production + refresh job | Chạy `03_production_load_and_refresh.sql` với ngưỡng đã chốt; đăng ký `CALL refresh_product_associations(...)` vào Hangfire | `03_production_load_and_refresh.sql` | Bảng có dữ liệu thật + job định kỳ | 0.5–1 ngày |
| 5. Kiểm tra bằng mắt | Lấy 5–10 sản phẩm bán chạy, xem gợi ý có hợp lý với người trong ngành (composite→đèn trám/bond, kim tiêm→thuốc tê...) | query trên `product_associations` | Bảng review thủ công | 0.5 ngày |
| 6. Viết báo cáo 1 trang | Giải thích logic support/confidence/lift, lý do chọn ngưỡng (nhắc tới downward closure/DIC), bảng hit-rate@5 model vs baseline | — | `report.md`/`.docx` | 0.5 ngày |
| 7. Bàn giao .NET | Review `05_dotnet_dapper_queries.sql` với team backend, thống nhất cơ chế fallback cold-start | `05_dotnet_dapper_queries.sql` | Buổi review + query đã chốt | 0.5 ngày |

Tổng ước tính: **5–7 ngày làm việc**, với giả định dữ liệu đã sẵn sàng.
Giai đoạn 3 thường tốn thời gian nhất vì có thể phải lặp lại — đừng đặt
deadline sát cho giai đoạn 4 trở đi.

## 5. Validation checklist — chạy sau MỖI giai đoạn để bắt lỗi sớm

**Sau giai đoạn 1 (EDA):**
```sql
-- Phải > 0, nếu = 0 nghĩa là tên bảng/cột sai hoặc chưa có quyền đọc
SELECT COUNT(*) FROM orders;
SELECT COUNT(*) FROM order_items;
```

**Sau giai đoạn 2 (schema + hàm):**
```sql
-- Bảng phải tồn tại và rỗng (chưa load data)
SELECT COUNT(*) FROM product_associations;  -- kỳ vọng: 0

-- Hàm phải chạy được và trả về ít nhất vài dòng trên dữ liệu thật
SELECT COUNT(*) FROM calc_product_associations(
    (SELECT MIN(created_at) FROM orders), now(), 5
);  -- kỳ vọng: > 0. Nếu = 0, ngưỡng 5 quá cao hoặc data quá ít/quá mới cho self-join
```

**Sau giai đoạn 3 (eval):**
```sql
-- model_hit_rate_at_5 PHẢI > baseline_hit_rate_at_5 — nếu không, quay lại
-- sweep ngưỡng khác, KHÔNG được tiến sang giai đoạn 4.
-- n_test_samples PHẢI đủ lớn (khuyến nghị >= 100) để con số hit-rate
-- đáng tin — nếu quá nhỏ, cutoff đang cắt quá sát, cần lùi cutoff sớm hơn.
```

**Sau giai đoạn 4 (production load):**
```sql
-- Không được có dòng NULL ở các cột số — nếu có nghĩa là chia cho 0
-- ở đâu đó (sản phẩm có order_count = 0 lọt qua lọc)
SELECT COUNT(*) FROM product_associations
WHERE score IS NULL OR confidence IS NULL OR support_order_count IS NULL;
-- kỳ vọng: 0

-- Không có (product_id, related_product_id) trùng lặp (đã có PRIMARY KEY
-- chặn ở schema, nhưng vẫn nên soát khi mới load)
SELECT product_id, related_product_id, COUNT(*)
FROM product_associations
GROUP BY 1, 2 HAVING COUNT(*) > 1;
-- kỳ vọng: 0 dòng

-- confidence phải nằm trong [0, 1] — nếu ra ngoài khoảng này, công thức tính sai
SELECT COUNT(*) FROM product_associations
WHERE confidence < 0 OR confidence > 1;
-- kỳ vọng: 0

-- Không có A→A (self-loop) — nếu có, điều kiện a.product_id <> b.product_id bị mất
SELECT COUNT(*) FROM product_associations WHERE product_id = related_product_id;
-- kỳ vọng: 0
```

**Sau giai đoạn 5 (kiểm tra bằng mắt):**
```sql
-- Lấy top gợi ý cho 5-10 sản phẩm bán chạy nhất để review thủ công
SELECT pa.product_id, pa.related_product_id, pa.score, pa.confidence, pa.support_order_count
FROM product_associations pa
WHERE pa.product_id IN (
    SELECT product_id FROM order_items GROUP BY product_id
    ORDER BY COUNT(DISTINCT order_id) DESC LIMIT 10
)
ORDER BY pa.product_id, pa.score DESC;
```

## 6. Definition of Done (tiêu chí nghiệm thu — theo đúng đề bài)

Chỉ coi là xong khi CẢ 3 điều kiện sau đều đúng:

- [ ] `product_associations` được đổ từ SQL thuần, không có Python/LLM
      nào trong đường đi production (EDA dùng Python thoải mái, production thì không).
- [ ] `model_hit_rate_at_5 > baseline_hit_rate_at_5` — có số liệu cụ thể
      trong báo cáo, không phải ước lượng bằng mắt.
- [ ] Gợi ý mẫu (giai đoạn 5) hợp lý theo đánh giá của người trong ngành
      nha khoa — ít nhất người review xác nhận bằng lời, tốt nhất có ghi
      chú lại trong báo cáo.

Nếu bất kỳ điều nào chưa đạt → quay lại giai đoạn 3 (tune ngưỡng) trước,
đó là đòn bẩy rẻ nhất để cải thiện cả 3 tiêu chí cùng lúc.

## 7. Rủi ro thường gặp & cách xử lý

| Triệu chứng | Nguyên nhân khả dĩ | Cách xử lý |
|---|---|---|
| Hàm `calc_product_associations` trả về 0 dòng | `min_support` quá cao so với quy mô data, hoặc khung thời gian (`p_start_date`/`p_end_date`) không có đơn nào | Giảm ngưỡng, hoặc kiểm tra lại khung thời gian bằng `00_exploration.sql` |
| `model_hit_rate_at_5` thấp hơn baseline dù đã thử nhiều ngưỡng | Catalog quá đuôi dài (nhiều sản phẩm hiếm) khiến phần lớn đơn test rơi vào cold-start | Xem lại % đơn 1-sản-phẩm và phân bố support ở `00_exploration.sql`; cân nhắc gộp nhóm sản phẩm hoặc mở rộng cửa sổ dữ liệu training |
| Refresh job (Hangfire) chạy chậm dần theo thời gian | Bảng basket phình to vì không dùng rolling window, hoặc thiếu index | Kiểm tra `p_window_months` trong `refresh_product_associations`; `EXPLAIN ANALYZE` lại self-join trong `02_compute_function_dic.sql` |
| `product_associations` trống sau khi `CALL refresh_product_associations(...)` | Lỗi xảy ra giữa chừng — nhưng vì toàn bộ logic nằm trong 1 procedure không có `COMMIT` nội bộ, Postgres sẽ tự rollback cả `TRUNCATE` lẫn `INSERT` nếu có lỗi, nên bảng SẼ GIỮ NGUYÊN dữ liệu cũ, không bao giờ bị trống bất ngờ | Đọc log lỗi từ `RAISE NOTICE`/exception; sửa lỗi rồi `CALL` lại — an toàn để chạy lại nhiều lần |
| Team backend báo "sản phẩm mới không có gợi ý" | Đúng như thiết kế — sản phẩm mới/hiếm chưa đủ `min_support` (cold-start) | Đây không phải bug. Dùng query fallback trong `05_dotnet_dapper_queries.sql` (baseline top bán chạy) |

## 8. Ghi chú cho agent/dev tiếp theo

- **Idempotency**: mọi file đều an toàn khi chạy lại nhiều lần
  (`CREATE TABLE IF NOT EXISTS`, `CREATE OR REPLACE FUNCTION`,
  `DROP TABLE IF EXISTS` trước khi tạo lại bảng tạm). Không cần lo "chạy 2
  lần sẽ lỗi trùng".
- **Khi thêm file mới**: bắt buộc theo đúng template header ở mục 2, và
  cập nhật lại bảng ở mục 3 + sơ đồ thứ tự chạy.
- **Khi sửa ngưỡng `min_support` mặc định**: sửa ở đúng 1 chỗ — tham số
  gọi hàm trong `03_production_load_and_refresh.sql`, không sửa giá trị
  `DEFAULT` trong định nghĩa hàm (giữ `DEFAULT 5` làm điểm khởi đầu chuẩn
  cho người chạy lần đầu).
- **Không xoá `02_compute_function.sql` (v1)** cho tới khi báo cáo 1 trang
  đã hoàn thành và không còn cần so sánh hiệu năng v1 vs v2.