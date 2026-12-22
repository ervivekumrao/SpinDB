# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

ARG DB_VERSION=latest
FROM ghcr.io/oracle/adb-free:$DB_VERSION
#FROM ghcr.io/oracle/adb-free:latest
#FROM ghcr.io/oracle/adb-free:latest-23ai
LABEL maintainer="Vivek Umrao and SpinDB contributors"
EXPOSE 1521

#ENV WORKLOAD_TYPE ADW
ENV WORKLOAD_TYPE ATP
ENV WALLET_PASSWORD WALLET_PASSWORD_VALUE
ENV ADMIN_PASSWORD ADMIN_PASSWORD_VALUE
ENV DATABASE_NAME DATABASE_NAME_VALUE
ENV USER_NAME USER_NAME_VALUE
ENV USER_PASSWORD USER_PASSWORD_VALUE

COPY --chmod=0644 setupDB.sql /u01/scripts/setupDB.sql

COPY --chmod=0755 run-setup.sh /u01/scripts/run-setup.sh

# Invoke runtime setup script right before the upstream container tails the alert log.
RUN sed -i -e 's|# Tail on alert log and wait (otherwise container will exit)|/u01/scripts/run-setup.sh\n\n# Tail on alert log and wait (otherwise container will exit)|g' /u01/scripts/entrypoint.sh