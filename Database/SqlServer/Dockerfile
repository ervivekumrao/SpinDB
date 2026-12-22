# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

ARG DB_VERSION=2022-latest
FROM mcr.microsoft.com/mssql/server:${DB_VERSION}
#FROM mcr.microsoft.com/mssql/server:${DB_VERSION}-latest
LABEL maintainer="Vivek Umrao and SpinDB contributors"
EXPOSE 1433

ENV ACCEPT_EULA Y
# SQL Server admin account name is sa
ENV MSSQL_SA_PASSWORD MSSQL_SA_PASSWORD_VALUE
ENV MSSQL_DB MSSQL_DB_VALUE
ENV MSSQL_USER MSSQL_USER_VALUE
ENV MSSQL_PASSWORD MSSQL_PASSWORD_VALUE
ENV MSSQL_SCHEMA MSSQL_SCHEMA_VALUE
ENV MSSQL_PID Developer
ENV MSSQL_TCP_PORT 1433

WORKDIR /var/custom
COPY --chmod=0755 entrypoint.sh /var/custom/entrypoint.sh
COPY --chmod=0644 setupDB.sql /var/custom/setupDB.sql

# setupDB.sql is templated at container startup (not build time) to avoid baking secrets into image layers.
ENTRYPOINT ["bash", "/var/custom/entrypoint.sh"]

HEALTHCHECK --interval=60s --timeout=15s --start-period=60s --retries=10 CMD sh -c 'if [ -x /opt/mssql-tools/bin/sqlcmd ]; then SQLCMD_PATH=/opt/mssql-tools/bin/sqlcmd; else SQLCMD_PATH=/opt/mssql-tools18/bin/sqlcmd; fi; SQLCMDPASSWORD="${MSSQL_SA_PASSWORD}" "${SQLCMD_PATH}" -S localhost -U sa -C -Q "SELECT 1" || exit 1'