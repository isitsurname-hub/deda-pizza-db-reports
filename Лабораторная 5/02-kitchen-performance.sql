-- ЛР5, запрос 2. Срок и время приготовления по событиям заказа.
WITH order_events AS (
    SELECT orders.order_id, orders.restaurant_id, orders.current_status, orders.planned_ready_at,
           date_trunc('month', orders.created_at)::date AS month,
           started.event_time AS started_at, started.event_id AS started_id,
           ready.event_time AS ready_at, cancelled.event_time AS cancelled_at,
           cancelled.event_id AS cancelled_id
    FROM deda_pizza.customer_order AS orders
    LEFT JOIN LATERAL (
        SELECT event_time, event_id FROM deda_pizza.status_event
        WHERE order_id = orders.order_id AND status = 'cooking_started'
          AND event_time >= orders.created_at
        ORDER BY event_time, event_id LIMIT 1
    ) AS started ON true
    LEFT JOIN LATERAL (
        SELECT event_time, event_id FROM deda_pizza.status_event
        WHERE order_id = orders.order_id AND status = 'cancelled'
          AND event_time >= orders.created_at
        ORDER BY event_time, event_id LIMIT 1
    ) AS cancelled ON orders.current_status = 'cancelled'
    LEFT JOIN LATERAL (
        SELECT event_time FROM deda_pizza.status_event
        WHERE order_id = orders.order_id AND status = 'ready'
          AND (event_time, event_id) > (started.event_time, started.event_id)
          AND (cancelled.event_id IS NULL
               OR (event_time, event_id) < (cancelled.event_time, cancelled.event_id))
        ORDER BY event_time, event_id LIMIT 1
    ) AS ready ON true
),
monthly AS (
    SELECT month, restaurant_id,
           count(*) FILTER (WHERE current_status = 'completed') AS completed_orders,
           count(*) FILTER (WHERE current_status = 'cancelled') AS cancelled_orders,
           count(*) FILTER (
               WHERE cancelled_id IS NOT NULL
                 AND (started_id IS NULL OR (cancelled_at, cancelled_id) < (started_at, started_id))
           ) AS cancelled_before_cooking,
           count(*) FILTER (
               WHERE current_status = 'cancelled' AND (started_at, started_id) < (cancelled_at, cancelled_id)
           ) AS cancelled_after_cooking_started,
           count(*) FILTER (WHERE current_status = 'cancelled' AND cancelled_id IS NULL)
               AS cancels_without_event,
           count(ready_at) AS measured_orders,
           sum(extract(epoch FROM ready_at - started_at) / 60) AS cooking_minutes,
           count(*) FILTER (WHERE ready_at IS NOT NULL AND planned_ready_at IS NOT NULL) AS timed_orders,
           count(*) FILTER (WHERE ready_at > planned_ready_at) AS late_orders,
           100.0 * count(*) FILTER (WHERE current_status = 'cancelled')
               / nullif(count(*) FILTER (
                   WHERE current_status IN ('completed', 'cancelled', 'returned_to_restaurant')
               ), 0) AS cancellation_pct
    FROM order_events
    GROUP BY month, restaurant_id
),
metrics AS (
    SELECT monthly.*, cooking_minutes / nullif(measured_orders, 0) AS avg_cooking_minutes,
           sum(cooking_minutes) OVER recent / nullif(sum(measured_orders) OVER recent, 0)
               AS avg_cooking_minutes_3_months
    FROM monthly
    WINDOW recent AS (PARTITION BY restaurant_id ORDER BY month
                      RANGE BETWEEN interval '2 months' PRECEDING AND CURRENT ROW)
),
ranks AS (
    SELECT month, restaurant_id,
           dense_rank() OVER (PARTITION BY month ORDER BY avg_cooking_minutes) AS restaurant_rank
    FROM metrics
    WHERE avg_cooking_minutes IS NOT NULL
)
SELECT stats.month, restaurant.name AS restaurant, stats.completed_orders, stats.cancelled_orders,
       stats.cancelled_before_cooking, stats.cancelled_after_cooking_started, stats.cancels_without_event,
       stats.measured_orders, round(stats.avg_cooking_minutes, 2) AS avg_cooking_minutes,
       stats.timed_orders, stats.late_orders,
       round(100.0 * stats.late_orders / nullif(stats.timed_orders, 0), 2) AS late_pct,
       round(stats.avg_cooking_minutes_3_months, 2) AS avg_cooking_minutes_3_months,
       round(stats.cancellation_pct, 2) AS cancellation_pct,
       round(stats.cancellation_pct - previous.cancellation_pct, 2) AS cancellation_change_pp,
       ranks.restaurant_rank
FROM metrics AS stats
JOIN deda_pizza.restaurant ON restaurant.restaurant_id = stats.restaurant_id
LEFT JOIN monthly AS previous
    ON previous.restaurant_id = stats.restaurant_id
   AND previous.month = (stats.month - interval '1 month')::date
LEFT JOIN ranks ON ranks.month = stats.month AND ranks.restaurant_id = stats.restaurant_id
ORDER BY stats.month, ranks.restaurant_rank, stats.restaurant_id;
