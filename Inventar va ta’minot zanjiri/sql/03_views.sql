
SET search_path = scm;

CREATE OR REPLACE VIEW v_inventory_status AS
WITH d90 AS (
    SELECT m.warehouse_id, m.product_id, SUM(-m.qty)::numeric / 90 AS avg_daily_90d
    FROM stock_movements m CROSS JOIN snapshot_params sp
    WHERE m.movement_type = 'ISSUE'
      AND m.movement_date >  sp.as_of_date - 90
      AND m.movement_date <= sp.as_of_date
    GROUP BY 1,2
)
SELECT i.warehouse_id, w.warehouse_name, i.product_id, p.sku, p.product_name,
       c.category_name, i.qty_on_hand, i.reorder_point, i.safety_stock,
       ROUND(COALESCE(d.avg_daily_90d,0), 2)                           AS avg_daily_90d,
       ROUND(i.qty_on_hand / NULLIF(d.avg_daily_90d,0), 1)             AS days_of_cover,
       ROUND(i.qty_on_hand * p.unit_cost, 2)                           AS stock_value,
       CASE WHEN i.qty_on_hand = 0                      THEN 'STOCKOUT'
            WHEN i.qty_on_hand <  i.safety_stock        THEN 'CRITICAL'
            WHEN i.qty_on_hand <= i.reorder_point       THEN 'REORDER'
            WHEN d.avg_daily_90d IS NULL                THEN 'NO_DEMAND'
            WHEN i.qty_on_hand / d.avg_daily_90d > 180  THEN 'OVERSTOCK'
            ELSE 'OK' END                                              AS stock_status
FROM inventory i
JOIN warehouses  w ON w.warehouse_id = i.warehouse_id
JOIN products    p ON p.product_id   = i.product_id
JOIN categories  c ON c.category_id  = p.category_id
LEFT JOIN d90    d ON d.warehouse_id = i.warehouse_id AND d.product_id = i.product_id;


CREATE OR REPLACE VIEW v_monthly_demand AS
SELECT soi.product_id,
       date_trunc('month', so.order_date)::date AS month,
       SUM(soi.qty)                             AS units,
       SUM(soi.qty * soi.unit_price)            AS revenue
FROM sales_orders so JOIN sales_order_items soi USING (order_id)
WHERE so.status = 'SHIPPED'
GROUP BY 1,2;


CREATE OR REPLACE VIEW v_abc_xyz AS
WITH rev AS (
    SELECT product_id, SUM(revenue) AS revenue FROM v_monthly_demand GROUP BY 1
), abc AS (
    SELECT product_id, revenue,
           revenue / SUM(revenue) OVER ()                                         AS share,
           SUM(revenue) OVER (ORDER BY revenue DESC, product_id) / SUM(revenue) OVER () AS cum_share
    FROM rev
), xyz AS (
    SELECT product_id, AVG(units) AS mean_units, STDDEV_SAMP(units) AS sd_units,
           STDDEV_SAMP(units) / NULLIF(AVG(units),0) AS cv
    FROM v_monthly_demand GROUP BY 1
)
SELECT p.product_id, p.sku, p.product_name, a.revenue,
       ROUND(a.share*100, 2)      AS revenue_share_pct,
       ROUND(a.cum_share*100, 2)  AS cum_share_pct,
       CASE WHEN a.cum_share - a.share < 0.80 THEN 'A'
            WHEN a.cum_share - a.share < 0.95 THEN 'B' ELSE 'C' END AS abc_class,
       ROUND(x.cv, 3)             AS demand_cv,
       CASE WHEN x.cv < 0.25 THEN 'X' WHEN x.cv < 0.50 THEN 'Y' ELSE 'Z' END AS xyz_class
FROM abc a JOIN xyz x USING (product_id) JOIN products p USING (product_id);

CREATE OR REPLACE VIEW v_supplier_scorecard AS
WITH po_level AS (
    SELECT po.po_id, po.supplier_id,
           (po.received_date <= po.expected_date)           AS on_time,
           (SUM(poi.qty_received) >= SUM(poi.qty_ordered))  AS in_full,
           (po.received_date - po.expected_date)            AS delay_days,
           SUM(poi.qty_ordered)  AS qty_ordered,
           SUM(poi.qty_received) AS qty_received,
           SUM(poi.qty_received * poi.unit_cost) AS spend
    FROM purchase_orders po JOIN purchase_order_items poi USING (po_id)
    WHERE po.status = 'RECEIVED'
    GROUP BY po.po_id
)
SELECT s.supplier_id, s.supplier_name, s.country,
       COUNT(*)                                              AS received_pos,
       ROUND(100.0 * AVG(on_time::int), 1)                   AS on_time_pct,
       ROUND(100.0 * AVG(in_full::int), 1)                   AS in_full_pct,
       ROUND(100.0 * AVG((on_time AND in_full)::int), 1)     AS otif_pct,
       ROUND(AVG(delay_days), 2)                             AS avg_delay_days,
       ROUND(100.0 * SUM(qty_received) / SUM(qty_ordered), 1) AS fill_rate_pct,
       ROUND(SUM(spend), 0)                                  AS total_spend
FROM po_level pl JOIN suppliers s USING (supplier_id)
GROUP BY s.supplier_id, s.supplier_name, s.country;
