#!/bin/bash
# Creates the role the Orders service connects with.
# Runs once, on first start with an empty data volume, after the Products
# schema/seed and the Orders schema (the tables must exist before the GRANT).
# Name and password come from the environment; nothing is written here.
# The password can also come from a file (ORDERS_DB_PASSWORD_FILE, e.g. a mounted
# secret): if that variable is set, the file wins over ORDERS_DB_PASSWORD.
# Least privilege: read products, insert and read orders. No UPDATE or DELETE.
# SELECT on the order tables is safe only because row-level security (see
# 04-orders-schema.sql) limits it to the rows of the customer in app.user_id.
set -e

if [ -n "${ORDERS_DB_PASSWORD_FILE:-}" ]; then
  ORDERS_DB_PASSWORD="$(tr -d '\r\n' < "$ORDERS_DB_PASSWORD_FILE")"
fi

: "${ORDERS_DB_USER:?Set ORDERS_DB_USER}"
: "${ORDERS_DB_PASSWORD:?Set ORDERS_DB_PASSWORD}"

# psql variables (:"role" as identifier, :'pw' as literal) quote the values
# safely. The heredoc is quoted so the shell does not expand anything in it.
psql -v ON_ERROR_STOP=1 \
     -v role="$ORDERS_DB_USER" -v pw="$ORDERS_DB_PASSWORD" \
     --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<'EOSQL'
CREATE ROLE :"role" LOGIN PASSWORD :'pw'
  NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
GRANT CONNECT ON DATABASE :"DBNAME" TO :"role";
GRANT USAGE ON SCHEMA public TO :"role";
GRANT SELECT ON public.products TO :"role";
GRANT INSERT, SELECT ON public.orders, public.order_items TO :"role";
EOSQL
