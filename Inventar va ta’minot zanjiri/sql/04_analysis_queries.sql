
SET search_path = scm;

WITH inv AS (
    SELECT SUM(stock_value) AS stock_value,
           COUNT(*) FILTER (WHERE stock_status = 'STOCKOUT')              AS stockouts,
           COUNT(*) FILTER (WHERE stock_status IN ('CRITICAL','REORDER')) AS below_rop,
           COUNT(*) FILTER (WHERE stock_status = 'OVERSTOCK')             AS overstock,
           COUNT(*)                                                       AS positions
    FROM v_inventory_status
), ttm AS (
    SELECT SUM(soi.qty * soi.unit_price) AS revenue,
           SUM(soi.qty * p.unit_cost)    AS cogs
    FROM sales_orders so
    JOIN sales_order_items soi USING (order_id)
    JOIN products p USING (product_id)
    CROSS JOIN snapshot_params sp
    WHERE so.status = 'SHIPPED' AND so.order_date > sp.as_of_date - 365
)
SELECT ROUND(inv.stock_value)                          AS stock_value,
       inv.positions, inv.stockouts, inv.below_rop, inv.overstock,
       ROUND(100.0 * inv.stockouts / inv.positions, 1) AS stockout_rate_pct,
       ROUND(ttm.revenue)                              AS revenue_ttm,
       ROUND(100.0 * (ttm.revenue - ttm.cogs) / ttm.revenue, 1) AS gross_margin_pct,
       (SELECT ROUND(AVG(otif_pct),1) FROM v_supplier_scorecard) AS avg_supplier_otif_pct
FROM inv, ttm;


SELECT warehouse_name,
       COUNT(*) FILTER (WHERE stock_status = 'STOCKOUT')  AS stockout,
       COUNT(*) FILTER (WHERE stock_status = 'CRITICAL')  AS critical,
       COUNT(*) FILTER (WHERE stock_status = 'REORDER')   AS reorder,
       COUNT(*) FILTER (WHERE stock_status = 'OK')        AS ok,
       COUNT(*) FILTER (WHERE stock_status = 'OVERSTOCK') AS overstock,
       ROUND(SUM(stock_value))                            AS stock_value
FROM v_inventory_status
GROUP BY warehouse_name
ORDER BY warehouse_name;


SELECT s.warehouse_name, s.sku, s.stock_status, s.qty_on_hand, s.reorder_point,
       s.days_of_cover,
       ROUND(s.avg_daily_90d * 30 * p.unit_price) AS revenue_at_risk_30d
FROM v_inventory_status s
JOIN products p USING (product_id)
WHERE s.stock_status IN ('STOCKOUT','CRITICAL')
ORDER BY revenue_at_risk_30d DESC
LIMIT 15;


SELECT abc_class, xyz_class,
       COUNT(*)                                   AS skus,
       ROUND(SUM(revenue_share_pct), 1)           AS revenue_share_pct
FROM v_abc_xyz
GROUP BY abc_class, xyz_class
ORDER BY abc_class, xyz_class;


WITH months AS (
    SELECT LEAST((gs + INTERVAL '1 month - 1 day')::date, sp.as_of_date) AS month_end
    FROM snapshot_params sp,
         generate_series(date_trunc('month', sp.as_of_date - INTERVAL '11 months'),
                         date_trunc('month', sp.as_of_date), INTERVAL '1 month') gs
), month_end_value AS (
    SELECT me.month_end, p.category_id, SUM(m.qty * p.unit_cost) AS inv_value
    FROM months me
    JOIN stock_movements m ON m.movement_date <= me.month_end
    JOIN products p USING (product_id)
    GROUP BY me.month_end, p.category_id
), avg_inv AS (
    SELECT category_id, AVG(inv_value) AS avg_inventory FROM month_end_value GROUP BY 1
), cogs AS (
    SELECT p.category_id, SUM(-m.qty * p.unit_cost) AS cogs_ttm
    FROM stock_movements m JOIN products p USING (product_id)
    CROSS JOIN snapshot_params sp
    WHERE m.movement_type = 'ISSUE' AND m.movement_date > sp.as_of_date - 365
    GROUP BY 1
)
SELECT c.category_name,
       ROUND(a.avg_inventory)                         AS avg_inventory_value,
       ROUND(g.cogs_ttm)                              AS cogs_ttm,
       ROUND(g.cogs_ttm / a.avg_inventory, 2)         AS turnover,
       ROUND(365 * a.avg_inventory / g.cogs_ttm, 0)   AS days_inventory_outstanding
FROM avg_inv a JOIN cogs g USING (category_id) JOIN categories c USING (category_id)
ORDER BY turnover DESC;


SELECT supplier_name, country, received_pos, otif_pct, on_time_pct, in_full_pct,
       avg_delay_days, fill_rate_pct,
       ROUND(0.5*otif_pct + 0.3*fill_rate_pct + 0.2*GREATEST(0, 100 - 10*GREATEST(avg_delay_days,0)), 1) AS score,
       RANK() OVER (ORDER BY 0.5*otif_pct + 0.3*fill_rate_pct
                             + 0.2*GREATEST(0, 100 - 10*GREATEST(avg_delay_days,0)) DESC) AS rnk
FROM v_supplier_scorecard
ORDER BY rnk;

SELECT po.po_id, s.supplier_name, w.warehouse_name, po.order_date, po.expected_date,
       sp.as_of_date - po.expected_date          AS days_overdue,
       SUM(poi.qty_ordered)                      AS units_pending,
       ROUND(SUM(poi.qty_ordered * poi.unit_cost)) AS value_pending
FROM purchase_orders po
JOIN purchase_order_items poi USING (po_id)
JOIN suppliers  s USING (supplier_id)
JOIN warehouses w USING (warehouse_id)
CROSS JOIN snapshot_params sp
WHERE po.status = 'OPEN' AND po.expected_date < sp.as_of_date
GROUP BY po.po_id, s.supplier_name, w.warehouse_name, po.order_date, po.expected_date, sp.as_of_date
ORDER BY days_overdue DESC;

WITH top5 AS (
    SELECT product_id FROM v_abc_xyz ORDER BY revenue DESC LIMIT 5
)
SELECT p.sku, d.month, d.units,
       ROUND(AVG(d.units) OVER (PARTITION BY d.product_id ORDER BY d.month
                                ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 1) AS units_ma3,
       ROUND(100.0 * (d.units - LAG(d.units) OVER w) / NULLIF(LAG(d.units) OVER w, 0), 1) AS mom_pct
FROM v_monthly_demand d
JOIN top5 USING (product_id)
JOIN products p USING (product_id)
CROSS JOIN snapshot_params sp
WHERE d.month < date_trunc('month', sp.as_of_date)   
WINDOW w AS (PARTITION BY d.product_id ORDER BY d.month)
ORDER BY p.sku, d.month;

SELECT v.warehouse_name, v.sku, v.stock_status, v.qty_on_hand, v.avg_daily_90d, v.days_of_cover,
       GREATEST(v.qty_on_hand - CEIL(90 * v.avg_daily_90d), 0)                  AS excess_units,
       ROUND(GREATEST(v.qty_on_hand - CEIL(90 * v.avg_daily_90d), 0) * p.unit_cost) AS excess_value
FROM v_inventory_status v
JOIN products p USING (product_id)
WHERE v.stock_status IN ('OVERSTOCK','NO_DEMAND')
ORDER BY excess_value DESC
LIMIT 15;

WITH annual AS (
    SELECT m.warehouse_id, m.product_id, SUM(-m.qty) AS annual_units
    FROM stock_movements m CROSS JOIN snapshot_params sp
    WHERE m.movement_type = 'ISSUE' AND m.movement_date > sp.as_of_date - 365
    GROUP BY 1,2
), best_supplier AS (
    SELECT DISTINCT ON (product_id) product_id, supplier_id, unit_cost, min_order_qty, lead_time_days
    FROM supplier_products ORDER BY product_id, unit_cost, lead_time_days
)
SELECT s.warehouse_name, s.sku, s.stock_status, s.qty_on_hand, s.reorder_point,
       su.supplier_name, b.lead_time_days,
       CEIL(GREATEST(SQRT(2 * a.annual_units * 50 / (0.20 * b.unit_cost)), b.min_order_qty)) AS recommended_order_qty,
       ROUND(CEIL(GREATEST(SQRT(2 * a.annual_units * 50 / (0.20 * b.unit_cost)), b.min_order_qty)) * b.unit_cost) AS order_value
FROM v_inventory_status s
JOIN annual a USING (warehouse_id, product_id)
JOIN best_supplier b USING (product_id)
JOIN suppliers su ON su.supplier_id = b.supplier_id
WHERE s.stock_status IN ('STOCKOUT','CRITICAL','REORDER')
ORDER BY CASE s.stock_status WHEN 'STOCKOUT' THEN 1 WHEN 'CRITICAL' THEN 2 ELSE 3 END,
         order_value DESC
LIMIT 25;

WITH sku AS (
    SELECT p.product_id, p.sku, c.category_name,
           SUM(soi.qty * soi.unit_price)               AS revenue,
           SUM(soi.qty * (soi.unit_price - p.unit_cost)) AS gross_profit
    FROM sales_orders so
    JOIN sales_order_items soi USING (order_id)
    JOIN products p USING (product_id)
    JOIN categories c USING (category_id)
    WHERE so.status = 'SHIPPED'
    GROUP BY p.product_id, p.sku, c.category_name
)
SELECT * FROM (
    SELECT category_name, sku, ROUND(revenue) AS revenue, ROUND(gross_profit) AS gross_profit,
           ROUND(100.0 * gross_profit / revenue, 1) AS margin_pct,
           DENSE_RANK() OVER (PARTITION BY category_name ORDER BY gross_profit DESC) AS rank_in_category
    FROM sku
) t
WHERE rank_in_category <= 3
ORDER BY category_name, rank_in_category;

WITH cust AS (
    SELECT so.customer_id, SUM(soi.qty * soi.unit_price) AS revenue
    FROM sales_orders so JOIN sales_order_items soi USING (order_id)
    WHERE so.status = 'SHIPPED' GROUP BY 1
)
SELECT decile, COUNT(*) AS customers, ROUND(SUM(revenue)) AS revenue,
       ROUND(100.0 * SUM(revenue) / SUM(SUM(revenue)) OVER (), 1) AS revenue_share_pct
FROM (SELECT revenue, NTILE(10) OVER (ORDER BY revenue DESC) AS decile FROM cust) t
GROUP BY decile ORDER BY decile;

SELECT s.supplier_name,
       s.lead_time_days_avg                                              AS promised_days,
       ROUND(AVG(po.received_date - po.order_date), 1)                   AS avg_actual_days,
       PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY po.received_date - po.order_date) AS median_days,
       PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY po.received_date - po.order_date) AS p90_days,
       ROUND(STDDEV_SAMP(po.received_date - po.order_date), 2)           AS stddev_days
FROM purchase_orders po JOIN suppliers s USING (supplier_id)
WHERE po.status = 'RECEIVED'
GROUP BY s.supplier_name, s.lead_time_days_avg
ORDER BY PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY po.received_date - po.order_date) - s.lead_time_days_avg DESC;

SELECT movement_date, movement_type, qty,
       SUM(qty) OVER (ORDER BY movement_date, movement_id) AS running_balance
FROM stock_movements
WHERE warehouse_id = 1 AND product_id = 1
ORDER BY movement_date, movement_id
LIMIT 40;
