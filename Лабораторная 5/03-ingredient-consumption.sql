-- ЛР5, запрос 3. Норматив, списания по партиям и прогноз общего склада.
WITH cooking_starts AS (
    SELECT event.order_id, min(event.event_time) AS started_at
    FROM deda_pizza.status_event AS event
    JOIN deda_pizza.customer_order AS orders USING (order_id)
    WHERE event.status = 'cooking_started' AND event.event_time >= orders.created_at
      AND NOT EXISTS (
          SELECT 1 FROM deda_pizza.status_event AS cancellation
          WHERE cancellation.order_id = event.order_id AND cancellation.status = 'cancelled'
            AND (cancellation.event_time, cancellation.event_id) < (event.event_time, event.event_id)
      )
    GROUP BY event.order_id
),
recipe_parts AS (
    SELECT date_trunc('month', started.started_at)::date AS month, orders.restaurant_id,
           item.order_item_id, item.quantity AS pizza_count, part.*
    FROM cooking_starts AS started
    JOIN deda_pizza.customer_order AS orders USING (order_id)
    JOIN deda_pizza.order_item AS item USING (order_id)
    LEFT JOIN deda_pizza.position_modification AS half
        ON half.order_item_id = item.order_item_id AND half.change_type = 'HALF'
    CROSS JOIN LATERAL (
        VALUES
            (item.recipe_id, CASE WHEN half.partner_recipe_id IS NULL THEN 'whole' ELSE 'base' END,
             CASE WHEN half.partner_recipe_id IS NULL THEN 1.0 ELSE 0.5 END),
            (half.partner_recipe_id, 'partner', 0.5)
    ) AS part(recipe_id, target_half, portion)
    WHERE part.recipe_id IS NOT NULL
),
norms AS (
    SELECT part.month, part.restaurant_id, quantity.ingredient_id,
           sum(quantity.quantity * part.portion * part.pizza_count *
               CASE modification.change_type
                   WHEN 'REMOVE' THEN 0
                   WHEN 'ADD' THEN 1 + modification.quantity
                   ELSE 1
               END) AS standard_usage
    FROM recipe_parts AS part
    JOIN deda_pizza.ingredient_quantity AS quantity USING (recipe_id)
    LEFT JOIN deda_pizza.position_modification AS modification
        ON modification.order_item_id = part.order_item_id
       AND modification.ingredient_id = quantity.ingredient_id
       AND modification.target_half = part.target_half
    GROUP BY part.month, part.restaurant_id, quantity.ingredient_id
),
batch_writeoffs AS (
    SELECT date_trunc('month', created_at)::date AS month, restaurant_id, ingredient_id, batch_id,
           coalesce(sum(quantity) FILTER (WHERE reason IN ('production', 'cancellation')), 0) AS actual_usage,
           coalesce(sum(quantity) FILTER (WHERE reason = 'cancellation'), 0) AS cancellation_usage,
           coalesce(sum(quantity) FILTER (WHERE reason IN ('expired', 'manual')), 0) AS other_writeoffs
    FROM deda_pizza.ingredient_writeoff
    GROUP BY month, restaurant_id, ingredient_id, batch_id
),
recent_usage AS (
    SELECT restaurant_id, ingredient_id, sum(quantity) / 30 AS avg_daily_usage
    FROM deda_pizza.ingredient_writeoff
    WHERE reason IN ('production', 'cancellation')
      AND created_at >= CURRENT_DATE - 30 AND created_at < CURRENT_DATE
    GROUP BY restaurant_id, ingredient_id
),
network_usage AS (
    SELECT ingredient_id, sum(avg_daily_usage) AS avg_daily_network_usage
    FROM recent_usage
    GROUP BY ingredient_id
),
stock AS (
    SELECT ingredient_id, sum(remaining) AS available_stock
    FROM deda_pizza.ingredient_batch
    WHERE status = 'active' AND received_at <= CURRENT_DATE
      AND (expire_at IS NULL OR expire_at >= CURRENT_DATE)
    GROUP BY ingredient_id
),
report_keys AS (
    SELECT month, restaurant_id, ingredient_id FROM norms
    UNION
    SELECT month, restaurant_id, ingredient_id FROM batch_writeoffs
    UNION
    SELECT date_trunc('month', CURRENT_DATE)::date, restaurant_id, ingredient_id FROM recent_usage
),
metrics AS (
    SELECT keys.*, coalesce(norms.standard_usage, 0) AS standard_usage,
           coalesce(sum(writeoffs.actual_usage), 0) AS actual_usage,
           coalesce(sum(writeoffs.cancellation_usage), 0) AS cancellation_usage,
           coalesce(sum(writeoffs.other_writeoffs), 0) AS other_writeoffs,
           100.0 * (coalesce(sum(writeoffs.actual_usage), 0) - norms.standard_usage)
               / nullif(norms.standard_usage, 0) AS deviation_pct,
           coalesce(stock.available_stock, 0) AS available_network_stock,
           coalesce(recent_usage.avg_daily_usage, 0) AS avg_daily_usage_30d,
           coalesce(network_usage.avg_daily_network_usage, 0) AS avg_daily_network_usage_30d,
           coalesce(stock.available_stock, 0) / nullif(network_usage.avg_daily_network_usage, 0)
               AS stock_days
    FROM report_keys AS keys
    LEFT JOIN norms USING (month, restaurant_id, ingredient_id)
    LEFT JOIN batch_writeoffs AS writeoffs USING (month, restaurant_id, ingredient_id)
    LEFT JOIN recent_usage USING (restaurant_id, ingredient_id)
    LEFT JOIN network_usage USING (ingredient_id)
    LEFT JOIN stock USING (ingredient_id)
    GROUP BY keys.month, keys.restaurant_id, keys.ingredient_id, norms.standard_usage,
             stock.available_stock, recent_usage.avg_daily_usage, network_usage.avg_daily_network_usage
--    HAVING (norms.standard_usage > 0 AND sum(writeoffs.actual_usage) > 1.10 * norms.standard_usage)
--        OR coalesce(stock.available_stock, 0) < 7 * network_usage.avg_daily_network_usage
)
SELECT stats.month, restaurant.name AS restaurant, ingredient.name AS ingredient, ingredient.unit,
       round(stats.standard_usage, 3) AS standard_usage,
       round(stats.actual_usage, 3) AS actual_usage,
       round(stats.cancellation_usage, 3) AS cancellation_usage,
       round(stats.other_writeoffs, 3) AS other_writeoffs,
       round(stats.deviation_pct, 2) AS deviation_pct, CURRENT_DATE AS stock_as_of,
       stats.available_network_stock, round(stats.avg_daily_usage_30d, 3) AS avg_daily_usage_30d,
       round(stats.avg_daily_network_usage_30d, 3) AS avg_daily_network_usage_30d,
       round(stats.stock_days, 2) AS stock_days,
       coalesce(stats.deviation_pct > 10, false) AS overconsumption,
       coalesce(stats.stock_days < 7, false) AS low_stock
FROM metrics AS stats
JOIN deda_pizza.restaurant USING (restaurant_id)
JOIN deda_pizza.ingredient USING (ingredient_id)
ORDER BY stats.month, stats.restaurant_id, stats.ingredient_id;
