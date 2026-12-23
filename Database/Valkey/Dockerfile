# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.
ARG DB_VERSION=8-alpine
FROM docker.io/valkey/valkey:${DB_VERSION}

EXPOSE 6380
CMD ["valkey-server", "--port", "6380", "--appendonly", "yes"]
