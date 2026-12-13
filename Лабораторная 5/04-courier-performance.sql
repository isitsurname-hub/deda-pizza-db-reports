-- ЛР5, запрос 4. Итоги попыток доставки и выполнение плана маршрута.
WITH route_points AS (
    SELECT route.route_id, route.courier_id, date_trunc('month', route.route_date)::date AS month,
           route.actual_start_at, point.order_id, point.delivery_status,
           point.planned_arrival_at, point.actual_arrival_at,
           orders.created_at + make_interval(mins => area.min_delivery_time) AS zone_deadline,
           max(point.actual_arrival_at) OVER (
               PARTITION BY point.route_id ORDER BY point.sequence
               ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
           ) AS latest_prior_point_arrival
    FROM deda_pizza.courier_route AS route
    JOIN deda_pizza.route_point AS point USING (route_id)
    JOIN deda_pizza.customer_order AS orders USING (order_id)
    JOIN deda_pizza.delivery_area AS area ON area.area_id = orders.delivery_area_id
    WHERE route.actual_start_at IS NOT NULL OR route.status = 'completed'
),
route_sizes AS (
    SELECT month, courier_id, route_id, count(*) AS orders_in_route
    FROM route_points
    GROUP BY month, courier_id, route_id
),
monthly_routes AS (
    SELECT month, courier_id, count(*) AS routes, avg(orders_in_route) AS avg_orders_per_route
    FROM route_sizes
    GROUP BY month, courier_id
),
monthly_deliveries AS (
    SELECT month, courier_id,
           count(DISTINCT order_id) FILTER (WHERE delivery_status = 'delivered') AS delivered_orders,
           count(DISTINCT order_id) FILTER (WHERE delivery_status = 'not_delivered') AS undelivered_orders,
           count(*) FILTER (WHERE delivery_status = 'not_delivered') AS failed_attempts,
           avg(extract(epoch FROM actual_arrival_at - actual_start_at) / 60) FILTER (
               WHERE delivery_status = 'delivered' AND actual_arrival_at >= actual_start_at
           ) AS avg_delivery_minutes,
           count(*) FILTER (
               WHERE delivery_status = 'delivered' AND actual_arrival_at IS NOT NULL
           ) AS measured_deliveries,
           count(*) FILTER (
               WHERE delivery_status = 'delivered' AND actual_arrival_at > zone_deadline
           ) AS late_deliveries,
           count(*) FILTER (WHERE planned_arrival_at > zone_deadline) AS plans_outside_zone_sla,
           count(*) FILTER (WHERE actual_arrival_at > planned_arrival_at) AS points_late_vs_plan,
           count(*) FILTER (WHERE actual_arrival_at < latest_prior_point_arrival) AS out_of_sequence_points
    FROM route_points
    GROUP BY month, courier_id
),
metrics AS (
    SELECT monthly_deliveries.*,
           100.0 * late_deliveries / nullif(measured_deliveries, 0) AS late_pct
    FROM monthly_deliveries
),
ranks AS (
    SELECT month, courier_id,
           dense_rank() OVER (
               PARTITION BY month ORDER BY late_pct, avg_delivery_minutes NULLS LAST
           ) AS courier_rank
    FROM metrics
    WHERE late_pct IS NOT NULL
)
SELECT stats.month, employee.full_name AS courier,
       stats.delivered_orders, stats.undelivered_orders, stats.failed_attempts,
       round(stats.avg_delivery_minutes, 2) AS avg_delivery_minutes,
       stats.measured_deliveries, stats.late_deliveries, round(stats.late_pct, 2) AS late_pct,
       round(100 - stats.late_pct, 2) AS on_time_pct,
       round(stats.late_pct - previous.late_pct, 2) AS late_change_pp,
       stats.plans_outside_zone_sla, stats.points_late_vs_plan, stats.out_of_sequence_points,
       routes.routes, round(routes.avg_orders_per_route, 2) AS avg_orders_per_route,
       ranks.courier_rank
FROM metrics AS stats
JOIN monthly_routes AS routes USING (month, courier_id)
JOIN deda_pizza.employee ON employee.employee_id = stats.courier_id
LEFT JOIN metrics AS previous
    ON previous.courier_id = stats.courier_id
   AND previous.month = (stats.month - interval '1 month')::date
LEFT JOIN ranks ON ranks.month = stats.month AND ranks.courier_id = stats.courier_id
ORDER BY stats.month, ranks.courier_rank, stats.courier_id;
