-- ============================================================
-- 00_create_mock_data.sql
-- NHIỆM VỤ:   Tạo dữ liệu giả lập để test pipeline FBT khi chưa có dữ liệu thật.
-- INPUT:      PostgreSQL 16+.
-- OUTPUT:     Schema mock_data với orders, order_items, product_catalog,
--             clinics và summary kiểm tra nhanh.
-- PHỤ THUỘC:  Không có.
-- TRẠNG THÁI: active
-- ============================================================

DROP SCHEMA IF EXISTS mock_data CASCADE;
CREATE SCHEMA mock_data;
SET search_path TO mock_data, public;

CREATE TABLE clinics (
    clinic_id   INT PRIMARY KEY,
    clinic_name TEXT NOT NULL,
    city        TEXT NOT NULL
);

CREATE TABLE product_catalog (
    product_id   INT PRIMARY KEY,
    product_name TEXT NOT NULL,
    category     TEXT NOT NULL
);

CREATE TABLE orders (
    order_id   INT PRIMARY KEY,
    clinic_id  INT NOT NULL REFERENCES clinics(clinic_id),
    created_at TIMESTAMPTZ NOT NULL
);

CREATE TABLE order_items (
    order_id   INT NOT NULL REFERENCES orders(order_id),
    product_id INT NOT NULL REFERENCES product_catalog(product_id),
    quantity   INT NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (order_id, product_id)
);

INSERT INTO clinics (clinic_id, clinic_name, city)
SELECT
    clinic_id,
    'Clinic ' || clinic_id AS clinic_name,
    (ARRAY['Ho Chi Minh', 'Ha Noi', 'Da Nang', 'Can Tho', 'Hai Phong'])
        [1 + ((clinic_id - 1) % 5)] AS city
FROM generate_series(1, 60) AS clinic_id;

INSERT INTO product_catalog (product_id, product_name, category) VALUES
    (101, 'Composite resin universal', 'Restorative'),
    (102, 'Dental bonding agent', 'Restorative'),
    (103, 'Etching gel', 'Restorative'),
    (104, 'Curing light tip cover', 'Restorative'),
    (105, 'Finishing disc', 'Restorative'),
    (201, 'Dental needle 30G', 'Anesthesia'),
    (202, 'Local anesthetic cartridge', 'Anesthesia'),
    (203, 'Topical anesthetic gel', 'Anesthesia'),
    (204, 'Aspirating syringe accessory', 'Anesthesia'),
    (301, 'Endodontic file set', 'Endodontics'),
    (302, 'Sodium hypochlorite irrigant', 'Endodontics'),
    (303, 'Paper point assorted', 'Endodontics'),
    (304, 'Gutta percha point', 'Endodontics'),
    (401, 'Impression material VPS', 'Impression'),
    (402, 'Tray adhesive', 'Impression'),
    (403, 'Disposable impression tray', 'Impression'),
    (404, 'Bite registration material', 'Impression'),
    (501, 'Prophy paste', 'Hygiene'),
    (502, 'Prophy brush', 'Hygiene'),
    (503, 'Fluoride varnish', 'Hygiene'),
    (601, 'Nitrile gloves', 'Infection control'),
    (602, 'Surgical mask', 'Infection control'),
    (603, 'Surface disinfectant', 'Infection control'),
    (604, 'Sterilization pouch', 'Infection control'),
    (701, 'Cotton roll', 'Consumable'),
    (702, 'Saliva ejector', 'Consumable'),
    (703, 'Disposable bib', 'Consumable'),
    (801, 'Rare implant drill stop', 'Long-tail'),
    (802, 'Rare pediatric matrix band', 'Long-tail'),
    (803, 'Rare orthodontic separator', 'Long-tail');

-- 1,000 orders from 2025-01-01 to mid-2026. The default cutoff in
-- 04_evaluation_hitrate.sql ('2026-04-01') leaves both train and test data.
INSERT INTO orders (order_id, clinic_id, created_at)
SELECT
    order_id,
    1 + ((order_id * 17) % 60) AS clinic_id,
    TIMESTAMPTZ '2025-01-01 08:00:00+07'
        + (order_id - 1) * INTERVAL '13 hours' AS created_at
FROM generate_series(1, 1000) AS order_id;

-- Deterministic baskets with intentional FBT patterns:
-- restorative, anesthesia, endodontics, impression, hygiene, and infection control.
-- Some single-item and long-tail orders are included to test filtering/noise.
WITH candidates AS (
    -- Restorative baskets: composite -> bonding/etching/finishing.
    SELECT order_id, 101 AS product_id, 1 + (order_id % 3) AS quantity
    FROM orders WHERE order_id % 10 IN (0, 1)
    UNION ALL
    SELECT order_id, 102, 1 FROM orders WHERE order_id % 10 IN (0, 1) AND order_id % 100 <> 1
    UNION ALL
    SELECT order_id, 103, 1 FROM orders WHERE order_id % 10 IN (0, 1) AND order_id % 5 <> 1
    UNION ALL
    SELECT order_id, 104, 1 FROM orders WHERE order_id % 10 IN (0, 1) AND order_id % 4 = 0
    UNION ALL
    SELECT order_id, 105, 2 FROM orders WHERE order_id % 10 IN (0, 1) AND order_id % 3 = 0

    -- Anesthesia baskets: needle -> anesthetic cartridge/topical gel.
    UNION ALL
    SELECT order_id, 201, 2 FROM orders WHERE order_id % 10 IN (2, 3)
    UNION ALL
    SELECT order_id, 202, 2 FROM orders WHERE order_id % 10 IN (2, 3) AND order_id % 100 <> 2
    UNION ALL
    SELECT order_id, 203, 1 FROM orders WHERE order_id % 10 IN (2, 3) AND order_id % 4 <> 2
    UNION ALL
    SELECT order_id, 204, 1 FROM orders WHERE order_id % 10 IN (2, 3) AND order_id % 6 = 0

    -- Endodontic baskets: file -> irrigant/paper point/gutta percha.
    UNION ALL
    SELECT order_id, 301, 1 FROM orders WHERE order_id % 10 IN (4, 5)
    UNION ALL
    SELECT order_id, 302, 1 FROM orders WHERE order_id % 10 IN (4, 5) AND order_id % 100 <> 4
    UNION ALL
    SELECT order_id, 303, 1 FROM orders WHERE order_id % 10 IN (4, 5) AND order_id % 5 <> 4
    UNION ALL
    SELECT order_id, 304, 1 FROM orders WHERE order_id % 10 IN (4, 5) AND order_id % 3 = 0

    -- Impression baskets: VPS -> adhesive/tray/bite registration.
    UNION ALL
    SELECT order_id, 401, 1 FROM orders WHERE order_id % 10 IN (6, 7)
    UNION ALL
    SELECT order_id, 402, 1 FROM orders WHERE order_id % 10 IN (6, 7) AND order_id % 100 <> 6
    UNION ALL
    SELECT order_id, 403, 1 FROM orders WHERE order_id % 10 IN (6, 7) AND order_id % 5 <> 2
    UNION ALL
    SELECT order_id, 404, 1 FROM orders WHERE order_id % 10 IN (6, 7) AND order_id % 4 = 0

    -- Hygiene baskets.
    UNION ALL
    SELECT order_id, 501, 1 FROM orders WHERE order_id % 10 = 8
    UNION ALL
    SELECT order_id, 502, 2 FROM orders WHERE order_id % 10 = 8 AND order_id % 100 <> 8
    UNION ALL
    SELECT order_id, 503, 1 FROM orders WHERE order_id % 10 = 8 AND order_id % 3 <> 2

    -- Infection-control baskets.
    UNION ALL
    SELECT order_id, 601, 4 FROM orders WHERE order_id % 10 = 9
    UNION ALL
    SELECT order_id, 602, 3 FROM orders WHERE order_id % 10 = 9 AND order_id % 100 <> 9
    UNION ALL
    SELECT order_id, 603, 1 FROM orders WHERE order_id % 10 = 9 AND order_id % 4 <> 1
    UNION ALL
    SELECT order_id, 604, 1 FROM orders WHERE order_id % 10 = 9 AND order_id % 5 = 4

    -- High-frequency consumables, intentionally broad but not perfectly predictive.
    UNION ALL
    SELECT order_id, 701, 5 FROM orders WHERE order_id % 2 = 0
    UNION ALL
    SELECT order_id, 702, 4 FROM orders WHERE order_id % 3 = 0
    UNION ALL
    SELECT order_id, 703, 5 FROM orders WHERE order_id % 4 = 0

    -- A few long-tail/noisy items to exercise min_support filtering.
    UNION ALL
    SELECT order_id, 801, 1 FROM orders WHERE order_id IN (37, 211, 509, 887)
    UNION ALL
    SELECT order_id, 802, 1 FROM orders WHERE order_id IN (73, 307, 661)
    UNION ALL
    SELECT order_id, 803, 1 FROM orders WHERE order_id IN (149, 431)
)
INSERT INTO order_items (order_id, product_id, quantity)
SELECT DISTINCT order_id, product_id, quantity
FROM candidates;

-- Quick sanity checks.
SELECT
    (SELECT COUNT(*) FROM orders) AS total_orders,
    (SELECT COUNT(*) FROM order_items) AS total_order_lines,
    (SELECT COUNT(DISTINCT product_id) FROM order_items) AS total_products,
    (SELECT MIN(created_at) FROM orders) AS first_order_at,
    (SELECT MAX(created_at) FROM orders) AS last_order_at;

WITH basket_size AS (
    SELECT order_id, COUNT(*) AS n_products
    FROM order_items
    GROUP BY order_id
)
SELECT
    n_products,
    COUNT(*) AS num_orders
FROM basket_size
GROUP BY n_products
ORDER BY n_products;

SELECT
    oi.product_id,
    pc.product_name,
    COUNT(DISTINCT oi.order_id) AS order_count
FROM order_items oi
JOIN product_catalog pc ON pc.product_id = oi.product_id
GROUP BY oi.product_id, pc.product_name
ORDER BY order_count DESC, oi.product_id
LIMIT 20;
