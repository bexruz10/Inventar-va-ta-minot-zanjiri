
SET search_path = scm;
SELECT setseed(0.42);

INSERT INTO snapshot_params VALUES (DATE '2026-12-15');

INSERT INTO categories (category_name) VALUES
 ('Electronics'),('Home & Kitchen'),('Office Supplies'),('Sports'),('Health & Beauty');

INSERT INTO warehouses (warehouse_name, city) VALUES
 ('WH-Central','Tashkent'),('WH-East','Samarkand'),('WH-North','Namangan');

INSERT INTO suppliers (supplier_name, country, lead_time_days_avg) VALUES
 ('Alpha Components','China',28),('Beta Trade','Turkey',14),('Gamma Logistics','Kazakhstan',9),
 ('Delta Supply','Germany',21),('Epsilon Goods','India',24),('Zeta Wholesale','Uzbekistan',5);

INSERT INTO products (sku, product_name, category_id, unit_cost, unit_price)
SELECT 'SKU-' || lpad(g::text,4,'0'),
       'Product ' || g,
       1 + (g % 5),
       c.cost,
       round((c.cost * (1.25 + random()*0.5))::numeric, 2)
FROM generate_series(1,40) g
CROSS JOIN LATERAL (SELECT round((5 + random()*95)::numeric, 2) AS cost) c;

INSERT INTO supplier_products (supplier_id, product_id, unit_cost, min_order_qty, lead_time_days)
SELECT s.supplier_id, p.product_id,
       round((p.unit_cost * (0.95 + random()*0.15))::numeric, 2),
       (ARRAY[20,50,100])[1 + floor(random()*3)::int],
       s.lead_time_days_avg + floor(random()*5)::int
FROM products p
JOIN suppliers s ON s.supplier_id IN ((p.product_id % 6) + 1, ((p.product_id + 2) % 6) + 1);

INSERT INTO customers (customer_name, region)
SELECT 'Customer ' || g,
       (ARRAY['Tashkent','Samarkand','Bukhara','Fergana','Namangan'])[1 + floor(random()*5)::int]
FROM generate_series(1,200) g;

INSERT INTO sales_orders (customer_id, warehouse_id, order_date, status)
SELECT 1 + floor(random()*200)::int,
       1 + floor(random()*3)::int,
       DATE '2025-01-01' + floor(random()*714)::int,
       CASE WHEN random() < 0.03 THEN 'CANCELLED' ELSE 'SHIPPED' END
FROM generate_series(1,15000);

INSERT INTO sales_order_items (order_id, product_id, qty, unit_price)
SELECT o.order_id, p.product_id, 1 + floor(random()*10)::int, p.unit_price
FROM sales_orders o
CROSS JOIN LATERAL (
    SELECT product_id, unit_price FROM products
    ORDER BY random() * product_id LIMIT 1 + (o.order_id % 3)
) p;

DELETE FROM sales_order_items i USING sales_orders o
WHERE o.order_id = i.order_id AND i.product_id % 4 = 0
  AND EXTRACT(month FROM o.order_date) BETWEEN 2 AND 9 AND random() < 0.75;

DELETE FROM sales_order_items i USING sales_orders o
WHERE o.order_id = i.order_id AND i.product_id % 7 = 0
  AND o.order_date < DATE '2026-01-01' AND random() < 0.5;

DELETE FROM sales_orders o
WHERE NOT EXISTS (SELECT 1 FROM sales_order_items i WHERE i.order_id = o.order_id);


WITH base AS (
    SELECT 1 + floor(random()*6)::int  AS supplier_id,
           1 + floor(random()*3)::int  AS warehouse_id,
           DATE '2025-01-01' + floor(random()*714)::int AS order_date,
           random() AS r_ontime,
           random() AS r_delay
    FROM generate_series(1,180)
), calc AS (
    SELECT b.supplier_id, b.warehouse_id, b.order_date,
           b.order_date + s.lead_time_days_avg AS expected_date,

           CASE WHEN b.r_ontime < 0.95 - 0.08*(b.supplier_id-1)
                THEN -floor(b.r_delay*2)::int          -- вовремя / на 1 день раньше
                ELSE 1 + floor(b.r_delay*12)::int      -- опоздание 1-12 дней
           END AS delay_days
    FROM base b JOIN suppliers s USING (supplier_id)
)
INSERT INTO purchase_orders (supplier_id, warehouse_id, order_date, expected_date, received_date, status)
SELECT supplier_id, warehouse_id, order_date, expected_date,
       CASE WHEN expected_date + delay_days <= (SELECT as_of_date FROM snapshot_params)
            THEN GREATEST(expected_date + delay_days, order_date) END,
       CASE WHEN expected_date + delay_days <= (SELECT as_of_date FROM snapshot_params)
            THEN 'RECEIVED' ELSE 'OPEN' END
FROM calc;


UPDATE purchase_orders SET status = 'OPEN', received_date = NULL
WHERE status = 'RECEIVED'
  AND expected_date BETWEEN (SELECT as_of_date FROM snapshot_params) - 25
                        AND (SELECT as_of_date FROM snapshot_params) - 1
  AND random() < 0.5;

INSERT INTO purchase_order_items (po_id, product_id, qty_ordered, unit_cost)
SELECT po.po_id, sp.product_id,
       50 + floor(random()*250)::int, sp.unit_cost
FROM purchase_orders po
CROSS JOIN LATERAL (
    SELECT product_id, unit_cost FROM supplier_products
    WHERE supplier_id = po.supplier_id ORDER BY random() * product_id LIMIT 4
) sp;


WITH tot AS (
    SELECT po.warehouse_id, poi.product_id, SUM(poi.qty_ordered) AS q
    FROM purchase_orders po JOIN purchase_order_items poi USING (po_id)
    WHERE po.status = 'RECEIVED' GROUP BY 1,2
), sold AS (
    SELECT so.warehouse_id, soi.product_id, SUM(soi.qty) AS q
    FROM sales_orders so JOIN sales_order_items soi USING (order_id)
    WHERE so.status = 'SHIPPED' GROUP BY 1,2
)
UPDATE purchase_order_items poi
SET qty_ordered = GREATEST(1, round(poi.qty_ordered * sold.q
                   * (0.8 + 0.3 * ((po.warehouse_id*7 + poi.product_id*13) % 10) / 10.0) / tot.q))::int
FROM purchase_orders po, tot, sold
WHERE po.po_id = poi.po_id
  AND tot.warehouse_id  = po.warehouse_id AND tot.product_id  = poi.product_id
  AND sold.warehouse_id = po.warehouse_id AND sold.product_id = poi.product_id;


UPDATE purchase_order_items poi
SET qty_received = CASE WHEN random() < 0.95 THEN qty_ordered
                        ELSE floor(qty_ordered * (0.7 + random()*0.3))::int END
FROM purchase_orders po
WHERE po.po_id = poi.po_id AND po.status = 'RECEIVED';

INSERT INTO stock_movements (warehouse_id, product_id, movement_date, movement_type, qty, reference)
SELECT po.warehouse_id, poi.product_id, po.received_date, 'RECEIPT', poi.qty_received, 'PO-' || po.po_id
FROM purchase_orders po JOIN purchase_order_items poi USING (po_id)
WHERE po.status = 'RECEIVED';

INSERT INTO stock_movements (warehouse_id, product_id, movement_date, movement_type, qty, reference)
SELECT so.warehouse_id, soi.product_id, so.order_date, 'ISSUE', -soi.qty, 'SO-' || so.order_id
FROM sales_orders so JOIN sales_order_items soi USING (order_id)
WHERE so.status = 'SHIPPED';

INSERT INTO stock_movements (warehouse_id, product_id, movement_date, movement_type, qty, reference)
WITH sold AS (
    SELECT warehouse_id, product_id, -SUM(qty) AS q FROM stock_movements
    WHERE movement_type = 'ISSUE' GROUP BY 1,2
), rec AS (
    SELECT warehouse_id, product_id, SUM(qty) AS q FROM stock_movements
    WHERE movement_type = 'RECEIPT' GROUP BY 1,2
)
SELECT w.warehouse_id, p.product_id, DATE '2024-12-31', 'OPENING',
       GREATEST(COALESCE(s.q,0) - COALESCE(r.q,0), 0)
       + CASE WHEN random() < 0.08 THEN 0 ELSE floor(COALESCE(s.q,0) * random() * 0.35)::int END,
       'OPENING'
FROM warehouses w CROSS JOIN products p
LEFT JOIN sold s ON s.warehouse_id = w.warehouse_id AND s.product_id = p.product_id
LEFT JOIN rec  r ON r.warehouse_id = w.warehouse_id AND r.product_id = p.product_id;


WITH bal AS (
    SELECT warehouse_id, product_id, SUM(qty)::int AS q FROM stock_movements GROUP BY 1,2
), dem AS (
    SELECT warehouse_id, product_id, -SUM(qty)::numeric / 714 AS d
    FROM stock_movements WHERE movement_type = 'ISSUE' GROUP BY 1,2
), lt AS (
    SELECT product_id, AVG(lead_time_days) AS lt FROM supplier_products GROUP BY 1
)
INSERT INTO inventory (warehouse_id, product_id, qty_on_hand, reorder_point, safety_stock)
SELECT b.warehouse_id, b.product_id, b.q,
       ceil(COALESCE(d.d,0) * (lt.lt + 7))::int,     
       ceil(COALESCE(d.d,0) * 7)::int                
FROM bal b
JOIN lt USING (product_id)
LEFT JOIN dem d ON d.warehouse_id = b.warehouse_id AND d.product_id = b.product_id;

ANALYZE;
