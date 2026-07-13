-- ============================================================
-- 06_scheduler_and_operations.sql
-- NHIEM VU:   Cung cap query van hanh va huong dan scheduler cho feature.
-- INPUT:      recommendation.refresh_runs, refresh_fbt_mvp(...).
-- OUTPUT:     v_refresh_health; mau lenh cho app scheduler/pg_cron.
-- PHU THUOC:  01_feature_tables.sql, 03_refresh.sql.
-- TRANG THAI: active
-- ============================================================

CREATE OR REPLACE VIEW recommendation.v_refresh_health AS
SELECT
    rr.refresh_run_id,
    rr.finished_at AS last_success_at,
    rr.window_start,
    rr.window_end,
    rr.min_support,
    rr.min_confidence,
    rr.association_count,
    rr.customer_reco_count,
    now() - rr.finished_at AS age_since_last_success,
    CASE
        WHEN rr.finished_at >= now() - interval '30 hours' THEN 'healthy'
        ELSE 'stale'
    END AS refresh_health
FROM recommendation.refresh_runs rr
ORDER BY rr.finished_at DESC
LIMIT 1;

-- Scheduler cua ung dung (khuyen nghi): goi cau nay moi dem, SAU khi raw
-- orders da dong bo xong. Scheduler phai coi SQL exception la job failure,
-- retry co gioi han va gui alert neu that bai.
--
-- CALL recommendation.refresh_fbt_mvp(18, 5, 0.15, interval '36 hours');
--
-- pg_cron la tuy chon. DBA phai cai/cho phep extension truoc; file nay KHONG
-- tu CREATE EXTENSION vi day la quyet dinh ha tang va thuong can superuser.
-- Sau khi duoc DBA chap thuan, dang ky mot lan bang:
--
-- SELECT cron.schedule(
--   'recommendation-nightly-refresh',
--   '30 2 * * *',
--   $$CALL recommendation.refresh_fbt_mvp(18, 5, 0.15, interval '36 hours');$$
-- );
--
-- Kiem tra sau job:
-- SELECT * FROM recommendation.v_refresh_health;
