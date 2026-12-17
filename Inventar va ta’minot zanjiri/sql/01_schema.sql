-- =====================================================================
-- Inventory & Supply Chain Analytics | PostgreSQL 14+
-- 01_schema.sql : DDL, ограничения целостности, индексы
-- =====================================================================
DROP SCHEMA IF EXISTS scm CASCADE;
CREATE SCHEMA scm;
SET search_path = scm;

-- Дата "среза" данных (делает отчёты воспроизводимыми, вместо CURRENT_DATE)
CREATE TABLE snapshot_params (as_of_date DATE NOT NULL);

CREATE TABLE categories (
    category_id   SERIAL PRIMARY KEY,
    category_name TEXT NOT NULL UNIQUE
);

CREATE TABLE products (
    product_id   SERIAL PRIMARY KEY,
    sku          TEXT NOT NULL UNIQUE,
    product_name TEXT NOT NULL,
    category_id  INT  NOT NULL REFERENCES categories,
    unit_cost    NUMERIC(10,2) NOT NULL CHECK (unit_cost  > 0),
    unit_price   NUMERIC(10,2) NOT NULL CHECK (unit_price > 0),
    is_active    BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE suppliers (
    supplier_id        SERIAL PRIMARY KEY,
    supplier_name      TEXT NOT NULL UNIQUE,
    country            TEXT NOT NULL,
    lead_time_days_avg INT  NOT NULL CHECK (lead_time_days_avg > 0)
);

CREATE TABLE supplier_products (
    supplier_id    INT NOT NULL REFERENCES suppliers,
    product_id     INT NOT NULL REFERENCES products,
    unit_cost      NUMERIC(10,2) NOT NULL CHECK (unit_cost > 0),
    min_order_qty  INT NOT NULL CHECK (min_order_qty > 0),
    lead_time_days INT NOT NULL CHECK (lead_time_days > 0),
    PRIMARY KEY (supplier_id, product_id)
);

CREATE TABLE warehouses (
    warehouse_id   SERIAL PRIMARY KEY,
    warehouse_name TEXT NOT NULL UNIQUE,
    city           TEXT NOT NULL
);

CREATE TABLE customers (
    customer_id   SERIAL PRIMARY KEY,
    customer_name TEXT NOT NULL,
    region        TEXT NOT NULL
);

-- Текущий остаток (снимок) + параметры пополнения
CREATE TABLE inventory (
    warehouse_id  INT NOT NULL REFERENCES warehouses,
    product_id    INT NOT NULL REFERENCES products,
    qty_on_hand   INT NOT NULL CHECK (qty_on_hand >= 0),
    reorder_point INT NOT NULL CHECK (reorder_point >= 0),
    safety_stock  INT NOT NULL CHECK (safety_stock  >= 0),
    PRIMARY KEY (warehouse_id, product_id)
);

CREATE TABLE purchase_orders (
    po_id         SERIAL PRIMARY KEY,
    supplier_id   INT  NOT NULL REFERENCES suppliers,
    warehouse_id  INT  NOT NULL REFERENCES warehouses,
    order_date    DATE NOT NULL,
    expected_date DATE NOT NULL,
    received_date DATE,
    status        TEXT NOT NULL CHECK (status IN ('OPEN','RECEIVED')),
    CHECK (expected_date >= order_date),
    CHECK (received_date IS NULL OR received_date >= order_date),
    CHECK ((status = 'RECEIVED') = (received_date IS NOT NULL))
);

CREATE TABLE purchase_order_items (
    po_item_id   SERIAL PRIMARY KEY,
    po_id        INT NOT NULL REFERENCES purchase_orders ON DELETE CASCADE,
    product_id   INT NOT NULL REFERENCES products,
    qty_ordered  INT NOT NULL CHECK (qty_ordered > 0),
    qty_received INT CHECK (qty_received >= 0),
    unit_cost    NUMERIC(10,2) NOT NULL,
    UNIQUE (po_id, product_id)
);

CREATE TABLE sales_orders (
    order_id     SERIAL PRIMARY KEY,
    customer_id  INT  NOT NULL REFERENCES customers,
    warehouse_id INT  NOT NULL REFERENCES warehouses,
    order_date   DATE NOT NULL,
    status       TEXT NOT NULL CHECK (status IN ('SHIPPED','CANCELLED'))
);

CREATE TABLE sales_order_items (
    order_item_id SERIAL PRIMARY KEY,
    order_id      INT NOT NULL REFERENCES sales_orders ON DELETE CASCADE,
    product_id    INT NOT NULL REFERENCES products,
    qty           INT NOT NULL CHECK (qty > 0),
    unit_price    NUMERIC(10,2) NOT NULL,
    UNIQUE (order_id, product_id)
);

-- Журнал движений: qty со знаком (+ приход, - расход)
CREATE TABLE stock_movements (
    movement_id   BIGSERIAL PRIMARY KEY,
    warehouse_id  INT  NOT NULL REFERENCES warehouses,
    product_id    INT  NOT NULL REFERENCES products,
    movement_date DATE NOT NULL,
    movement_type TEXT NOT NULL CHECK (movement_type IN ('OPENING','RECEIPT','ISSUE')),
    qty           INT  NOT NULL,
    reference     TEXT
);

CREATE INDEX ix_sales_orders_date     ON sales_orders (order_date);
CREATE INDEX ix_sales_items_product   ON sales_order_items (product_id);
CREATE INDEX ix_po_supplier_dates     ON purchase_orders (supplier_id, expected_date);
CREATE INDEX ix_po_items_product      ON purchase_order_items (product_id);
CREATE INDEX ix_mov_wh_prod_date      ON stock_movements (warehouse_id, product_id, movement_date);
CREATE INDEX ix_mov_type_date         ON stock_movements (movement_type, movement_date);
