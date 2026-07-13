\set ON_ERROR_STOP on
\pset pager off

\echo 'FBT rolling temporal evaluation'
SELECT 5 AS min_support, *
FROM recommendation.evaluate_rolling_windows(4, 5, 0.15)
UNION ALL
SELECT 15 AS min_support, *
FROM recommendation.evaluate_rolling_windows(4, 15, 0.15)
ORDER BY min_support, window_number;

\echo 'FBT association integrity'
SELECT *
FROM recommendation.validate_fbt_integrity(
    (SELECT MIN(ordered_at) FROM recommendation.v_order_lines WHERE is_completed),
    (SELECT MAX(ordered_at) + interval '1 microsecond' FROM recommendation.v_order_lines WHERE is_completed),
    15
);
