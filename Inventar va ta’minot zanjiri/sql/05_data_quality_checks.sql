
SET search_path = scm;

SELECT check_name, violations, CASE WHEN violations = 0 THEN 'PASS' ELSE 'FAIL' END AS result
FROM (
    SELECT 'inventory snapshot = sum of movements' AS check_name, COUNT(*) AS violations
    FROM inventory i
    JOIN (SELECT warehouse_id, product_id, SUM(qty) q FROM stock_movements GROUP BY 1,2) m
      USING (warehouse_id, product_id)
    WHERE i.qty_on_hand <> m.q
  UNION ALL
    SELECT 'sales orders without items', COUNT(*) FROM sales_orders o
    WHERE NOT EXISTS (SELECT 1 FROM sales_order_items i WHERE i.order_id = o.order_id)
  UNION ALL
    SELECT 'received qty > ordered qty', COUNT(*) FROM purchase_order_items
    WHERE qty_received > qty_ordered
  UNION ALL
    SELECT 'received PO items without qty_received', COUNT(*)
    FROM purchase_orders po JOIN purchase_order_items poi USING (po_id)
    WHERE po.status = 'RECEIVED' AND poi.qty_received IS NULL
  UNION ALL
    SELECT 'sale price below product cost', COUNT(*)
    FROM sales_order_items soi JOIN products p USING (product_id)
    WHERE soi.unit_price < p.unit_cost
  UNION ALL
    SELECT 'PO item supplier does not sell this SKU', COUNT(*)
    FROM purchase_order_items poi
    JOIN purchase_orders po USING (po_id)
    LEFT JOIN supplier_products sp
      ON sp.supplier_id = po.supplier_id AND sp.product_id = poi.product_id
    WHERE sp.product_id IS NULL
  UNION ALL
    SELECT 'movements after snapshot date', COUNT(*)
    FROM stock_movements m CROSS JOIN snapshot_params sp
    WHERE m.movement_date > sp.as_of_date
  UNION ALL
    SELECT 'ISSUE with positive / RECEIPT with negative qty', COUNT(*) FROM stock_movements
    WHERE (movement_type = 'ISSUE' AND qty >= 0) OR (movement_type = 'RECEIPT' AND qty < 0)
  UNION ALL
    SELECT 'duplicate (warehouse, sku) in inventory', COUNT(*) FROM (
        SELECT warehouse_id, product_id FROM inventory GROUP BY 1,2 HAVING COUNT(*) > 1) d
) c
ORDER BY violations DESC, check_name;
