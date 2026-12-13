-- ЛР5, запрос 5. Применения промокодов по снимкам E20, продажи и аудит ограничений E15.
WITH completed_orders AS (
    SELECT order_id, row_number() OVER (
        PARTITION BY client_id ORDER BY created_at, order_id
    ) > 1 AS is_repeat
    FROM deda_pizza.customer_order
    WHERE current_status = 'completed'
),
order_bonuses AS (
    SELECT order_id, sum(amount) FILTER (WHERE operation_type = 'accrual') AS accrued,
           sum(amount) FILTER (WHERE operation_type = 'writeoff') AS spent
    FROM deda_pizza.bonus_transaction
    WHERE order_id IS NOT NULL
    GROUP BY order_id
),
applications AS (
    SELECT applied.*, orders.current_status, prices.total_amount, prices.payable_amount,
           coalesce(bonuses.accrued, 0) AS accrued, coalesce(bonuses.spent, 0) AS spent,
           completed.is_repeat,
           count(*) OVER (PARTITION BY applied.order_id) AS codes_in_order,
           row_number() OVER (
               PARTITION BY applied.promocode_id ORDER BY applied.applied_at, applied.applied_id
           ) AS total_use_number,
           row_number() OVER (
               PARTITION BY applied.promocode_id, orders.client_id ORDER BY applied.applied_at, applied.applied_id
           ) AS client_use_number
    FROM deda_pizza.applied_promocode AS applied
    JOIN deda_pizza.customer_order AS orders USING (order_id)
    JOIN deda_pizza.customer_order_price AS prices USING (order_id)
    LEFT JOIN completed_orders AS completed USING (order_id)
    LEFT JOIN order_bonuses AS bonuses USING (order_id)
),
monthly AS (
    SELECT date_trunc('month', applied.applied_at)::date AS month, applied.promocode_id,
           string_agg(DISTINCT applied.code_snapshot, ', ' ORDER BY applied.code_snapshot) AS applied_codes,
           count(*) AS applications,
           sum(applied.discount_amount) AS discounts,
           count(*) FILTER (WHERE applied.current_status = 'completed') AS completed_orders,
           coalesce(sum(applied.payable_amount) FILTER (WHERE applied.current_status = 'completed'), 0) AS revenue,
           avg(applied.payable_amount) FILTER (WHERE applied.current_status = 'completed') AS avg_order_value,
           sum(applied.accrued) AS bonus_accrued, sum(applied.spent) AS bonus_spent,
           100.0 * count(*) FILTER (WHERE applied.is_repeat)
               / nullif(count(*) FILTER (WHERE applied.is_repeat IS NOT NULL), 0) AS repeat_pct,
           count(*) FILTER (WHERE applied.codes_in_order > 1) AS combined_with_other_codes,
           count(*) FILTER (WHERE applied.spent > 0) AS combined_with_bonus_writeoff,
           count(*) FILTER (
               WHERE applied.applied_at < promo.valid_from OR applied.applied_at >= promo.valid_to
           ) AS outside_rule_period,
           count(*) FILTER (
               WHERE promo.min_order_amount IS NOT NULL
                 AND applied.total_amount < promo.min_order_amount
           ) AS below_min_order_amount,
           count(*) FILTER (
               WHERE promo.max_discount_amount IS NOT NULL
                 AND applied.discount_amount > promo.max_discount_amount
           ) AS above_max_discount,
           count(*) FILTER (WHERE applied.total_use_number > promo.usage_limit_total)
               AS above_total_limit,
           count(*) FILTER (WHERE applied.client_use_number > promo.usage_limit_per_client)
               AS above_client_limit,
           count(*) FILTER (WHERE applied.spent > 0 AND NOT promo.compatible_with_bonus)
               AS incompatible_bonus_uses
    FROM applications AS applied
    JOIN deda_pizza.promocode AS promo USING (promocode_id)
    GROUP BY month, applied.promocode_id
),
period AS (
    SELECT min(month) AS first_month, max(month) AS last_month
    FROM monthly
),
report_keys AS (
    SELECT month, promocode_id FROM monthly
    UNION
    SELECT months.month::date, promo.promocode_id
    FROM period
    CROSS JOIN LATERAL generate_series(
        period.first_month::timestamp, period.last_month::timestamp, interval '1 month'
    ) AS months(month)
    JOIN deda_pizza.promocode AS promo
        ON promo.valid_from < months.month + interval '1 month' AND promo.valid_to > months.month
),
ranked AS (
    SELECT keys.month, keys.promocode_id,
           dense_rank() OVER (
               PARTITION BY keys.month ORDER BY coalesce(monthly.revenue, 0) DESC
           ) AS revenue_rank,
           CASE WHEN monthly.repeat_pct IS NOT NULL THEN dense_rank() OVER (
               PARTITION BY keys.month ORDER BY monthly.repeat_pct DESC NULLS LAST
           ) END AS repeat_rank
    FROM report_keys AS keys
    LEFT JOIN monthly USING (month, promocode_id)
)
SELECT ranks.month, promo.code AS current_code, stats.applied_codes,
       coalesce(stats.applications, 0) AS applications, coalesce(stats.discounts, 0) AS discounts,
       coalesce(stats.completed_orders, 0) AS completed_orders, coalesce(stats.revenue, 0) AS revenue,
       round(stats.avg_order_value, 2) AS avg_order_value,
       coalesce(stats.bonus_accrued, 0) AS bonus_accrued, coalesce(stats.bonus_spent, 0) AS bonus_spent,
       round(stats.repeat_pct, 2) AS repeat_pct,
       coalesce(stats.revenue, 0) - previous.revenue AS revenue_change,
       round(100.0 * (coalesce(stats.revenue, 0) - previous.revenue)
             / nullif(previous.revenue, 0), 2) AS revenue_change_pct,
       coalesce(stats.combined_with_other_codes, 0) AS combined_with_other_codes,
       coalesce(stats.combined_with_bonus_writeoff, 0) AS combined_with_bonus_writeoff,
       coalesce(stats.outside_rule_period, 0) AS outside_rule_period,
       coalesce(stats.below_min_order_amount, 0) AS below_min_order_amount,
       coalesce(stats.above_max_discount, 0) AS above_max_discount,
       coalesce(stats.above_total_limit, 0) AS above_total_limit,
       coalesce(stats.above_client_limit, 0) AS above_client_limit,
       coalesce(stats.incompatible_bonus_uses, 0) AS incompatible_bonus_uses,
       ranks.revenue_rank, ranks.repeat_rank
FROM ranked AS ranks
JOIN deda_pizza.promocode AS promo ON promo.promocode_id = ranks.promocode_id
LEFT JOIN monthly AS stats ON stats.month = ranks.month AND stats.promocode_id = ranks.promocode_id
LEFT JOIN LATERAL (
    SELECT coalesce(prior.revenue, 0) AS revenue
    FROM report_keys AS prior_key
    LEFT JOIN monthly AS prior USING (month, promocode_id)
    WHERE prior_key.promocode_id = ranks.promocode_id
      AND prior_key.month = (ranks.month - interval '1 month')::date
) AS previous ON true
ORDER BY ranks.month, ranks.revenue_rank, ranks.repeat_rank, ranks.promocode_id;
