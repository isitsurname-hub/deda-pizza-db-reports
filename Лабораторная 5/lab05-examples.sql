\set ON_ERROR_STOP on
BEGIN;
\ir lab05-fixture.sql
\ir ../../db/queries/01-pizza-sales.sql
\ir ../../db/queries/02-kitchen-performance.sql
\ir ../../db/queries/03-ingredient-consumption.sql
\ir ../../db/queries/04-courier-performance.sql
\ir ../../db/queries/05-promocode-performance.sql
ROLLBACK;
