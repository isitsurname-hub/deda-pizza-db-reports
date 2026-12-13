-- 2. Первое событие заданного типа, включая порядок при равенстве времени.
CREATE INDEX event_order_status_time
    ON deda_pizza.status_event (order_id, status, event_time, event_id);

-- 3. Списания за последние 30 дней.
CREATE INDEX usage_by_date ON deda_pizza.ingredient_writeoff (created_at)
    WHERE reason IN ('production', 'cancellation');

-- 5. Поиск позиций и списанных бонусов в представлении цены заказа.
CREATE INDEX line_by_order ON deda_pizza.order_item (order_id);
CREATE INDEX spent_by_order ON deda_pizza.bonus_transaction (order_id)
    WHERE operation_type = 'writeoff';
