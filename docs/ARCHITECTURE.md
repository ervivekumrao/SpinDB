# Architecture & Design Blueprint: SpinDB

**SPDX-License-Identifier:** Apache-2.0  
**Copyright:** (c) 2024-2026 Vivek Umrao and SpinDB contributors.

---

## 1. Overview

SpinDB is a modular, multi-vendor container orchestrator designed to provision local development, integration testing, and CI/CD database instances with zero manual setup. It adopts a **Podman-first, rootless design** with seamless fallback to **Docker**, decoupling the CLI front-end from individual database engine implementations.

```mermaid
flowchart TD
    User([Developer / CI/CD Job]) --> CLI[bin/spinctl]
    
    subgraph Modular Subsystems [lib/ Core Modules]
        CLI --> Logger[lib/logger.sh<br/>ANSI & Logging]
        CLI --> Config[lib/config.sh<br/>Injection-Safe Parser]
        CLI --> Engine[lib/engine.sh<br/>OS & Runtime Selector]
        CLI --> Health[lib/health.sh<br/>Readiness Probing]
        CLI --> Lifecycle[lib/lifecycle.sh<br/>status, stop, seed, prune]
        CLI --> Snapshot[lib/snapshot.sh<br/>snapshot & restore]
        CLI --> Compose[lib/compose.sh<br/>spindb.yaml up/down]
        CLI --> Versions[lib/versions.sh<br/>TTL Cache & Versions]
    end

    subgraph Container Runtimes [Runtime Layer]
        Engine -->|Primary| Podman[Podman Engine<br/>Rootless & Daemonless]
        Engine -->|Fallback| Docker[Docker Engine<br/>Host Daemon]
    end

    subgraph Database Engines [Vendor Engine Catalog]
        Podman --> Catalog
        Docker --> Catalog
        Catalog --> RDBMS[MySQL / MariaDB / Postgres / MSSQL / Oracle / DB2]
        Catalog --> Cache[Redis / Valkey Cache]
        Catalog --> Analytics[ClickHouse Columnar OLAP]
        Catalog --> Distributed[CockroachDB Distributed SQL]
        Catalog --> CloudEmu[Snowflake Local Emulator]
        Catalog --> Lakehouse[Databricks Spark+Delta Lake]
    end
```

---

## 2. Component Subsystems

### Engine Catalog (`config/engine-catalog.json`)
- Defines canonical engine names, aliases, default and secondary ports, data paths, image repositories, default versions, property prefixes, and snapshot formats.
- `lib/catalog.sh` exposes catalog lookups to Bash modules and `lib/port.sh` uses the catalog before compatibility fallbacks.

### Stack Manifests
- `spindb.yaml`, `spindb.yml`, and JSON stack manifests support networks, services, versions, ports, volumes, TTLs, seeds, bind addresses, environment variables, init directories, and `depends_on`.
- Stack launch ordering follows `depends_on`; unresolved or circular dependencies fail before provisioning.
- `spinctl compose validate` validates duplicate names and empty service definitions.

### 2.1 CLI Frontend Layer (`bin/spinctl`)
- **`bin/spinctl`**: The primary executable adhering to POSIX standards. Uses robust, order-independent parameter parsing (`while [[ $# -gt 0 ]]`). Can be symlinked or added to `$PATH` as `spinctl`.

### 2.2 Container Engine & OS Diagnostics (`lib/engine.sh`)
- **Host OS Detection**: Inspects `/etc/os-release` and kernel parameters, identifying OS families: `debian_like`, `rhel_like`, `arch_like`, `alpine`, `macos`, and `WSL2`.
- **Pre-Flight Audit**: Verifies Bash $\ge$ 4.0, POSIX utilities (`awk`, `sed`, `grep`, `cut`, `tr`, `mktemp`, `curl`), and container engines.
- **Engine Priority Resolution**:
  1. Checks for `podman` in `$PATH`.
  2. If absent, checks for `docker`. When fallback occurs, renders a warning banner with the exact package manager installation command for the detected OS.
  3. If both engines are absent, halts execution safely with status code 1 and outputs complete installation workflows.

### 2.3 Configuration & Secret Governance (`lib/config.sh`)
- **Exact Line-Anchored Property Extraction**: Replaces vulnerable substring grepping with exact boundary matching:
  ```bash
  awk -F '=' -v k="${key}" '$1 == k { sub(/^[^=]*=/, ""); gsub(/\r/, ""); print; exit }'
  ```
- **Password Integrity**: Preserves complex passwords containing equals signs (`=`), slashes (`/`), and ampersands (`&`) without string truncation or sed command injection.
- **Hierarchical Precedence**:
  1. Command-line flags (`-p`, `-n`, `-t`, etc.)
  2. Local environment override files (`Database.properties.local` or `config/database.env`)
  3. Version-controlled defaults ([Database.properties](file:///home/user/work/DatabaseCreator/Database.properties))

### 2.4 Health Probing & Native OCI Health Monitoring (`lib/health.sh`)
- **Native OCI Health Probe Injection**: Dynamically injects port-aware `--health-cmd`, `--health-interval`, and `--health-start-period` flags at runtime, allowing containers to report accurate OCI lifecycle health states (`starting`, `healthy`, `unhealthy`).
- **Port-Aware Internal Probing**: Parameterizes internal daemon ports (`${INTERNAL_PORT}`) so health checks succeed even when host-to-container port mappings vary.
- **Dual-Tier Socket & Health Handshake**: Combines engine inspection (`.State.Health.Status == "healthy"`) with direct host TCP socket polling (`/dev/tcp/127.0.0.1/${port}`) on a 1-second interval, eliminating false-positive startup reports.
- **Fail-Fast Crash Detection**: Continuously monitors container PID lifecycle. If the process crashes or enters `unhealthy`/`exited` state, logs are dumped immediately, preventing long timeouts.

### 2.5 Lifecycle Controller & Native Client Routing (`lib/lifecycle.sh`)
- Provides unified shorthand subcommands:
  - `spinctl status [name]`: Inspect running instances, queried via standardized `app=spindb` OCI labels.
  - `spinctl start <name>`: Start a stopped container.
  - `spinctl restart <name>`: Gracefully restart a container.
  - `spinctl stop [name|--all]`: Gracefully terminate container process(es).
  - `spinctl logs <name>`: Stream container log output.
  - `spinctl rm [name|--all]`: Cleanly tear down and remove container(s).
  - `spinctl connect <name>`: Launch an interactive terminal directly into the container's native CLI (`psql`, `mysql`, `redis-cli`, `mongosh`, `clickhouse-client`, `sqlcmd`).
  - `spinctl env <name>`: Output connection credentials and JDBC connection strings in `.env` format.
  - `spinctl versions [vendor]`: Inspect available images, recommended LTS releases, and micro-variants.

### 2.6 Version Discovery & TTL Caching Subsystem (`lib/versions.sh`)
- **Multi-Variant Naming Scheme**: Produces collision-free instance names in `<engine>-<version>-<port>` format (e.g. `postgres-16.1-5432`) when `-v` is explicit, while preserving `<engine>-<port>` for default/latest runs.
- **12–24h TTL Caching**: Caches remote registry tag metadata in `~/.cache/spindb/versions/<engine>.cache`. Queries execute in < 5ms without network calls during the TTL window.
- **Offline & Air-Gapped Resilience**: Combines locally downloaded images (`docker/podman images`), a built-in curated catalog, and dynamic registry probes with 2-second timeout and offline graceful fallback.

---

## 3. Storage Architecture & Persistent Volumes

By default, container filesystems write to an ephemeral copy-on-write overlay. SpinDB provides persistent storage binding via `-d / --data-dir`:

| Engine | Internal Data Mount Path | Host Volume Recommendation |
| :--- | :--- | :--- |
| **MySQL / MariaDB** | `/var/lib/mysql` | Host directory or named volume |
| **PostgreSQL / pgvector** | `/var/lib/postgresql/data` | Host directory with user write permissions |
| **Microsoft SQL Server** | `/var/opt/mssql` | Host directory |
| **Oracle Database Free** | `/opt/oracle/oradata` | Fast NVMe / SSD mount |
| **MongoDB** | `/data/db` | Host directory |
| **IBM DB2** | `/database` | Host directory |
| **Redis / Valkey** | `/data` | Host directory (AOF/RDB persistence) |
| **ClickHouse** | `/var/lib/clickhouse` | High-throughput disk volume |
| **CockroachDB** | `/cockroach/cockroach-data` | High-throughput distributed storage |
| **Snowflake Emulator** | `/data` | Host directory |
| **Databricks / Spark Delta** | `/opt/spark/data` | Parquet / Delta Lake storage directory |

When running with **Podman**, the flag `:Z` is automatically appended to volume mappings, instructing SELinux to configure container private unshared labels safely.

---

## 4. Security & Isolation Architecture

1. **Rootless by Default**:
   Podman maps the container's root user (`UID 0`) to an unprivileged subuid range on the host machine. If a container break occurs, the process has zero privileges on the host kernel. Automatic operational fallback to Docker occurs if rootless namespaces are unconfigured.
2. **Localhost Network Isolation (127.0.0.1)**:
   Container ports default to host binding `127.0.0.1` instead of `0.0.0.0`, protecting local databases from unauthorized external access over the local network.
3. **No Plaintext Passwords in Image Layers**:
   Credentials are provided at runtime via environment parameters rather than baked into Dockerfile layers or image metadata.
4. **Elimination of Superuser Privileges**:
   Universal `--privileged=true` is eliminated across all engines; targeted capabilities (`--cap-add SYS_ADMIN --device /dev/fuse`) are granted solely when required (e.g. Oracle ADB Free).
5. **Hardened File Permissions & Idempotent DDL**:
   All container scripts are created with `0755` and SQL files with `0644`. All DDL statements use `IF NOT EXISTS` guards to ensure safe volume re-attachment and restarts.
6. **Deterministic Resource Management**:
   Support for `--memory` and `--cpus` prevents noisy-neighbor resource exhaustion.

