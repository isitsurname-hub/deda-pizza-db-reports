-- Только для чистой тестовой базы ЛР4. Выполнять по шагам в двух редакторах с независимыми соединениями.
-- Подготовка и контроль вне BEGIN в режиме autocommit. Не запускать весь файл одной командой.
CREATE SCHEMA experiment;
CREATE TABLE experiment.batch AS
SELECT batch_id, ingredient_id, 10::integer AS remaining
FROM deda_pizza.ingredient_batch WHERE batch_id IN (-1,-2);
CREATE TABLE experiment.expense(batch_id bigint, qty integer);

-- 8.1. Последовательно
DELETE FROM experiment.expense;
UPDATE experiment.batch SET remaining=10;
-- T1
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T1
CREATE TEMP TABLE request ON COMMIT DROP AS
SELECT batch_id,remaining FROM experiment.batch
WHERE batch_id=-1 AND remaining>=7;
-- T1
UPDATE experiment.batch b SET remaining=r.remaining-7
FROM request r WHERE b.batch_id=r.batch_id RETURNING b.remaining;
-- T1
INSERT INTO experiment.expense SELECT batch_id,7 FROM request;
-- T1
COMMIT;
-- T2
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T2
CREATE TEMP TABLE request ON COMMIT DROP AS
SELECT batch_id,remaining FROM experiment.batch
WHERE batch_id=-1 AND remaining>=7;
-- T2
UPDATE experiment.batch b SET remaining=r.remaining-7
FROM request r WHERE b.batch_id=r.batch_id RETURNING b.remaining;
-- T2
INSERT INTO experiment.expense SELECT batch_id,7 FROM request;
-- T2
COMMIT;
-- Контроль
SELECT b.batch_id, b.remaining, coalesce(sum(e.qty),0) AS spent
FROM experiment.batch b LEFT JOIN experiment.expense e USING(batch_id)
GROUP BY b.batch_id,b.remaining ORDER BY b.batch_id DESC;

-- 8.2. Гонка
DELETE FROM experiment.expense;
UPDATE experiment.batch SET remaining=10;
-- T1
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T2
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T1
CREATE TEMP TABLE request ON COMMIT DROP AS
SELECT batch_id,remaining FROM experiment.batch
WHERE batch_id=-1 AND remaining>=7;
-- T1
SELECT remaining FROM request;
-- T2
CREATE TEMP TABLE request ON COMMIT DROP AS
SELECT batch_id,remaining FROM experiment.batch
WHERE batch_id=-1 AND remaining>=7;
-- T2
SELECT remaining FROM request;
-- T1
UPDATE experiment.batch b SET remaining=r.remaining-7
FROM request r WHERE b.batch_id=r.batch_id RETURNING b.remaining;
-- T1
INSERT INTO experiment.expense SELECT batch_id,7 FROM request;
-- T1
COMMIT;
-- T2
UPDATE experiment.batch b SET remaining=r.remaining-7
FROM request r WHERE b.batch_id=r.batch_id RETURNING b.remaining;
-- T2
INSERT INTO experiment.expense SELECT batch_id,7 FROM request;
-- T2
COMMIT;
-- Контроль
SELECT b.batch_id, b.remaining, coalesce(sum(e.qty),0) AS spent
FROM experiment.batch b LEFT JOIN experiment.expense e USING(batch_id)
GROUP BY b.batch_id,b.remaining ORDER BY b.batch_id DESC;

-- 8.3. FOR UPDATE
DELETE FROM experiment.expense;
UPDATE experiment.batch SET remaining=10;
-- T1
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T2
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T1
CREATE TEMP TABLE request ON COMMIT DROP AS
SELECT batch_id,remaining FROM experiment.batch
WHERE batch_id=-1 AND remaining>=7 FOR UPDATE;
-- T2
CREATE TEMP TABLE request ON COMMIT DROP AS
SELECT batch_id,remaining FROM experiment.batch
WHERE batch_id=-1 AND remaining>=7 FOR UPDATE;
-- Не ждать ответа. Перейти в T1.
-- T1
UPDATE experiment.batch b SET remaining=r.remaining-7
FROM request r WHERE b.batch_id=r.batch_id RETURNING b.remaining;
-- T1
INSERT INTO experiment.expense SELECT batch_id,7 FROM request;
-- T1
COMMIT;
-- T2
-- завершение ожидавшей команды
-- T2
UPDATE experiment.batch b SET remaining=r.remaining-7
FROM request r WHERE b.batch_id=r.batch_id RETURNING b.remaining;
-- T2
INSERT INTO experiment.expense SELECT batch_id,7 FROM request;
-- T2
COMMIT;
-- Контроль
SELECT b.batch_id, b.remaining, coalesce(sum(e.qty),0) AS spent
FROM experiment.batch b LEFT JOIN experiment.expense e USING(batch_id)
GROUP BY b.batch_id,b.remaining ORDER BY b.batch_id DESC;

-- 8.4. Атомарный UPDATE
DELETE FROM experiment.expense;
UPDATE experiment.batch SET remaining=10;
-- T1
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T2
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T1
WITH changed AS (
    UPDATE experiment.batch SET remaining=remaining-7
    WHERE batch_id=-1 AND remaining>=7 RETURNING batch_id
)
INSERT INTO experiment.expense SELECT batch_id,7 FROM changed RETURNING qty;
-- T2
WITH changed AS (
    UPDATE experiment.batch SET remaining=remaining-7
    WHERE batch_id=-1 AND remaining>=7 RETURNING batch_id
)
INSERT INTO experiment.expense SELECT batch_id,7 FROM changed RETURNING qty;
-- Не ждать ответа. Перейти в T1.
-- T1
COMMIT;
-- T2
-- завершение ожидавшей команды
-- T2
COMMIT;
-- Контроль
SELECT b.batch_id, b.remaining, coalesce(sum(e.qty),0) AS spent
FROM experiment.batch b LEFT JOIN experiment.expense e USING(batch_id)
GROUP BY b.batch_id,b.remaining ORDER BY b.batch_id DESC;

-- 8.5. Deadlock
DELETE FROM experiment.expense;
UPDATE experiment.batch SET remaining=10;
-- T1
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T2
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T1
SELECT remaining FROM experiment.batch WHERE batch_id=-1 FOR UPDATE;
-- T2
SELECT remaining FROM experiment.batch WHERE batch_id=-2 FOR UPDATE;
-- T2
SELECT remaining FROM experiment.batch WHERE batch_id=-1 FOR UPDATE;
-- Не ждать ответа. Перейти в T1.
-- T1
SELECT remaining FROM experiment.batch WHERE batch_id=-2 FOR UPDATE;
-- T2
-- завершение ожидавшей команды
-- В этом прогоне ошибка 40P01. При иной жертве поменять роли после ошибки.
-- T2
ROLLBACK;
-- T1
UPDATE experiment.batch SET remaining=remaining-1
WHERE batch_id IN (-1,-2) AND remaining>=1;
-- T1
INSERT INTO experiment.expense VALUES(-1,1),(-2,1);
-- T1
COMMIT;
-- Контроль
SELECT b.batch_id, b.remaining, coalesce(sum(e.qty),0) AS spent
FROM experiment.batch b LEFT JOIN experiment.expense e USING(batch_id)
GROUP BY b.batch_id,b.remaining ORDER BY b.batch_id DESC;

-- 8.6. Общий порядок
DELETE FROM experiment.expense;
UPDATE experiment.batch SET remaining=10;
-- T1
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T2
BEGIN ISOLATION LEVEL READ COMMITTED;
-- T1
SELECT remaining FROM experiment.batch WHERE batch_id=-1 FOR UPDATE;
-- T2
SELECT remaining FROM experiment.batch WHERE batch_id=-1 FOR UPDATE;
-- Не ждать ответа. Перейти в T1.
-- T1
SELECT remaining FROM experiment.batch WHERE batch_id=-2 FOR UPDATE;
-- T1
UPDATE experiment.batch SET remaining=remaining-1
WHERE batch_id IN (-1,-2) AND remaining>=1;
-- T1
INSERT INTO experiment.expense VALUES(-1,1),(-2,1);
-- T1
COMMIT;
-- T2
-- завершение ожидавшей команды
-- T2
SELECT remaining FROM experiment.batch WHERE batch_id=-2 FOR UPDATE;
-- T2
UPDATE experiment.batch SET remaining=remaining-1
WHERE batch_id IN (-1,-2) AND remaining>=1;
-- T2
INSERT INTO experiment.expense VALUES(-1,1),(-2,1);
-- T2
COMMIT;
-- Контроль
SELECT b.batch_id, b.remaining, coalesce(sum(e.qty),0) AS spent
FROM experiment.batch b LEFT JOIN experiment.expense e USING(batch_id)
GROUP BY b.batch_id,b.remaining ORDER BY b.batch_id DESC;
