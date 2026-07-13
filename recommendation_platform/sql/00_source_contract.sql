-- ============================================================
-- 00_source_contract.sql
-- NHIEM VU:   Tao schema recommendation va lop source adapter khong
--             sao chep du lieu nghiep vu. Cac procedure configure_* map
--             raw table cua tung he thong vao hai view contract chung.
-- INPUT:      Raw order va product table da co san trong database cong ty.
-- OUTPUT:     Schema recommendation, v_order_lines, v_products va hai
--             procedure configure source.
-- PHU THUOC:  Khong co. Chay truoc cac recommendation module SQL.
-- TRANG THAI: active
-- ============================================================

CREATE SCHEMA IF NOT EXISTS recommendation;

-- View rong giup cac function phia sau compile duoc truoc khi map source.
-- MVP refresh dung lai neu v_order_lines chua duoc cau hinh/co du lieu.
DO $$
BEGIN
    IF to_regclass('recommendation.v_order_lines') IS NULL THEN
        EXECUTE 'CREATE VIEW recommendation.v_order_lines AS SELECT
            NULL::text AS order_id, NULL::text AS product_id,
            NULL::text AS customer_id, NULL::numeric AS quantity,
            NULL::numeric AS unit_price, NULL::timestamptz AS ordered_at,
            NULL::boolean AS is_completed WHERE FALSE';
    END IF;
    IF to_regclass('recommendation.v_products') IS NULL THEN
        EXECUTE 'CREATE VIEW recommendation.v_products AS SELECT
            NULL::text AS product_id, NULL::text AS product_name,
            NULL::text AS image_url, NULL::boolean AS is_active WHERE FALSE';
    END IF;
    IF to_regclass('recommendation.v_behaviour_events') IS NULL THEN
        EXECUTE 'CREATE VIEW recommendation.v_behaviour_events AS SELECT
            NULL::text AS event_id, NULL::text AS customer_id,
            NULL::text AS session_id, NULL::text AS product_id,
            NULL::text AS event_type, NULL::timestamptz AS event_at,
            NULL::text AS source_page WHERE FALSE';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION recommendation.assert_source_column(
    p_source regclass,
    p_column name
)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_attribute
        WHERE attrelid = p_source
          AND attname = p_column
          AND attnum > 0
          AND NOT attisdropped
    ) THEN
        RAISE EXCEPTION 'Column % does not exist on source relation %', p_column, p_source;
    END IF;
END;
$$;

CREATE OR REPLACE PROCEDURE recommendation.configure_behaviour_source(
    p_source regclass,
    p_event_id_col name,
    p_customer_id_col name,
    p_session_id_col name,
    p_product_id_col name,
    p_event_type_col name,
    p_event_at_col name,
    p_source_page_col name DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE v_source_page_expression text := 'NULL::text';
BEGIN
    PERFORM recommendation.assert_source_column(p_source, p_event_id_col);
    PERFORM recommendation.assert_source_column(p_source, p_session_id_col);
    PERFORM recommendation.assert_source_column(p_source, p_product_id_col);
    PERFORM recommendation.assert_source_column(p_source, p_event_type_col);
    PERFORM recommendation.assert_source_column(p_source, p_event_at_col);
    IF p_customer_id_col IS NOT NULL THEN
        PERFORM recommendation.assert_source_column(p_source, p_customer_id_col);
    END IF;
    IF p_source_page_col IS NOT NULL THEN
        PERFORM recommendation.assert_source_column(p_source, p_source_page_col);
        v_source_page_expression := format('%I::text', p_source_page_col);
    END IF;
    EXECUTE format(
        'CREATE OR REPLACE VIEW recommendation.v_behaviour_events AS
         SELECT DISTINCT ON (%1$I::text)
            NULLIF(%1$I::text, '''') AS event_id,
            %2$s AS customer_id,
            NULLIF(%3$I::text, '''') AS session_id,
            NULLIF(%4$I::text, '''') AS product_id,
            LOWER(NULLIF(%5$I::text, '''')) AS event_type,
            %6$I::timestamptz AS event_at,
            %7$s AS source_page
         FROM %8$s
         WHERE NULLIF(%1$I::text, '''') IS NOT NULL
           AND NULLIF(%3$I::text, '''') IS NOT NULL
           AND NULLIF(%4$I::text, '''') IS NOT NULL
           AND %6$I IS NOT NULL
         ORDER BY %1$I::text, %6$I DESC',
        p_event_id_col,
        CASE WHEN p_customer_id_col IS NULL THEN 'NULL::text'
             ELSE format('NULLIF(%I::text, '''')', p_customer_id_col) END,
        p_session_id_col,
        p_product_id_col,
        p_event_type_col,
        p_event_at_col,
        v_source_page_expression,
        p_source
    );
END;
$$;

-- Application/DBA may replace this view to include inventory, tenant or legal
-- rules. The default contract only excludes inactive catalog products.
CREATE OR REPLACE VIEW recommendation.v_eligible_products AS
SELECT product_id, product_name, image_url
FROM recommendation.v_products
WHERE is_active;

-- Map raw order-line table. ID duoc chuyen sang text de module dung duoc
-- voi bigint, UUID va string ID ma khong can sua thuat toan.
-- p_completed_col la optional: NULL nghia la source da chi chua don hop le.
-- Neu cot la status text, truyen p_completed_values (vi du ARRAY['paid',
-- 'completed', 'delivered']); neu khong truyen, cot duoc doc nhu boolean.
-- Xoa overload 8 tham so cua ban migration cu. CREATE OR REPLACE khong xoa
-- procedure khi signature thay doi, nen can lam ro de CALL 7 tham so khong
-- bi ambiguous tren database da tung cai module.
DROP PROCEDURE IF EXISTS recommendation.configure_order_source(
    regclass, name, name, name, name, name, name, name
);
CREATE OR REPLACE PROCEDURE recommendation.configure_order_source(
    p_source          regclass,
    p_order_id_col    name,
    p_product_id_col  name,
    p_customer_id_col name,
    p_quantity_col    name,
    p_unit_price_col  name,
    p_ordered_at_col   name,
    p_completed_col    name DEFAULT NULL,
    p_completed_values text[] DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_completed_expression text;
BEGIN
    PERFORM recommendation.assert_source_column(p_source, p_order_id_col);
    PERFORM recommendation.assert_source_column(p_source, p_product_id_col);
    PERFORM recommendation.assert_source_column(p_source, p_customer_id_col);
    PERFORM recommendation.assert_source_column(p_source, p_quantity_col);
    PERFORM recommendation.assert_source_column(p_source, p_unit_price_col);
    PERFORM recommendation.assert_source_column(p_source, p_ordered_at_col);

    IF p_completed_col IS NULL THEN
        v_completed_expression := 'TRUE';
    ELSIF p_completed_values IS NULL THEN
        PERFORM recommendation.assert_source_column(p_source, p_completed_col);
        v_completed_expression := format('COALESCE(%I::boolean, FALSE)', p_completed_col);
    ELSE
        PERFORM recommendation.assert_source_column(p_source, p_completed_col);
        v_completed_expression := format(
            'LOWER(COALESCE(%I::text, '''')) = ANY (%L::text[])',
            p_completed_col,
            p_completed_values::text
        );
    END IF;

    EXECUTE format(
        'CREATE OR REPLACE VIEW recommendation.v_order_lines AS
         SELECT
            NULLIF(%1$I::text, '''') AS order_id,
            NULLIF(%2$I::text, '''') AS product_id,
            NULLIF(%3$I::text, '''') AS customer_id,
            %4$I::numeric AS quantity,
            %5$I::numeric AS unit_price,
            %6$I::timestamptz AS ordered_at,
            %7$s AS is_completed
         FROM %8$s',
        p_order_id_col,
        p_product_id_col,
        p_customer_id_col,
        p_quantity_col,
        p_unit_price_col,
        p_ordered_at_col,
        v_completed_expression,
        p_source
    );
END;
$$;

-- Catalog la optional cho logic, nhung nen map de API hien thi ten/anh.
CREATE OR REPLACE PROCEDURE recommendation.configure_product_source(
    p_source           regclass,
    p_product_id_col   name,
    p_product_name_col name,
    p_image_url_col    name DEFAULT NULL,
    p_active_col       name DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_image_expression text := 'NULL::text';
    v_active_expression text := 'TRUE';
BEGIN
    PERFORM recommendation.assert_source_column(p_source, p_product_id_col);
    PERFORM recommendation.assert_source_column(p_source, p_product_name_col);

    IF p_image_url_col IS NOT NULL THEN
        PERFORM recommendation.assert_source_column(p_source, p_image_url_col);
        v_image_expression := format('%I::text', p_image_url_col);
    END IF;

    IF p_active_col IS NOT NULL THEN
        PERFORM recommendation.assert_source_column(p_source, p_active_col);
        v_active_expression := format('COALESCE(%I::boolean, FALSE)', p_active_col);
    END IF;

    EXECUTE format(
        'CREATE OR REPLACE VIEW recommendation.v_products AS
         SELECT DISTINCT ON (%1$I::text)
            NULLIF(%1$I::text, '''') AS product_id,
            %2$I::text AS product_name,
            %3$s AS image_url,
            %4$s AS is_active
         FROM %5$s
         WHERE NULLIF(%1$I::text, '''') IS NOT NULL
         ORDER BY %1$I::text',
        p_product_id_col,
        p_product_name_col,
        v_image_expression,
        v_active_expression,
        p_source
    );
END;
$$;

-- DEMO/LAB ONLY. Production khong chay doan nay: map sang raw table that
-- cua cong ty bang configure_order_source/configure_product_source ben tren.
-- CALL recommendation.configure_order_source(
--     'public.order_lines'::regclass,
--     'order_id', 'product_id', 'customer_id', 'quantity', 'price', 'created_date'
-- );
-- CALL recommendation.configure_product_source(
--     'public.product_catalog'::regclass,
--     'product_id', 'product_name', 'image_url'
-- );
