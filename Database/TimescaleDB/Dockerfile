# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

ARG DB_VERSION=latest-pg16
FROM timescale/timescaledb:${DB_VERSION}
LABEL maintainer="Vivek Umrao and SpinDB contributors"

EXPOSE 5432

ENV LANG=en_US.utf8
ENV POSTGRES_DB=tsdb
ENV POSTGRES_USER=userid
ENV POSTGRES_PASSWORD=POSTGRES_PASSWORD_VALUE
ENV POSTGRES_SCHEMA=userdata
ENV POSTGRES_HOST_AUTH_METHOD=scram-sha-256
ENV DEBIAN_FRONTEND=noninteractive
COPY --chmod=0644 setupDB.sql /docker-entrypoint-initdb.d/

RUN sed -i -e "s/userid/${POSTGRES_USER}/g" /docker-entrypoint-initdb.d/setupDB.sql && \
    sed -i -e "s/userdata/${POSTGRES_SCHEMA}/g" /docker-entrypoint-initdb.d/setupDB.sql

HEALTHCHECK --interval=30s --timeout=10s --start-period=20s --retries=10 CMD pg_isready -U "${POSTGRES_USER}" -d "${POSTGRES_DB}"
