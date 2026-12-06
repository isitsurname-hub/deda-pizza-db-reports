SET LOCAL search_path TO deda_pizza, pg_catalog;

-- Negative fixture identifiers leave the identity sequences available for new rows.
INSERT INTO restaurant (restaurant_id, code, name, address, opens_at, closes_at) VALUES
    (-1, 'MSK-01', 'Деда Пицца — Центр', 'Москва, ул. Тверская, 1', '09:00', '23:00'),
    (-2, 'MSK-02', 'Деда Пицца — Север', 'Москва, Ленинградский проспект, 10', '10:00', '23:00');

INSERT INTO employee (employee_id, restaurant_id, full_name, phone, role, hire_date, login) VALUES
    (-1, -1, 'Тестовый менеджер Центр', '+70000000001', 'manager', '2025-01-01', 'manager-center'),
    (-2, -1, 'Тестовый курьер Центр', '+70000000002', 'courier', '2025-01-01', 'courier-center'),
    (-3, -2, 'Тестовый менеджер Север', '+70000000003', 'manager', '2025-01-01', 'manager-north'),
    (-4, -2, 'Тестовый курьер Север', '+70000000004', 'courier', '2025-01-01', 'courier-north');

INSERT INTO pizza (pizza_id, name, category) VALUES
    (-1, 'Маргарита', 'Классика'),
    (-2, 'Пепперони', 'Классика');

INSERT INTO size (size_id, name, diameter_cm, price_coefficient) VALUES
    (-1, '25 см', 25, 1.00),
    (-2, '30 см', 30, 1.25);

INSERT INTO recipe (recipe_id, pizza_id, size_id, version, base_price, valid_from, valid_to, status, created_by) VALUES
    (-1, -1, -1, 1, 390, '2025-01-01', '2025-12-31', 'archived', -1),
    (-2, -1, -1, 2, 420, '2026-01-01', NULL, 'active', -1),
    (-3, -2, -1, 1, 500, '2025-01-01', NULL, 'active', -1),
    (-4, -1, -2, 1, 440, '2025-01-01', NULL, 'active', -1),
    (-5, -2, -2, 1, 520, '2025-01-01', NULL, 'active', -1);

INSERT INTO ingredient (ingredient_id, name, unit, is_topping) VALUES
    (-1, 'Тесто', 'g', false),
    (-2, 'Томатный соус', 'ml', false),
    (-3, 'Моцарелла', 'g', true),
    (-4, 'Пепперони', 'g', true);

INSERT INTO ingredient_quantity (recipe_id, ingredient_id, quantity, unit, is_removable, sort_order) VALUES
    (-1, -1, 200, 'g', false, 1), (-1, -2, 45, 'ml', false, 2), (-1, -3, 70, 'g', true, 3),
    (-2, -1, 200, 'g', false, 1), (-2, -2, 50, 'ml', false, 2), (-2, -3, 75, 'g', true, 3),
    (-3, -1, 200, 'g', false, 1), (-3, -2, 50, 'ml', false, 2), (-3, -3, 70, 'g', true, 3), (-3, -4, 55, 'g', true, 4),
    (-4, -1, 260, 'g', false, 1), (-4, -2, 60, 'ml', false, 2), (-4, -3, 95, 'g', true, 3),
    (-5, -1, 260, 'g', false, 1), (-5, -2, 60, 'ml', false, 2), (-5, -3, 90, 'g', true, 3), (-5, -4, 70, 'g', true, 4);

INSERT INTO ingredient_batch (batch_id, ingredient_id, batch_number, supplier_name, received_at, expire_at, quantity, remaining, status) VALUES
    (-1, -1, 'DOUGH-01', 'Учебный поставщик', '2026-10-01', '2026-12-31', 99999999, 99999999, 'active'),
    (-2, -2, 'SAUCE-01', 'Учебный поставщик', '2026-10-01', '2026-12-31', 99999999, 99999999, 'active'),
    (-3, -3, 'CHEESE-01', 'Учебный поставщик', '2026-10-01', '2026-12-31', 99999999, 99999999, 'active'),
    (-4, -4, 'PEPPERONI-01', 'Учебный поставщик', '2026-10-01', '2026-12-31', 99999999, 99999999, 'active'),
    (-5, -1, 'DOUGH-EXPIRED', 'Учебный поставщик', '2026-09-01', '2026-09-20', 2000, 2000, 'expired');

INSERT INTO delivery_area (area_id, restaurant_id, code, name, area_type, boundary, min_delivery_time, delivery_fee, valid_from) VALUES
    (-1, -1, 'MSK-01-CENTER', 'Центр', 'list', 'Москва, ул. Тверская, 1', 60, 0, '2025-01-01'),
    (-2, -2, 'MSK-02-NORTH', 'Север', 'list', 'Москва, Ленинградский проспект, 10', 60, 0, '2025-01-01');

INSERT INTO permissible_change (
    change_id, pizza_id, size_id, change_type, ingredient_id, pizza_partner_id, max_quantity, price_delta, valid_from
) VALUES
    (-1, -1, -1, 'ADD', -3, NULL, 3, 50, '2026-01-01'),
    (-2, -2, -1, 'REMOVE', -4, NULL, NULL, -30, '2026-01-01'),
    (-3, -1, -1, 'HALF', NULL, -2, NULL, 40, '2026-01-01');

INSERT INTO promocode (
    promocode_id, code, description, discount_type, discount_value, valid_from, valid_to, compatible_with_bonus
) VALUES
    (-1, 'DEDA10', 'Учебная скидка 10%', 'percent', 10, '2026-01-01', '2027-01-01', true),
    (-2, 'UNUSED20', 'Неиспользованный промокод', 'fixed', 20, '2026-01-01', '2027-01-01', false);
