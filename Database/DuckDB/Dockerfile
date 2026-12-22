# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

ARG DB_VERSION=3.12-slim
FROM python:${DB_VERSION}
LABEL maintainer="Vivek Umrao and SpinDB contributors"

EXPOSE 8088

ENV DUCKDB_PORT=8088
ENV DUCKDB_PATH=/data/spindb.duckdb
ENV DUCKDB_INIT_SQL=/setupDB.sql

RUN pip install --no-cache-dir duckdb && mkdir -p /data /app

COPY --chmod=0755 entrypoint.sh /docker-entrypoint.sh
COPY --chmod=0755 duckdb_server.py /app/duckdb_server.py
COPY --chmod=0644 setupDB.sql /setupDB.sql

VOLUME ["/data"]

ENTRYPOINT ["/docker-entrypoint.sh"]

HEALTHCHECK --interval=10s --timeout=5s --start-period=3s --retries=5 CMD python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8088/health', timeout=3)" || exit 1
