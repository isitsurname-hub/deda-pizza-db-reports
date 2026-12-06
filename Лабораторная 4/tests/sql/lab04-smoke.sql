DO $$
BEGIN
    IF (SELECT count(*) FROM information_schema.tables WHERE table_schema = 'deda_pizza' AND table_type = 'BASE TABLE') <> 21 THEN
        RAISE EXCEPTION 'Expected 21 tables';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM deda_pizza.customer_order) THEN
        RAISE EXCEPTION 'Generated dataset is empty';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM deda_pizza.customer_order AS orders
        LEFT JOIN (
            SELECT DISTINCT ON (order_id) order_id, status
            FROM deda_pizza.status_event
            ORDER BY order_id, event_time DESC, event_id DESC
        ) AS latest USING (order_id)
        WHERE latest.status IS DISTINCT FROM orders.current_status
    ) THEN
        RAISE EXCEPTION 'Order status differs from its latest event';
    END IF;
    IF EXISTS (
        SELECT 1 FROM deda_pizza.customer_order_price
        WHERE total_amount IS NULL OR payable_amount < 1
    ) THEN
        RAISE EXCEPTION 'Generated order has an invalid payment amount';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM deda_pizza.client
        LEFT JOIN (
            SELECT client_id, sum(amount) AS amount
            FROM deda_pizza.bonus_transaction
            WHERE operation_type = 'accrual'
            GROUP BY client_id
        ) AS accrual USING (client_id)
        WHERE bonus_balance <> COALESCE(accrual.amount, 0)
    ) THEN
        RAISE EXCEPTION 'Bonus balance differs from generated accruals';
    END IF;
    IF EXISTS (
        SELECT 1 FROM deda_pizza.ingredient_batch AS batch
        WHERE batch.quantity - batch.remaining <> COALESCE((
            SELECT sum(quantity) FROM deda_pizza.ingredient_writeoff WHERE batch_id = batch.batch_id
        ), 0)
    ) THEN
        RAISE EXCEPTION 'Stock balance differs from generated writeoffs';
    END IF;

    BEGIN
        UPDATE deda_pizza.ingredient_batch SET remaining = -1 WHERE batch_id = -1;
        RAISE EXCEPTION 'Negative stock was accepted';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
    BEGIN
        UPDATE deda_pizza.order_item SET recipe_id = -1 WHERE recipe_id = -3;
        IF FOUND THEN
            RAISE EXCEPTION 'Recipe from another pizza was accepted';
        END IF;
    EXCEPTION WHEN foreign_key_violation THEN
        NULL;
    END;
    BEGIN
        DELETE FROM deda_pizza.restaurant WHERE restaurant_id = -1;
        RAISE EXCEPTION 'Deletion of a referenced restaurant was accepted';
    EXCEPTION WHEN restrict_violation OR foreign_key_violation THEN
        NULL;
    END;
END $$;

SELECT current_database() AS database, current_setting('server_version') AS server_version;
SELECT (SELECT count(*) FROM deda_pizza.customer_order) AS orders,
       (SELECT count(*) FROM deda_pizza.status_event) AS status_events,
       (SELECT count(*) FROM deda_pizza.position_modification) AS modifications,
       (SELECT count(*) FROM deda_pizza.route_point) AS route_points,
       (SELECT count(*) FROM deda_pizza.ingredient_writeoff) AS writeoffs,
       (SELECT count(*) FROM deda_pizza.applied_promocode) AS applied_promocodes,
       (SELECT count(*) FROM deda_pizza.bonus_transaction) AS bonus_transactions;
