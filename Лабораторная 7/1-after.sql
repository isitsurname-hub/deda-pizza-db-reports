-- ЛР5, запрос 1. Продажи по ресторану и размеру и рейтинг пицц.
WITH modification_flags AS (
    SELECT mod.order_item_id,
           bool_or(mod.change_type = 'ADD' AND ingredient.is_topping) AS has_topping,
           bool_or(mod.change_type = 'HALF') AS has_half,
           max(partner.base_price) FILTER (WHERE mod.change_type = 'HALF') AS partner_price,
           sum(mod.price_delta) FILTER (WHERE mod.change_type IN ('ADD','REMOVE')) AS adjustment
    FROM deda_pizza.position_modification AS mod
    LEFT JOIN deda_pizza.ingredient USING (ingredient_id)
    LEFT JOIN deda_pizza.recipe AS partner ON partner.recipe_id = mod.partner_recipe_id
    GROUP BY mod.order_item_id
),
sold_items AS (
    SELECT date_trunc('month', orders.created_at)::date AS month,
           orders.restaurant_id, orders.order_id, item.size_id, item.pizza_id,
           item.quantity,
           round((base.base_price + coalesce(flags.partner_price, base.base_price))
                 * size.price_coefficient / 2 + coalesce(flags.adjustment, 0), 2)
                 * item.quantity AS total_price,
           flags.order_item_id IS NOT NULL AS modified, flags.has_topping, flags.has_half
    FROM deda_pizza.customer_order AS orders
    JOIN deda_pizza.order_item AS item USING (order_id)
    JOIN deda_pizza.recipe AS base ON base.recipe_id = item.recipe_id
    JOIN deda_pizza.size AS size ON size.size_id = item.size_id
    LEFT JOIN modification_flags AS flags USING (order_item_id)
    WHERE orders.current_status = 'completed'
),
monthly_sales AS (
    SELECT month, restaurant_id, size_id, count(*) AS sold_lines,
           sum(quantity) AS sold_pizzas, sum(total_price) AS revenue,
           count(DISTINCT order_id) FILTER (WHERE modified) AS modified_orders,
           coalesce(sum(quantity) FILTER (WHERE has_topping), 0) AS topping_pizzas,
           coalesce(sum(quantity) FILTER (WHERE has_half), 0) AS half_pizzas
    FROM sold_items
    GROUP BY month, restaurant_id, size_id
),
observed_period AS (
    SELECT min(month) AS first_month, max(month) AS last_month
    FROM monthly_sales
),
calendar AS (
    SELECT dimensions.restaurant_id, dimensions.size_id, months.month::date AS month
    FROM (SELECT DISTINCT restaurant_id, size_id FROM monthly_sales) AS dimensions
    CROSS JOIN observed_period AS period
    CROSS JOIN LATERAL generate_series(
        period.first_month::timestamp, period.last_month::timestamp, interval '1 month'
    ) AS months(month)
),
filled AS (
    SELECT calendar.*, coalesce(sales.sold_lines, 0) AS sold_lines,
           coalesce(sales.sold_pizzas, 0) AS sold_pizzas, coalesce(sales.revenue, 0) AS revenue,
           coalesce(sales.modified_orders, 0) AS modified_orders,
           coalesce(sales.topping_pizzas, 0) AS topping_pizzas,
           coalesce(sales.half_pizzas, 0) AS half_pizzas
    FROM calendar
    LEFT JOIN monthly_sales AS sales USING (month, restaurant_id, size_id)
),
with_history AS (
    SELECT filled.*,
           lag(revenue) OVER monthly AS previous_month_revenue,
           avg(revenue) OVER (monthly ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)
               AS avg_revenue_3_months
    FROM filled
    WINDOW monthly AS (PARTITION BY restaurant_id, size_id ORDER BY month)
),
pizza_sales AS (
    SELECT month, restaurant_id, size_id, pizza_id, sum(quantity) AS pizza_units
    FROM sold_items
    GROUP BY month, restaurant_id, size_id, pizza_id
),
pizza_ranks AS (
    SELECT pizza_sales.*,
           dense_rank() OVER (
               PARTITION BY month, restaurant_id, size_id ORDER BY pizza_units DESC
           ) AS pizza_rank
    FROM pizza_sales
)
SELECT stats.month, restaurant.name AS restaurant, size.name AS pizza_size,
       stats.sold_lines, stats.sold_pizzas, stats.revenue,
       round(stats.revenue / nullif(stats.sold_pizzas, 0), 2) AS avg_pizza_price,
       stats.modified_orders,
       round(100.0 * stats.topping_pizzas / nullif(stats.sold_pizzas, 0), 2) AS topping_pct,
       round(100.0 * stats.half_pizzas / nullif(stats.sold_pizzas, 0), 2) AS half_pct,
       stats.revenue - stats.previous_month_revenue AS revenue_change,
       round(100.0 * (stats.revenue - stats.previous_month_revenue)
             / nullif(stats.previous_month_revenue, 0), 2) AS revenue_change_pct,
       round(stats.avg_revenue_3_months, 2) AS avg_revenue_3_months,
       pizza.name AS pizza, ranks.pizza_units, ranks.pizza_rank
FROM with_history AS stats
JOIN deda_pizza.restaurant USING (restaurant_id)
JOIN deda_pizza.size USING (size_id)
LEFT JOIN pizza_ranks AS ranks USING (month, restaurant_id, size_id)
LEFT JOIN deda_pizza.pizza USING (pizza_id)
ORDER BY stats.month, restaurant.restaurant_id, size.size_id, ranks.pizza_rank, ranks.pizza_id;
