SET search_path TO deda_pizza, pg_catalog;

CREATE OR REPLACE FUNCTION check_period() RETURNS trigger
LANGUAGE plpgsql SET search_path = deda_pizza, pg_catalog AS $$
DECLARE
    conflict_version integer;
BEGIN
    -- Сериализуем проверку даже для первой версии данной пиццы.
    PERFORM 1 FROM pizza WHERE pizza_id = NEW.pizza_id FOR UPDATE;
    SELECT version INTO conflict_version FROM recipe
    WHERE pizza_id = NEW.pizza_id AND size_id = NEW.size_id
      AND (TG_OP = 'INSERT' OR recipe_id <> OLD.recipe_id)
      AND (valid_to IS NULL OR NEW.valid_from <= valid_to)
      AND (NEW.valid_to IS NULL OR valid_from <= NEW.valid_to)
    LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'Пересечение с версией %', conflict_version;
    END IF;
    IF TG_OP = 'UPDATE' AND NEW.base_price <> OLD.base_price AND
       (EXISTS (SELECT FROM order_item WHERE recipe_id = OLD.recipe_id)
        OR EXISTS (SELECT FROM position_modification WHERE partner_recipe_id = OLD.recipe_id)) THEN
        RAISE EXCEPTION 'Цена версии % уже использована', OLD.version;
    END IF;
    RETURN NEW;
END $$;

CREATE OR REPLACE TRIGGER recipe_period BEFORE INSERT OR UPDATE ON recipe
FOR EACH ROW EXECUTE FUNCTION check_period();

CREATE OR REPLACE FUNCTION protect_composition() RETURNS trigger
LANGUAGE plpgsql SET search_path = deda_pizza, pg_catalog AS $$
DECLARE
    r record;
BEGIN
    -- При переносе нормы меняются обе версии.
    FOR r IN SELECT recipe_id, version FROM recipe
             WHERE recipe_id IN (OLD.recipe_id, NEW.recipe_id)
             ORDER BY recipe_id FOR UPDATE
    LOOP
        IF EXISTS (SELECT FROM order_item WHERE recipe_id = r.recipe_id)
           OR EXISTS (SELECT FROM position_modification WHERE partner_recipe_id = r.recipe_id) THEN
            RAISE EXCEPTION 'Состав версии % уже использован', r.version;
        END IF;
    END LOOP;
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END $$;

CREATE OR REPLACE TRIGGER recipe_contents BEFORE INSERT OR UPDATE OR DELETE
ON ingredient_quantity FOR EACH ROW EXECUTE FUNCTION protect_composition();

CREATE OR REPLACE FUNCTION update_stock() RETURNS trigger
LANGUAGE plpgsql SET search_path = deda_pizza, pg_catalog AS $$
DECLARE
    b ingredient_batch%ROWTYPE;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Удаление списания запрещено';
    END IF;
    PERFORM 1 FROM ingredient_batch WHERE batch_id IN (OLD.batch_id, NEW.batch_id)
    ORDER BY batch_id FOR NO KEY UPDATE;
    IF TG_WHEN = 'AFTER' AND TG_OP = 'UPDATE' THEN
        UPDATE ingredient_batch SET remaining = remaining + OLD.quantity,
            status = CASE WHEN status = 'depleted' THEN 'active' ELSE status END
        WHERE batch_id = OLD.batch_id;
    END IF;
    SELECT * INTO STRICT b FROM ingredient_batch WHERE batch_id = NEW.batch_id;
    IF NEW.quantity IS NULL OR NEW.quantity <= 0 OR NEW.quantity > b.remaining
       OR b.status <> 'active' OR b.expire_at < NEW.created_at::date
       OR b.received_at > NEW.created_at::date THEN
        RAISE EXCEPTION 'Партия % (#%), доступно %, запрошено %, срок %',
            b.batch_number, b.batch_id, b.remaining, NEW.quantity, b.expire_at;
    END IF;
    UPDATE ingredient_batch SET remaining = remaining - NEW.quantity,
        status = CASE WHEN remaining = NEW.quantity THEN 'depleted' ELSE 'active' END
    WHERE batch_id = b.batch_id;
    RETURN NEW;
END $$;

-- До CHECK выводим данные партии только для некорректного количества.
CREATE OR REPLACE TRIGGER stock_quantity BEFORE INSERT OR UPDATE
ON ingredient_writeoff FOR EACH ROW
WHEN (NEW.quantity IS NULL OR NEW.quantity <= 0)
EXECUTE FUNCTION update_stock();

-- Пропущенная ON CONFLICT строка не меняет остаток.
CREATE OR REPLACE TRIGGER stock_balance AFTER INSERT OR UPDATE OR DELETE
ON ingredient_writeoff FOR EACH ROW EXECUTE FUNCTION update_stock();

CREATE OR REPLACE PROCEDURE place_order(
    IN shop bigint, IN buyer bigint, IN staff bigint, IN items jsonb,
    IN kind text, IN zone bigint, IN address_text text, IN promo text,
    IN bonuses numeric, OUT new_id bigint)
LANGUAGE plpgsql SET search_path = deda_pizza, pg_catalog AS $$
DECLARE
    placed timestamp := statement_timestamp();
    balance numeric;
    item record;
    mod record;
    base_id bigint;
    partner_id bigint;
    partner bigint;
    delta numeric;
    line_id bigint;
    rule permissible_change%ROWTYPE;
    offer promocode%ROWTYPE;
    total numeric;
    discount numeric := 0;
BEGIN
    SELECT bonus_balance INTO balance FROM client
    WHERE client_id = buyer AND status = 'active' FOR UPDATE;
    IF NOT FOUND OR bonuses IS NULL OR bonuses < 0 OR bonuses > balance
       OR bonuses <> round(bonuses, 2) THEN
        RAISE EXCEPTION 'Клиент или бонусы недопустимы';
    END IF;
    IF NOT EXISTS (SELECT FROM restaurant WHERE restaurant_id = shop AND status = 'active')
       OR NOT EXISTS (SELECT FROM employee WHERE employee_id = staff
                      AND restaurant_id = shop AND status = 'active') THEN
        RAISE EXCEPTION 'Проверьте ресторан и сотрудника';
    END IF;
    IF items IS NULL OR jsonb_typeof(items) <> 'array' OR items = '[]' THEN
        RAISE EXCEPTION 'Нужны позиции заказа';
    END IF;
    IF kind = 'delivery' AND NOT EXISTS (
        SELECT FROM delivery_area WHERE area_id = zone AND restaurant_id = shop
          AND status = 'active' AND area_type = 'list'
          AND address_text = ANY(string_to_array(boundary, E'\n'))
          AND valid_from <= placed::date AND (valid_to IS NULL OR valid_to >= placed::date)
    ) THEN RAISE EXCEPTION 'Адрес вне зоны'; END IF;

    INSERT INTO customer_order(restaurant_id, client_id, order_type, delivery_area_id,
                               delivery_address, created_at)
    VALUES (shop, buyer, kind, zone, address_text, placed) RETURNING order_id INTO new_id;

    FOR item IN SELECT * FROM jsonb_to_recordset(items)
        AS i(pizza_id bigint, size_id bigint, quantity int, changes jsonb)
    LOOP
        SELECT r.recipe_id INTO base_id FROM recipe r
        JOIN pizza p USING (pizza_id) JOIN size s USING (size_id)
        WHERE r.pizza_id = item.pizza_id AND r.size_id = item.size_id
          AND r.status = 'active' AND p.status = 'active' AND s.status = 'active'
          AND r.valid_from <= placed::date AND (r.valid_to IS NULL OR r.valid_to >= placed::date)
        FOR SHARE OF r;
        IF NOT FOUND THEN RAISE EXCEPTION 'Нет действующего рецепта'; END IF;
        INSERT INTO order_item(order_id, pizza_id, size_id, recipe_id, quantity)
        VALUES (new_id, item.pizza_id, item.size_id, base_id, item.quantity)
        RETURNING order_item_id INTO line_id;

        partner := NULL;
        -- HALF обрабатываем до изменений конкретных половин.
        FOR mod IN SELECT m.*, coalesce(m.target_half, 'whole') AS side
            FROM jsonb_to_recordset(item.changes)
                AS m(change_id bigint, quantity int, target_half text)
            LEFT JOIN permissible_change c USING (change_id)
            ORDER BY (c.change_type = 'HALF') DESC NULLS LAST
        LOOP
            SELECT * INTO rule FROM permissible_change
            WHERE change_id = mod.change_id AND size_id = item.size_id
              AND pizza_id = CASE WHEN mod.side = 'partner' THEN partner ELSE item.pizza_id END
              AND status = 'active' AND valid_from <= placed::date
              AND (valid_to IS NULL OR valid_to >= placed::date) FOR SHARE;
            IF NOT FOUND THEN RAISE EXCEPTION 'Недопустимое изменение %', mod.change_id; END IF;
            partner_id := NULL;
            IF rule.change_type = 'HALF' THEN
                IF partner IS NOT NULL OR mod.side <> 'whole' THEN
                    RAISE EXCEPTION 'Повтор или неверная сторона HALF';
                END IF;
                partner := rule.pizza_partner_id;
                SELECT r.recipe_id, (r.base_price - b.base_price) * s.price_coefficient / 2
                INTO partner_id, delta
                FROM recipe r JOIN pizza p USING (pizza_id) JOIN size s USING (size_id)
                JOIN recipe b ON b.recipe_id = base_id
                WHERE r.pizza_id = partner AND r.size_id = item.size_id
                  AND r.status = 'active' AND p.status = 'active'
                  AND r.valid_from <= placed::date AND (r.valid_to IS NULL OR r.valid_to >= placed::date)
                FOR SHARE OF r;
                IF NOT FOUND THEN RAISE EXCEPTION 'Нет рецепта партнёра'; END IF;
            ELSE
                IF (partner IS NULL) <> (mod.side = 'whole') THEN
                    RAISE EXCEPTION 'Уточните половину';
                END IF;
                IF NOT EXISTS (
                    SELECT FROM ingredient_quantity q JOIN ingredient i USING (ingredient_id)
                    JOIN recipe r USING (recipe_id)
                    WHERE r.pizza_id = rule.pizza_id AND r.size_id = item.size_id
                      AND r.status = 'active' AND q.ingredient_id = rule.ingredient_id
                      AND i.status = 'active' AND
                      ((rule.change_type = 'REMOVE' AND q.is_removable)
                       OR (rule.change_type = 'ADD' AND i.is_topping
                           AND mod.quantity BETWEEN 1 AND rule.max_quantity))
                ) THEN RAISE EXCEPTION 'Неверный ингредиент или число порций'; END IF;
                delta := rule.price_delta
                         * CASE WHEN mod.side = 'whole' THEN 1 ELSE 0.5 END;
            END IF;
            INSERT INTO position_modification(order_item_id, size_id, change_id, change_type,
                ingredient_id, pizza_partner_id, partner_recipe_id, target_half, quantity,
                price_delta, created_at)
            VALUES (line_id, item.size_id, rule.change_id, rule.change_type, rule.ingredient_id,
                rule.pizza_partner_id, partner_id, mod.side, mod.quantity,
                delta, placed);
        END LOOP;
    END LOOP;
    SELECT total_amount INTO total FROM customer_order_price WHERE order_id = new_id;
    IF promo IS NOT NULL THEN
        SELECT * INTO offer FROM promocode WHERE code = promo AND status = 'active'
            AND placed >= valid_from AND placed < valid_to FOR UPDATE;
        IF NOT FOUND OR total < offer.min_order_amount
           OR (bonuses > 0 AND NOT offer.compatible_with_bonus)
           OR (offer.discount_type = 'free_delivery' AND kind <> 'delivery') THEN
            RAISE EXCEPTION 'Промокод неприменим';
        END IF;
        IF EXISTS (
            SELECT FROM applied_promocode a JOIN customer_order o USING (order_id)
            WHERE a.promocode_id = offer.promocode_id
            HAVING count(*) >= offer.usage_limit_total
                OR count(*) FILTER (WHERE o.client_id = buyer) >= offer.usage_limit_per_client
        ) THEN RAISE EXCEPTION 'Лимит промокода'; END IF;
        discount := CASE offer.discount_type
            WHEN 'percent' THEN round(total * offer.discount_value / 100, 2)
            WHEN 'fixed' THEN offer.discount_value ELSE 0 END;
        discount := least(discount, offer.max_discount_amount);
        INSERT INTO applied_promocode(order_id, promocode_id, code_snapshot,
            discount_type_snapshot, discount_value_snapshot, discount_amount, applied_by, applied_at)
        VALUES (new_id, offer.promocode_id, promo, offer.discount_type,
                offer.discount_value, discount, staff, placed);
    END IF;
    IF total - discount - bonuses < 1 OR EXISTS (
        SELECT FROM order_item_price WHERE order_id = new_id AND unit_price < 0
    ) THEN RAISE EXCEPTION 'Недопустимая сумма'; END IF;
    IF bonuses > 0 THEN
        UPDATE client SET bonus_balance = balance - bonuses WHERE client_id = buyer;
        INSERT INTO bonus_transaction(client_id, order_id, operation_type, amount,
                                      balance_after, created_by, created_at)
        VALUES (buyer, new_id, 'writeoff', bonuses, balance - bonuses, staff, placed);
    END IF;
    INSERT INTO status_event(order_id, status, employee_id, event_time)
    VALUES (new_id, 'accepted', staff, placed);
END $$;

CREATE OR REPLACE PROCEDURE make_route(
    IN courier bigint, IN orders bigint[], IN arrivals timestamp[], OUT new_id bigint)
LANGUAGE plpgsql SET search_path = deda_pizza, pg_catalog AS $$
DECLARE
    shop bigint;
    departure timestamp := statement_timestamp();
    previous_time timestamp := departure;
    o customer_order%ROWTYPE;
    i integer;
BEGIN
    SELECT restaurant_id INTO shop FROM employee
    WHERE employee_id = courier AND role = 'courier' AND status = 'active' FOR UPDATE;
    IF NOT FOUND OR EXISTS (SELECT FROM courier_route WHERE courier_id = courier
                           AND status IN ('planned','in_progress')) THEN
        RAISE EXCEPTION 'Курьер недоступен';
    END IF;
    IF coalesce(cardinality(orders),0) = 0 OR cardinality(orders) IS DISTINCT FROM cardinality(arrivals)
       OR array_ndims(orders) <> 1 OR array_ndims(arrivals) <> 1
       OR array_lower(orders,1) <> 1 OR array_lower(arrivals,1) <> 1 THEN
        RAISE EXCEPTION 'Проверьте списки точек и времени';
    END IF;
    PERFORM 1 FROM customer_order WHERE order_id = ANY(orders) ORDER BY order_id FOR UPDATE;
    INSERT INTO courier_route(restaurant_id, courier_id, route_date, planned_start_at,
                              actual_start_at, planned_end_at, status)
    VALUES (shop, courier, departure::date, departure, departure,
            arrivals[cardinality(orders)], 'in_progress') RETURNING route_id INTO new_id;
    FOR i IN 1..cardinality(orders) LOOP
        SELECT * INTO o FROM customer_order WHERE order_id = orders[i]
            AND restaurant_id = shop AND current_status = 'ready' AND order_type = 'delivery';
        IF NOT FOUND OR EXISTS (SELECT FROM route_point JOIN courier_route USING (route_id)
            WHERE order_id = orders[i] AND status IN ('planned','in_progress'))
            OR EXISTS (SELECT FROM status_event WHERE order_id = orders[i] AND event_time >= departure)
        THEN RAISE EXCEPTION 'Заказ % недоступен', orders[i]; END IF;
        IF arrivals[i] IS NULL OR arrivals[i] <= previous_time OR NOT EXISTS (
            SELECT FROM delivery_area WHERE area_id = o.delivery_area_id AND restaurant_id = shop
              AND status = 'active' AND area_type = 'list'
              AND o.delivery_address = ANY(string_to_array(boundary, E'\n'))
              AND valid_from <= departure::date AND (valid_to IS NULL OR valid_to >= arrivals[i]::date)
              AND arrivals[i] <= o.created_at + min_delivery_time * interval '1 minute'
        ) THEN RAISE EXCEPTION 'Зона или срок заказа %', orders[i]; END IF;
        INSERT INTO route_point(route_id, order_id, sequence, planned_arrival_at)
        VALUES (new_id, orders[i], i, arrivals[i]);
        UPDATE customer_order SET current_status = 'handed_to_courier' WHERE order_id = orders[i];
        INSERT INTO status_event(order_id, status, employee_id, event_time)
        VALUES (orders[i], 'handed_to_courier', courier, departure);
        previous_time := arrivals[i];
    END LOOP;
END $$;

RESET search_path;
