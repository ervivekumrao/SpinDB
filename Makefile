# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

.PHONY: help preflight check lint test test-unit test-smoke test-concurrent status clean stop studio ui prune up down mysql mariadb postgres pgvector postgis timescaledb mssql oracle db2 mongodb redis valkey libsql clickhouse cockroach snowflake duckdb databricks

help:
	@echo "SpinDB (spinctl) - Automation & Orchestration Tasks"
	@echo ""
	@echo "Usage: make [target]"
	@echo ""
	@echo "Quality & Testing Targets:"
	@echo "  preflight       Run host environment and library pre-flight checkup"
	@echo "  lint            Run bash syntax & license header validation"
	@echo "  test            Run comprehensive test suite (lint + unit + smoke + live + concurrency)"
	@echo "  test-unit       Run modular unit tests only"
	@echo "  test-smoke      Run regression smoke tests only"
	@echo "  test-concurrent Run real-time high-concurrency production stress tests"
	@echo "  status          Show running database containers"
	@echo "  studio          Launch browser-based SQL Client UI (DBeaver-style Web Studio)"
	@echo "  ui              Alias for studio"
	@echo "  up              Launch multi-database stack from spindb.yaml"
	@echo "  down            Tear down multi-database stack from spindb.yaml"
	@echo "  prune           Remove expired TTL containers"
	@echo "  stop            Stop all running database containers"
	@echo "  clean           Safely prune dangling build cache"
	@echo ""
	@echo "Quick Engine Launchers:"
	@echo "  mysql        Launch MySQL container"
	@echo "  mariadb      Launch MariaDB container"
	@echo "  postgres     Launch PostgreSQL container"
	@echo "  pgvector     Launch PostgreSQL with pgvector AI container"
	@echo "  postgis      Launch PostGIS spatial GIS container"
	@echo "  timescaledb  Launch TimescaleDB time-series container"
	@echo "  mssql        Launch SQL Server container"
	@echo "  oracle       Launch Oracle Free container"
	@echo "  db2          Launch IBM DB2 container"
	@echo "  mongodb      Launch MongoDB container"
	@echo "  redis        Launch Redis cache container"
	@echo "  valkey       Launch Valkey cache container"
	@echo "  libsql       Launch libSQL (Turso) container"
	@echo "  clickhouse   Launch ClickHouse analytics container"
	@echo "  cockroach    Launch CockroachDB container"
	@echo "  snowflake    Launch Snowflake local emulator container"
	@echo "  duckdb       Launch DuckDB analytical SQL container"
	@echo "  databricks   Launch Databricks Spark+Delta container"

preflight check:
	@./bin/spinctl --preflight

lint:
	@chmod +x tests/lint.sh && ./tests/lint.sh

test:
	@chmod +x tests/run_all_tests.sh && ./tests/run_all_tests.sh

test-unit:
	@for t in tests/unit/test_*.sh; do chmod +x $$t && ./$$t || exit 1; done
	@python3 -m unittest discover -s tests/unit -p "test_*.py" -v

test-smoke:
	@chmod +x tests/smoke_test.sh && ./tests/smoke_test.sh

test-concurrent:
	@chmod +x tests/integration/high_concurrency_production_test.sh && ./tests/integration/high_concurrency_production_test.sh

status:
	@./bin/spinctl status

studio ui:
	@./bin/spinctl studio

mysql:
	@./bin/spinctl -t mysql -p 3306 -n local-mysql

mariadb:
	@./bin/spinctl -t mariadb -p 3306 -n local-mariadb

postgres:
	@./bin/spinctl -t postgres -p 5432 -n local-postgres

pgvector:
	@./bin/spinctl -t pgvector -p 5432 -n local-pgvector

postgis:
	@./bin/spinctl -t postgis -p 5432 -n local-postgis

timescaledb:
	@./bin/spinctl -t timescaledb -p 5432 -n local-timescaledb

mssql:
	@./bin/spinctl -t mssql -p 1433 -n local-mssql

oracle:
	@./bin/spinctl -t oracle -p 1521 -n local-oracle

db2:
	@./bin/spinctl -t db2 -p 50000 -n local-db2

mongodb:
	@./bin/spinctl -t mongodb -p 27017 -n local-mongodb

redis:
	@./bin/spinctl -t redis -p 6379 -n local-redis

valkey:
	@./bin/spinctl -t valkey -p 6380 -n local-valkey

libsql:
	@./bin/spinctl -t libsql -p 8089 -n local-libsql

clickhouse:
	@./bin/spinctl -t clickhouse -p 8123 -n local-clickhouse

cockroach:
	@./bin/spinctl -t cockroach -p 26257 -n local-cockroach

snowflake:
	@./bin/spinctl -t snowflake -p 8080 -n local-snowflake

duckdb:
	@./bin/spinctl -t duckdb -p 8088 -n local-duckdb

databricks:
	@./bin/spinctl -t databricks -p 10000 -n local-databricks

up:
	@./bin/spinctl up

down:
	@./bin/spinctl down

prune:
	@./bin/spinctl prune --expired

stop:
	@./bin/spinctl stop --all

clean:
	@rm -rf build.* tmp/
	@echo "Cleaned build artifacts."
