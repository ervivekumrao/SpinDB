// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2024-2026 Vivek Umrao and SpinDB contributors.

    let state = {
      containers: [],
      selectedContainer: null,
      selectedTable: null, // { container, schema, table }
      activeTab: "data", // "data", "structure", "ddl", "sql"
      drivers: {},
      rawPassword: "",
      showPassword: false,
      lastQueryResult: null,
      customJdbcUrls: {}, // containerName -> user-modified/appended JDBC URL
      connectedDbs: {}, // containerName -> boolean
      treeSchemas: {}, // containerName -> tables array
      treeExpanded: {}, // "c:name" or "s:cName:sName" -> boolean
      allExpanded: false,
      consoles: [
        { id: 1, name: "Console 1", query: "", result: null, timeMs: null, error: null }
      ],
      activeConsoleId: 1,
      nextConsoleId: 2,
      gridData: { columns: [], rows: [] },
      gridSort: { colIndex: -1, direction: "asc" },
      gridSearchQuery: "",
      gridPage: 1,
      gridPageSize: 50,
      activeDdl: "",
      currentSnippetLang: "spring",
      treeFilter: "",
      pendingSpins: [],
      statsByContainer: {}
    };

    function getApiHeaders() {
      const headers = { "Content-Type": "application/json" };
      if (window.__STUDIO_TOKEN__) {
        headers["X-SpinDB-Token"] = window.__STUDIO_TOKEN__;
      }
      return headers;
    }

    function escapeHtml(str) {
      return String(str ?? "")
        .replace(/&/g, "&amp;")
        .replace(/</g, "&lt;")
        .replace(/>/g, "&gt;")
        .replace(/"/g, "&quot;")
        .replace(/'/g, "&#39;");
    }

    function applySavedTheme() {
      const saved = localStorage.getItem("spindb_theme") || "dark";
      const btn = document.getElementById("btn-theme-toggle");
      if (saved === "light") {
        document.body.classList.add("light-theme");
        if (btn) btn.textContent = "🌙 Dark";
      } else {
        document.body.classList.remove("light-theme");
        if (btn) btn.textContent = "☀️ Light";
      }
    }

    function toggleTheme() {
      const next = document.body.classList.contains("light-theme") ? "dark" : "light";
      localStorage.setItem("spindb_theme", next);
      applySavedTheme();
    }

    function initApp() {
      applySavedTheme();
      // 1. Immediately hydrate with server-injected data on page load
      if (window.__INITIAL_CONTAINERS__ && window.__INITIAL_DRIVERS__) {
        state.containers = window.__INITIAL_CONTAINERS__;
        state.drivers = window.__INITIAL_DRIVERS__;
        if (state.containers.length > 0) {
          const initial = (window.__INITIAL_TARGET__ &&
            state.containers.find(c => c.name === window.__INITIAL_TARGET__)) || state.containers[0];
          state.connectedDbs = { [initial.name]: true };
          state.treeExpanded = { ["c:" + initial.name]: true };
          selectContainer(initial, true);
        } else {
          showEmptyDatabaseState();
        }
        renderTree();
      }
      renderConsoleTabs();
      setupKeybindings();
      setupJdbcInputListener();

      // 2. Initial background load and silent polling
      loadAllData(false);
      refreshContainerStats();
      setInterval(() => loadAllData(false), 3500);
      setInterval(refreshContainerStats, 7000);
    }

    window.addEventListener('error', function(event) {
      console.error('SpinDB Studio UI error:', event.error || event.message);
      showToast('UI Warning: ' + (event.message || 'Script error'), true);
    });

    if (document.readyState === "loading") {
      document.addEventListener("DOMContentLoaded", initApp);
    } else {
      initApp();
    }

    function setupKeybindings() {
      const editor = document.getElementById("sql-editor");
      if (!editor) return;
      editor.addEventListener("keydown", (e) => {
        if ((e.ctrlKey || e.metaKey) && e.key === "Enter") {
          e.preventDefault();
          runQuery();
        }
      });
    }

    function setupJdbcInputListener() {
      const input = document.getElementById("jdbc-input");
      if (!input) return;
      input.addEventListener("input", () => {
        if (state.selectedContainer) {
          state.customJdbcUrls[state.selectedContainer.name] = input.value;
          // Hide stale reconnect message when user edits
          const box = document.getElementById("reconnect-status-box");
          if (box) box.style.display = "none";
        }
      });
    }

    function getEngineIcon(engine) {
      switch ((engine || "").toLowerCase()) {
        case "postgres":
        case "pgvector":
        case "postgis":
        case "timescaledb":
          return "🐘";
        case "redis":
          return "🔴";
        case "valkey":
          return "🔑";
        case "libsql":
          return "🪶";
        case "mysql":
        case "mariadb":
          return "🐬";
        case "clickhouse":
          return "⚡";
        case "mssql":
          return "🏢";
        case "oracle":
          return "⭕";
        case "mongodb":
          return "🍃";
        case "cockroach":
          return "🪳";
        case "snowflake":
        case "duckdb":
          return "❄️";
        case "databricks":
          return "🧱";
        default:
          return "🗄️";
      }
    }

    function onTreeFilterInput(val) {
      state.treeFilter = (val || "").trim().toLowerCase();
      const clearBtn = document.getElementById("tree-filter-clear");
      if (clearBtn) clearBtn.style.display = state.treeFilter ? "block" : "none";
      renderTree();
    }

    function clearTreeFilter() {
      const input = document.getElementById("tree-search");
      if (input) input.value = "";
      onTreeFilterInput("");
    }

    function openSqlConsoleFor(containerName) {
      const c = state.containers.find(x => x.name === containerName);
      if (c) {
        connectAndSelectDatabase(c);
      }
      const tabBtn = document.querySelector('.tab[data-tab="query"]');
      if (tabBtn) tabBtn.click();
      const editor = document.getElementById("sql-editor");
      if (editor) editor.focus();
      showToast(`Switched to SQL Console for '${containerName}'`);
    }

    function copyJdbcUrlFor(containerName) {
      const c = state.containers.find(x => x.name === containerName);
      if (!c) return;
      const url = c.jdbcUrl || (document.getElementById("jdbc-input") && document.getElementById("jdbc-input").value) || "";
      if (!url) {
        showToast(`No JDBC URL available for ${containerName}`, true);
        return;
      }
      navigator.clipboard.writeText(url).then(() => {
        showToast(`📋 Copied JDBC URL for ${containerName}!`);
      }).catch(() => {
        showToast("Failed to copy URL to clipboard", true);
      });
    }

    function renderTree() {
      const treeEl = document.getElementById("db-tree");
      const countEl = document.getElementById("db-count");
      const runningNames = new Set((state.containers || []).map(c => c.name));
      const activePending = (state.pendingSpins || []).filter(p => p.status !== "ready" && !runningNames.has(p.name));
      if (countEl) countEl.textContent = state.containers.length + (activePending.length > 0 ? ` (+${activePending.length} pending)` : "");
      if (!treeEl) return;
      treeEl.innerHTML = "";

      // Render pending or recently failed spin operations at top of navigator
      if (state.pendingSpins && state.pendingSpins.length > 0) {
        state.pendingSpins.forEach(p => {
          if (p.status === "ready" || runningNames.has(p.name)) return;
          const isFailed = p.status === "failed";
          const node = document.createElement("div");
          node.className = "tree-node " + (isFailed ? "failed-node" : "pending-node");

          const row = document.createElement("div");
          row.className = "tree-row";
          row.style.cursor = "pointer";
          row.onclick = () => openSpinLogsModal(p.id);

          const badgeClass = isFailed ? "badge-danger" : "badge-warning";
          const statusText = isFailed ? "❌ Failed" : (p.status === "pulling" ? "⏳ Pulling Image..." : (p.status === "starting" ? "⚡ Starting..." : "⏳ Launching..."));

          row.innerHTML = `
            ${isFailed ? '<span style="font-size:0.8rem; margin-right:2px;">⚠️</span>' : '<span class="spinner-ring" style="width:12px; height:12px; border-width:2px; margin-right:4px;"></span>'}
            <span class="tree-icon">${getEngineIcon(p.engine)}</span>
            <span class="tree-label" style="font-style:italic; color:${isFailed ? '#fca5a5' : '#7dd3fc'};" title="Click to view live container logs">${escapeHtml(p.name)}</span>
            <span class="tree-engine-badge ${escapeHtml(badgeClass)}" style="font-size:0.68rem; padding:1px 6px;">${statusText}</span>
            <div class="tree-row-actions" style="display:flex;">
              <button class="tree-mini-btn" title="View Logs" data-act="logs">📜</button>
              ${isFailed ? `<button class="tree-mini-btn" title="Dismiss" data-act="dismiss">✕</button>` : ''}
            </div>
          `;
          const logsBtn = row.querySelector('[data-act="logs"]');
          if (logsBtn) logsBtn.onclick = (e) => { e.stopPropagation(); openSpinLogsModal(p.id); };
          const dismissBtn = row.querySelector('[data-act="dismiss"]');
          if (dismissBtn) dismissBtn.onclick = (e) => { e.stopPropagation(); dismissSpinJob(p.id); };
          node.appendChild(row);

          const sub = document.createElement("div");
          sub.className = "pending-log-preview";
          sub.title = "Click to inspect full logs";
          sub.onclick = () => openSpinLogsModal(p.id);
          sub.textContent = isFailed ? (p.error || "Launch failed. Click for details.") : (p.lastLog || "Downloading image...");
          node.appendChild(sub);

          treeEl.appendChild(node);
        });
      }

      if (state.containers.length === 0 && (!state.pendingSpins || state.pendingSpins.filter(p => p.status !== "ready").length === 0)) {
        treeEl.innerHTML = `<div style="padding:16px; color:var(--text-muted); font-size:0.85rem; text-align:center;">
          No running databases detected.<br/><br/>
          Click <b>+ Spin New DB</b> to launch one!
        </div>`;
        return;
      }

      const filter = (state.treeFilter || "").trim().toLowerCase();
      let visibleCount = 0;

      state.containers.forEach(c => {
        const rawTables = state.treeSchemas[c.name] || [];
        const matchesContainer = !filter || c.name.toLowerCase().includes(filter) || (c.engine && c.engine.toLowerCase().includes(filter));
        const matchingTables = filter ? rawTables.filter(t => (t.name && t.name.toLowerCase().includes(filter)) || (t.schema && t.schema.toLowerCase().includes(filter))) : rawTables;

        if (filter && !matchesContainer && matchingTables.length === 0) {
          return;
        }
        visibleCount++;

        const isConnected = Boolean(state.connectedDbs && state.connectedDbs[c.name]);
        const isContainerActive = state.selectedContainer && state.selectedContainer.name === c.name;
        const cKey = "c:" + c.name;
        const isContainerExpanded = (filter && matchingTables.length > 0) || (isConnected && Boolean(state.treeExpanded[cKey]));

        const node = document.createElement("div");
        node.className = "tree-node";

        // Container Row
        const row = document.createElement("div");
        row.className = "tree-row" + (isContainerActive ? " active" : "");
        row.onclick = () => {
          connectAndSelectDatabase(c);
        };

        // Arrow only shown when DB is connected!
        const arrowHtml = isConnected
          ? `<span class="tree-arrow ${isContainerExpanded ? 'expanded' : ''}" data-act="toggle">▶</span>`
          : `<span class="tree-arrow" style="visibility:hidden; pointer-events:none;">▶</span>`;
        const safeName = escapeHtml(c.name);
        const safeDisplay = escapeHtml(c.displayName);
        const safeEngine = escapeHtml(c.engine);
        const metaPills = [];
        if (c.project) {
          metaPills.push(`<span class="tree-meta-pill" title="Project">${escapeHtml(c.project)}</span>`);
        }
        if (c.ttl) {
          metaPills.push(`<span class="tree-meta-pill" title="TTL">${escapeHtml(c.ttl)}</span>`);
        }

        row.innerHTML = `
          ${arrowHtml}
          <span class="tree-icon">${getEngineIcon(c.engine)}</span>
          <span class="tree-label" title="${safeDisplay} (${safeName})">${safeName}</span>
          <span class="tree-engine-badge ${safeEngine}">${safeEngine}</span>
          ${metaPills.join("")}
          <div class="tree-row-actions">
            <button class="tree-mini-btn" title="Open SQL Console for ${safeName}" data-act="console">⚡</button>
            <button class="tree-mini-btn" title="Copy JDBC URL for ${safeName}" data-act="copy-jdbc">📋</button>
            <button class="tree-mini-btn" title="Restart ${safeName}" data-act="restart">🔄</button>
          </div>
          <span class="status-dot ${c.isRunning ? 'online' : ''}" title="${c.isRunning ? (isConnected ? 'Connected & Running' : 'Running (Click to connect)') : 'Stopped'}"></span>
        `;
        const toggleArrow = row.querySelector('[data-act="toggle"]');
        if (toggleArrow) toggleArrow.onclick = (e) => { e.stopPropagation(); toggleContainerNode(c.name); };
        const consoleBtn = row.querySelector('[data-act="console"]');
        if (consoleBtn) consoleBtn.onclick = (e) => { e.stopPropagation(); openSqlConsoleFor(c.name); };
        const copyJdbcBtn = row.querySelector('[data-act="copy-jdbc"]');
        if (copyJdbcBtn) copyJdbcBtn.onclick = (e) => { e.stopPropagation(); copyJdbcUrlFor(c.name); };
        const restartBtn = row.querySelector('[data-act="restart"]');
        if (restartBtn) restartBtn.onclick = (e) => { e.stopPropagation(); handleContainerAction('restart', c.name); };
        node.appendChild(row);

        // Children Container (Schemas)
        const childrenDiv = document.createElement("div");
        childrenDiv.className = "tree-children" + (isContainerExpanded ? " expanded" : "");
        childrenDiv.id = `tree-c-${c.name}`;

        if (!isConnected || !isContainerExpanded) {
          // Keep collapsed / empty
        } else {
          const tables = state.treeSchemas[c.name];
          if (tables === undefined) {
            childrenDiv.innerHTML = `<div style="padding:4px 8px; font-size:0.75rem; color:var(--text-muted);">Loading schemas...</div>`;
          } else if (tables.length === 0) {
            childrenDiv.innerHTML = `<div style="padding:4px 8px; font-size:0.75rem; color:var(--text-muted);">(No tables found)</div>`;
          } else {
            const visibleTables = filter && !matchesContainer ? matchingTables : tables;
            // Group tables by schema
            const groups = {};
            visibleTables.forEach(t => {
              const sName = t.schema || "default";
              if (!groups[sName]) groups[sName] = [];
              groups[sName].push(t);
            });

            Object.keys(groups).sort().forEach(sName => {
              const sKey = "s:" + c.name + ":" + sName;
              const isSchemaExpanded = filter ? true : Boolean(state.treeExpanded[sKey]);
              const sTables = groups[sName];

              const sNode = document.createElement("div");
              sNode.className = "tree-node";

              // Schema Row
              const sRow = document.createElement("div");
              sRow.className = "tree-row";
              sRow.style.paddingLeft = "4px";
              sRow.onclick = (e) => {
                e.stopPropagation();
                toggleSchemaNode(c.name, sName);
              };

              sRow.innerHTML = `
                <span class="tree-arrow ${isSchemaExpanded ? 'expanded' : ''}" data-act="toggle-schema">▶</span>
                <span class="tree-icon">📁</span>
                <span class="tree-label" style="font-weight:600; font-size:0.8rem;">${escapeHtml(sName)}</span>
                <span style="font-size:0.7rem; color:var(--text-muted);">(${sTables.length})</span>
              `;
              const sToggle = sRow.querySelector('[data-act="toggle-schema"]');
              if (sToggle) sToggle.onclick = (e) => { e.stopPropagation(); toggleSchemaNode(c.name, sName); };
              sNode.appendChild(sRow);

              // Schema Children (Tables)
              const sChildren = document.createElement("div");
              sChildren.className = "tree-children" + (isSchemaExpanded ? " expanded" : "");

              sTables.forEach(t => {
                const isTableActive = state.selectedTable &&
                                      state.selectedTable.container.name === c.name &&
                                      state.selectedTable.schema === sName &&
                                      state.selectedTable.table === t.name;

                const tRow = document.createElement("div");
                tRow.className = "tree-row" + (isTableActive ? " active" : "");
                tRow.style.paddingLeft = "4px";
                tRow.title = `Click to inspect table '${sName}.${t.name}'`;
                tRow.onclick = (e) => {
                  e.stopPropagation();
                  selectTable(c.name, sName, t.name);
                };

                tRow.innerHTML = `
                  <span class="tree-arrow" style="visibility:hidden;">▶</span>
                  <span class="tree-icon">📄</span>
                  <span class="tree-label" style="font-family:var(--font-mono); font-size:0.78rem;">${escapeHtml(t.name)}</span>
                  <span class="tree-badge" style="font-size:0.65rem;">${t.type === 'VIEW' ? 'VIEW' : 'TBL'}</span>
                `;
                sChildren.appendChild(tRow);
              });

              sNode.appendChild(sChildren);
              childrenDiv.appendChild(sNode);
            });
          }
        }

        node.appendChild(childrenDiv);
        treeEl.appendChild(node);
      });

      if (filter && visibleCount === 0) {
        treeEl.innerHTML = `<div style="padding:16px; color:var(--text-muted); font-size:0.82rem; text-align:center;">
          No databases or tables matching "<b>${filter}</b>"
        </div>`;
      }
    }

    function connectAndSelectDatabase(c) {
      state.connectedDbs[c.name] = true;
      state.treeExpanded["c:" + c.name] = true;
      selectContainer(c);
      fetchContainerSchema(c);
      renderTree();
    }

    function toggleContainerNode(cname) {
      const key = "c:" + cname;
      if (!state.connectedDbs[cname]) {
        state.connectedDbs[cname] = true;
        state.treeExpanded[key] = true;
      } else {
        state.treeExpanded[key] = !state.treeExpanded[key];
      }
      const c = state.containers.find(x => x.name === cname);
      if (c && state.treeExpanded[key] && !state.treeSchemas[cname]) {
        fetchContainerSchema(c);
      }
      renderTree();
    }

    function toggleSchemaNode(cname, sname) {
      const key = "s:" + cname + ":" + sname;
      state.treeExpanded[key] = !state.treeExpanded[key];
      renderTree();
    }

    function toggleExpandAllTree() {
      state.allExpanded = !state.allExpanded;
      const btn = document.getElementById("btn-toggle-all");
      if (btn) btn.textContent = state.allExpanded ? "⊟ Collapse All" : "⊞ Expand All";

      state.containers.forEach(c => {
        if (state.allExpanded) {
          state.connectedDbs[c.name] = true;
          state.treeExpanded["c:" + c.name] = true;
          if (!state.treeSchemas[c.name]) {
            fetchContainerSchema(c);
          }
          if (state.treeSchemas[c.name]) {
            state.treeSchemas[c.name].forEach(t => {
              state.treeExpanded["s:" + c.name + ":" + (t.schema || "default")] = true;
            });
          }
        } else {
          state.treeExpanded["c:" + c.name] = false;
        }
      });
      renderTree();
    }

    async function fetchContainerSchema(c, forceReload = false) {
      if (!forceReload && state.treeSchemas[c.name]) return;
      try {
        const res = await fetch(`/api/schema?container=${encodeURIComponent(c.name)}&engine=${encodeURIComponent(c.engine)}`);
        const data = await res.json();
        state.treeSchemas[c.name] = data.tables || [];
        renderTree();
      } catch (err) {
        console.error("Schema fetch error for", c.name, err);
      }
    }

    function selectContainer(c, forceInitial = false) {
      state.selectedContainer = c;
      state.rawPassword = c.password || "";
      state.showPassword = false;

      // Update parameters UI
      const titleEl = document.getElementById("selected-db-title");
      if (titleEl) titleEl.textContent = `${c.displayName} (${c.name})`;
      const badge = document.getElementById("selected-db-badge");
      if (badge) {
        badge.textContent = c.engine;
        badge.style.display = "inline-block";
      }

      const valHost = document.getElementById("val-host");
      const valPort = document.getElementById("val-port");
      const valDb = document.getElementById("val-dbname");
      const valUser = document.getElementById("val-user");
      const valPw = document.getElementById("val-password");
      const valStatus = document.getElementById("val-status");

      if (valHost) valHost.textContent = c.host || "127.0.0.1";
      if (valPort) valPort.textContent = c.port || "-";
      if (valDb) valDb.textContent = c.database || "-";
      if (valUser) valUser.textContent = c.user || "-";
      if (valPw) valPw.textContent = "••••••••";
      if (valStatus) valStatus.textContent = c.status || (c.isRunning ? "Running" : "Stopped");

      // Container buttons
      const btnStop = document.getElementById("btn-stop");
      const btnRestart = document.getElementById("btn-restart");
      const btnLogs = document.getElementById("btn-container-logs");
      if (btnStop) btnStop.style.display = c.isRunning ? "inline-flex" : "none";
      if (btnRestart) btnRestart.style.display = c.isRunning ? "inline-flex" : "none";
      if (btnLogs) btnLogs.style.display = "inline-flex";
      updateSelectedStatsBadge(c.name);

      // JDBC Input: retain user's edited/appended URL if available!
      const jdbcInput = document.getElementById("jdbc-input");
      if (jdbcInput) {
        if (state.customJdbcUrls[c.name]) {
          jdbcInput.value = state.customJdbcUrls[c.name];
        } else {
          jdbcInput.value = c.jdbcUrl || "";
        }
      }

      // Update Driver Section
      updateDriverSection(c.engine);

      // Load tables into tree if missing
      fetchContainerSchema(c);

      // Update tree active highlight
      renderTree();

      // Set default preset query in editor if empty
      const editor = document.getElementById("sql-editor");
      if (editor && !editor.value.trim() && forceInitial) {
        presetQuery("sample");
      }
    }

    function selectTable(cname, schema, table) {
      const c = state.containers.find(x => x.name === cname);
      if (c) selectContainer(c);

      state.selectedTable = { container: c, schema, table };

      // Update context breadcrumb
      const ctxInfo = document.getElementById("table-context-info");
      const ctxName = document.getElementById("context-table-name");
      if (ctxName) ctxName.textContent = `${schema}.${table}`;
      if (ctxInfo) ctxInfo.style.display = "flex";

      // Render view based on active tab
      if (state.activeTab === "structure") {
        loadTableStructure(c, schema, table);
      } else if (state.activeTab === "ddl") {
        loadTableDdl(c, schema, table);
      } else if (state.activeTab === "data") {
        loadTableData(c, schema, table);
      } else {
        const target = (schema && schema !== "public" && schema !== "default") ? `${schema}.${table}` : table;
        const editor = document.getElementById("sql-editor");
        if (editor) {
          editor.value = `SELECT * FROM ${target} LIMIT 50;`;
          runQuery();
        }
      }

      renderTree();
    }

    function switchViewTab(tab) {
      state.activeTab = tab;

      // Update tab buttons
      ["data", "structure", "ddl", "sql"].forEach(t => {
        const btn = document.getElementById(`tab-${t}`);
        if (btn) {
          if (t === tab) btn.classList.add("active");
          else btn.classList.remove("active");
        }
      });

      const sqlBox = document.getElementById("sql-console-container");
      const dataBox = document.getElementById("data-results-container");
      const structBox = document.getElementById("structure-results-container");
      const ddlBox = document.getElementById("ddl-results-container");

      if (tab === "structure") {
        if (sqlBox) sqlBox.style.display = "none";
        if (dataBox) dataBox.style.display = "none";
        if (structBox) structBox.style.display = "flex";
        if (ddlBox) ddlBox.style.display = "none";

        if (state.selectedTable) {
          loadTableStructure(state.selectedTable.container, state.selectedTable.schema, state.selectedTable.table);
        }
      } else if (tab === "ddl") {
        if (sqlBox) sqlBox.style.display = "none";
        if (dataBox) dataBox.style.display = "none";
        if (structBox) structBox.style.display = "none";
        if (ddlBox) ddlBox.style.display = "flex";

        if (state.selectedTable) {
          loadTableDdl(state.selectedTable.container, state.selectedTable.schema, state.selectedTable.table);
        }
      } else if (tab === "data") {
        if (sqlBox) sqlBox.style.display = "block";
        if (dataBox) dataBox.style.display = "flex";
        if (structBox) structBox.style.display = "none";
        if (ddlBox) ddlBox.style.display = "none";

        if (state.selectedTable) {
          loadTableData(state.selectedTable.container, state.selectedTable.schema, state.selectedTable.table);
        }
      } else { // sql
        if (sqlBox) sqlBox.style.display = "block";
        if (dataBox) dataBox.style.display = "flex";
        if (structBox) structBox.style.display = "none";
        if (ddlBox) ddlBox.style.display = "none";
      }
    }

    async function loadTableDdl(c, schema, table) {
      const meta = document.getElementById("ddl-meta");
      const empty = document.getElementById("ddl-empty-state");
      const errorBox = document.getElementById("ddl-error-box");
      const pre = document.getElementById("ddl-content");

      if (meta) meta.textContent = `DDL Specification: ${schema}.${table}`;
      if (empty) {
        empty.textContent = "Reconstructing CREATE TABLE & Index DDL...";
        empty.style.display = "flex";
      }
      if (errorBox) errorBox.style.display = "none";
      if (pre) pre.style.display = "none";

      try {
        const res = await fetch(`/api/table-ddl?container=${encodeURIComponent(c.name)}&engine=${encodeURIComponent(c.engine)}&schema=${encodeURIComponent(schema)}&table=${encodeURIComponent(table)}`);
        const data = await res.json();
        if (data.status !== "ok") throw new Error(data.message || "Failed to generate DDL");

        state.activeDdl = data.ddl || "-- No DDL generated";
        if (pre) {
          pre.textContent = state.activeDdl;
          pre.style.display = "block";
        }
        if (empty) empty.style.display = "none";
      } catch (err) {
        if (empty) empty.style.display = "none";
        if (errorBox) {
          errorBox.textContent = `Error loading DDL: ${err.message}`;
          errorBox.style.display = "block";
        }
      }
    }

    function copyTableDdl() {
      if (!state.activeDdl) {
        showToast("No DDL available to copy.", true);
        return;
      }
      navigator.clipboard.writeText(state.activeDdl).then(() => {
        showToast("Table DDL copied to clipboard!");
      }).catch(() => {
        showToast("Failed to copy to clipboard.", true);
      });
    }

    async function loadTableStructure(c, schema, table) {
      const meta = document.getElementById("structure-meta");
      const countEl = document.getElementById("structure-count");
      const emptyState = document.getElementById("structure-empty-state");
      const errorBox = document.getElementById("structure-error-box");
      const structTable = document.getElementById("structure-table");
      const tbody = document.getElementById("structure-tbody");

      if (meta) meta.textContent = `Structure of ${schema}.${table}`;
      if (emptyState) {
        emptyState.textContent = "Loading columns & types...";
        emptyState.style.display = "flex";
      }
      if (errorBox) errorBox.style.display = "none";
      if (structTable) structTable.style.display = "none";
      if (tbody) tbody.innerHTML = "";

      try {
        const res = await fetch(`/api/table-structure?container=${encodeURIComponent(c.name)}&engine=${encodeURIComponent(c.engine)}&schema=${encodeURIComponent(schema)}&table=${encodeURIComponent(table)}`);
        const data = await res.json();

        if (data.status !== "ok" || !data.columns) {
          throw new Error(data.message || "Failed to load columns");
        }

        const cols = data.columns;
        if (countEl) countEl.textContent = `(${cols.length} columns)`;

        if (cols.length === 0) {
          if (emptyState) {
            emptyState.textContent = "No columns metadata available for this table.";
            emptyState.style.display = "flex";
          }
          return;
        }

        cols.forEach((col, idx) => {
          const tr = document.createElement("tr");

          const isPrimary = (col.is_primary || "").toUpperCase() === "YES";
          const isNullable = (col.is_nullable || "").toUpperCase() === "YES";

          tr.innerHTML = `
            <td style="color:var(--text-muted); font-size:0.75rem;">${idx + 1}</td>
            <td style="font-weight:600; font-family:var(--font-mono);">${escapeHtml(col.column_name)}</td>
            <td><span class="type-badge">${escapeHtml(col.data_type)}</span></td>
            <td>${isNullable ? '<span style="color:var(--text-muted)">YES</span>' : '<span style="color:var(--accent-yellow); font-weight:600;">NO</span>'}</td>
            <td>${isPrimary ? '<span class="key-badge">🔑 PRIMARY</span>' : '-'}</td>
            <td style="font-family:var(--font-mono); font-size:0.8rem; color:var(--text-secondary);">${escapeHtml(col.column_default || '-')}</td>
          `;
          tbody.appendChild(tr);
        });

        if (emptyState) emptyState.style.display = "none";
        if (structTable) structTable.style.display = "table";
      } catch (err) {
        if (emptyState) emptyState.style.display = "none";
        if (errorBox) {
          errorBox.textContent = `Error loading structure: ${err.message}`;
          errorBox.style.display = "block";
        }
      }
    }

    function loadTableData(c, schema, table) {
      const target = (schema && schema !== "public" && schema !== "default") ? `${schema}.${table}` : table;
      const editor = document.getElementById("sql-editor");
      if (editor) {
        editor.value = `SELECT * FROM ${target} LIMIT 50;`;
        runQuery();
      }
    }

    async function rescanAllContainers(showToastMsg = true) {
      const btn = document.getElementById("btn-rescan-header");
      if (btn) btn.textContent = "🔄 Rescanning...";

      // Clear schema cache so fresh structure is fetched
      state.treeSchemas = {};

      try {
        const [cRes, dRes] = await Promise.all([
          fetch("/api/containers", { headers: getApiHeaders() }),
          fetch("/api/drivers")
        ]);
        const cData = await cRes.json();
        const dData = await dRes.json();

        state.containers = cData.containers || [];
        state.pendingSpins = cData.pending || [];
        state.drivers = dData.drivers || {};

        renderTree();

        // If previously selected container is still running, refresh its schemas
        if (state.selectedContainer) {
          const current = state.containers.find(x => x.name === state.selectedContainer.name);
          if (current) {
            await fetchContainerSchema(current, true);
          } else if (state.containers.length > 0) {
            selectContainer(state.containers[0]);
          } else {
            showEmptyDatabaseState();
          }
        } else if (state.containers.length > 0) {
          selectContainer(state.containers[0]);
        }

        if (showToastMsg) {
          showToast(`✓ Rescanned containers: ${state.containers.length} active database(s) found. Tree navigator updated.`);
        }
      } catch (err) {
        showToast("Error scanning databases: " + err.message, true);
      } finally {
        if (btn) btn.textContent = "🔄 Rescan Running DBs";
      }
    }

    async function loadAllData(showToastMsg = false) {
      try {
        const [cRes, dRes] = await Promise.all([
          fetch("/api/containers", { headers: getApiHeaders() }),
          fetch("/api/drivers")
        ]);
        if (!cRes.ok || !dRes.ok) return;

        const containersData = await cRes.json();
        const driversData = await dRes.json();

        state.containers = containersData.containers || [];
        state.pendingSpins = containersData.pending || [];
        state.drivers = driversData.drivers || {};

        // If currently selected container still exists, preserve selection and user's edited JDBC URL!
        if (state.selectedContainer) {
          const existing = state.containers.find(c => c.name === state.selectedContainer.name);
          if (existing) {
            state.selectedContainer.status = existing.status;
            state.selectedContainer.isRunning = existing.isRunning;

            const valStatus = document.getElementById("val-status");
            if (valStatus) valStatus.textContent = existing.status || (existing.isRunning ? "Running" : "Stopped");

            renderTree();
            return;
          }
        }

        // Only if no container is selected or previous was removed, select first container
        if (state.containers.length > 0) {
          selectContainer(state.containers[0]);
        } else {
          showEmptyDatabaseState();
        }

        renderTree();
      } catch (err) {
        if (showToastMsg) {
          showToast("Error updating database list: " + err.message, true);
        }
      }
    }

    function showEmptyDatabaseState() {
      const titleEl = document.getElementById("selected-db-title");
      if (titleEl) titleEl.textContent = "No Running Database Detected";
      const badge = document.getElementById("selected-db-badge");
      if (badge) badge.style.display = "none";
      const valPort = document.getElementById("val-port");
      if (valPort) valPort.textContent = "-";
      const valDb = document.getElementById("val-dbname");
      if (valDb) valDb.textContent = "-";
      const valUser = document.getElementById("val-user");
      if (valUser) valUser.textContent = "-";
      const valPw = document.getElementById("val-password");
      if (valPw) valPw.textContent = "-";
      const valStatus = document.getElementById("val-status");
      if (valStatus) valStatus.textContent = "None";
      const jdbcInput = document.getElementById("jdbc-input");
      if (jdbcInput) jdbcInput.value = "";
    }

    function togglePasswordVisibility() {
      const el = document.getElementById("val-password");
      if (!el) return;
      state.showPassword = !state.showPassword;
      el.textContent = state.showPassword ? state.rawPassword : "••••••••";
    }

    function appendJdbcParam(param) {
      const input = document.getElementById("jdbc-input");
      if (!input || !state.selectedContainer) return;
      let url = input.value || state.selectedContainer.jdbcUrl || "";
      const delimiter = url.includes("?") ? "&" : (url.includes(";") ? ";" : "?");
      url = url + delimiter + param;
      input.value = url;
      state.customJdbcUrls[state.selectedContainer.name] = url;
      showToast(`Appended '${param}' to JDBC URL (retained).`);
    }

    function resetJdbcUrl() {
      if (state.selectedContainer) {
        delete state.customJdbcUrls[state.selectedContainer.name];
        const input = document.getElementById("jdbc-input");
        if (input) input.value = state.selectedContainer.jdbcUrl || "";
        const box = document.getElementById("reconnect-status-box");
        if (box) box.style.display = "none";
        showToast("Reset JDBC URL to default.");
      }
    }

    async function reconnectDatabase() {
      if (!state.selectedContainer) {
        showToast("Please select a database container first.", true);
        return;
      }

      const btn = document.getElementById("btn-reconnect");
      const box = document.getElementById("reconnect-status-box");
      const input = document.getElementById("jdbc-input");
      if (!input) return;

      const modifiedUrl = input.value.trim();
      if (!modifiedUrl) {
        showToast("JDBC URL cannot be empty.", true);
        return;
      }

      if (btn) {
        btn.textContent = "⏳ Reconnecting...";
        btn.disabled = true;
      }
      if (box) {
        box.style.display = "block";
        box.innerHTML = `<div style="padding:8px 12px; background:rgba(2, 132, 199, 0.15); border:1px solid rgba(2, 132, 199, 0.3); border-radius:6px; font-size:0.83rem; color:var(--accent-cyan);">⏳ Validating connection and running probe handshake...</div>`;
      }

      try {
        const res = await fetch("/api/reconnect", {
          method: "POST",
          headers: getApiHeaders(),
          body: JSON.stringify({
            container: state.selectedContainer.name,
            engine: state.selectedContainer.engine,
            jdbcUrl: modifiedUrl,
            user: state.selectedContainer.user,
            password: state.rawPassword
          })
        });

        const data = await res.json();

        if (data.status === "ok") {
          // Update container parameters
          const parsed = data.parsed || {};
          if (parsed.host) {
            state.selectedContainer.host = parsed.host;
            const el = document.getElementById("val-host");
            if (el) el.textContent = parsed.host;
          }
          if (parsed.port) {
            state.selectedContainer.port = parsed.port;
            const el = document.getElementById("val-port");
            if (el) el.textContent = parsed.port;
          }
          if (parsed.database) {
            state.selectedContainer.database = parsed.database;
            const el = document.getElementById("val-dbname");
            if (el) el.textContent = parsed.database;
          }

          // Mark connected and store custom URL
          state.connectedDbs[state.selectedContainer.name] = true;
          state.customJdbcUrls[state.selectedContainer.name] = modifiedUrl;

          // Clear schema cache for this container and re-fetch
          delete state.treeSchemas[state.selectedContainer.name];
          await fetchContainerSchema(state.selectedContainer, true);

          if (box) {
            box.style.display = "block";
            box.innerHTML = `
              <div style="padding:10px 14px; background:rgba(16, 185, 129, 0.15); border:1px solid rgba(16, 185, 129, 0.4); border-radius:6px; font-size:0.85rem; color:var(--accent-green); display:flex; align-items:center; gap:8px;">
                <span>✓</span>
                <div>
                  <b>Connected Successfully!</b> Handshake verified to <code>${parsed.host || '127.0.0.1'}:${parsed.port || '-'}/${parsed.database || '-'}</code> (Latency: ${parsed.latencyMs || 0} ms).
                </div>
              </div>
            `;
          }
          showToast("✓ Successfully connected to database!");
        } else {
          // Failure with detailed error
          if (box) {
            box.style.display = "block";
            box.innerHTML = `
              <div class="error-banner" style="display:block; margin:0;">
                <div style="font-weight:700; font-size:0.9rem; margin-bottom:6px; display:flex; align-items:center; gap:6px;">
                  <span>❌ Connection Failed</span>
                </div>
                <div style="font-size:0.85rem; margin-bottom:8px;">${data.message || 'Could not connect with the modified JDBC parameters.'}</div>
                <pre style="background:rgba(0,0,0,0.55); padding:10px 12px; border-radius:6px; font-family:var(--font-mono); font-size:0.78rem; overflow-x:auto; white-space:pre-wrap; color:#fca5a5; border:1px solid rgba(239, 68, 68, 0.3);">${data.details || 'Check host, port, database name, and credentials.'}</pre>
              </div>
            `;
          }
          showToast("❌ Connection failed. See details below.", true);
        }
      } catch (err) {
        if (box) {
          box.style.display = "block";
          box.innerHTML = `
            <div class="error-banner" style="display:block; margin:0;">
              <div style="font-weight:700;">❌ Network / Request Error</div>
              <pre style="background:rgba(0,0,0,0.5); padding:8px; border-radius:4px; font-size:0.8rem; color:#fca5a5;">${err.message}</pre>
            </div>
          `;
        }
        showToast("Error testing connection: " + err.message, true);
      } finally {
        if (btn) {
          btn.textContent = "🔌 Reconnect";
          btn.disabled = false;
        }
      }
    }

    function copyJdbcUrl() {
      const input = document.getElementById("jdbc-input");
      if (!input || !input.value) return;
      navigator.clipboard.writeText(input.value).then(() => {
        showToast("Copied JDBC URL to clipboard!");
      });
    }

    function updateDriverSection(engineKey) {
      const driver = state.drivers[engineKey] || state.drivers["postgres"];
      if (!driver) return;

      const nameEl = document.getElementById("driver-display-name");
      const classEl = document.getElementById("driver-class-name");
      const mavenEl = document.getElementById("driver-maven-coords");
      const portalLink = document.getElementById("driver-portal-link");
      const badge = document.getElementById("driver-status-badge");

      if (nameEl) nameEl.textContent = `${driver.displayName} JDBC Driver (v${driver.version})`;
      if (classEl) classEl.textContent = `Class: ${driver.driverClass}`;
      if (mavenEl) mavenEl.textContent = `Maven: ${driver.mavenCoords}`;
      if (portalLink) portalLink.href = driver.portalUrl;

      if (badge) {
        if (driver.isDownloaded) {
          badge.className = "driver-status-badge badge-installed";
          badge.textContent = `✓ Cached locally in lib/ (${driver.fileName})`;
        } else {
          badge.className = "driver-status-badge badge-missing";
          badge.textContent = `Ready to download (${driver.fileName})`;
        }
      }
    }

    async function downloadDriverToLib() {
      if (!state.selectedContainer) return;
      const engine = state.selectedContainer.engine;
      const btn = document.getElementById("btn-save-lib");
      if (!btn) return;
      const origText = btn.textContent;
      btn.textContent = "⏳ Downloading...";
      btn.disabled = true;

      try {
        const res = await fetch("/api/download-driver", {
          method: "POST",
          headers: getApiHeaders(),
          body: JSON.stringify({ engine })
        });
        const data = await res.json();
        if (data.status === "ok") {
          showToast(`Successfully saved ${data.fileName} to SpinDB lib/ !`);
          await loadAllData();
        } else {
          showToast(`Download failed: ${data.message}`, true);
        }
      } catch (err) {
        showToast(`Download error: ${err.message}`, true);
      } finally {
        btn.textContent = origText;
        btn.disabled = false;
      }
    }

    function downloadDriverBrowser() {
      if (!state.selectedContainer) return;
      const engine = state.selectedContainer.engine;
      window.open(`/api/download-jar?engine=${engine}`, "_blank");
      showToast("Starting driver .JAR browser download...");
    }

    /* Multi-Tab SQL Console */
    function renderConsoleTabs() {
      const strip = document.getElementById("console-tabs-strip");
      if (!strip) return;
      strip.innerHTML = "";

      state.consoles.forEach(c => {
        const tab = document.createElement("div");
        tab.className = "console-tab" + (c.id === state.activeConsoleId ? " active" : "");
        tab.onclick = () => switchConsoleTab(c.id);

        const nameSpan = document.createElement("span");
        nameSpan.textContent = `💻 ${c.name}`;
        tab.appendChild(nameSpan);

        if (state.consoles.length > 1) {
          const closeSpan = document.createElement("span");
          closeSpan.className = "console-tab-close";
          closeSpan.textContent = "✕";
          closeSpan.title = "Close tab";
          closeSpan.onclick = (e) => {
            e.stopPropagation();
            closeConsoleTab(c.id);
          };
          tab.appendChild(closeSpan);
        }
        strip.appendChild(tab);
      });

      const addBtn = document.createElement("button");
      addBtn.className = "btn-add-console";
      addBtn.textContent = "+ New Tab";
      addBtn.onclick = addNewConsoleTab;
      strip.appendChild(addBtn);
    }

    function switchConsoleTab(id) {
      const current = state.consoles.find(c => c.id === state.activeConsoleId);
      const editor = document.getElementById("sql-editor");
      if (current && editor) {
        current.query = editor.value;
      }

      state.activeConsoleId = id;
      const target = state.consoles.find(c => c.id === id);
      if (target && editor) {
        editor.value = target.query;
        if (target.result) {
          state.gridData = { columns: target.result.columns, rows: target.result.rows };
          state.gridPage = 1;
          renderFilteredGrid();
          const meta = document.getElementById("results-meta");
          const timer = document.getElementById("results-timer");
          if (meta) meta.textContent = `Returned ${target.result.rowCount} row${target.result.rowCount === 1 ? '' : 's'}`;
          if (timer) timer.textContent = `⏱ ${target.timeMs} ms`;
          const emptyState = document.getElementById("empty-state");
          if (emptyState) emptyState.style.display = "none";
        } else if (target.error) {
          const errorBox = document.getElementById("error-box");
          const resultTable = document.getElementById("result-table");
          const emptyState = document.getElementById("empty-state");
          const meta = document.getElementById("results-meta");
          if (meta) meta.textContent = "Query execution error";
          if (emptyState) emptyState.style.display = "none";
          if (resultTable) resultTable.style.display = "none";
          if (errorBox) {
            errorBox.textContent = target.error;
            errorBox.style.display = "block";
          }
        } else {
          clearEditorStateUI();
        }
      }
      renderConsoleTabs();
    }

    function addNewConsoleTab() {
      const id = state.nextConsoleId++;
      const newTab = {
        id: id,
        name: `Console ${id}`,
        query: state.selectedTable
          ? `SELECT * FROM ${(state.selectedTable.schema && state.selectedTable.schema !== 'default' && state.selectedTable.schema !== 'public') ? state.selectedTable.schema + '.' : ''}${state.selectedTable.table} LIMIT 50;`
          : "SELECT 1;",
        result: null,
        timeMs: null,
        error: null
      };
      state.consoles.push(newTab);
      switchConsoleTab(id);
    }

    function closeConsoleTab(id) {
      if (state.consoles.length <= 1) return;
      const idx = state.consoles.findIndex(c => c.id === id);
      state.consoles = state.consoles.filter(c => c.id !== id);
      if (state.activeConsoleId === id) {
        const nextActive = state.consoles[Math.max(0, idx - 1)];
        switchConsoleTab(nextActive.id);
      } else {
        renderConsoleTabs();
      }
    }

    function clearEditorStateUI() {
      const resultTable = document.getElementById("result-table");
      if (resultTable) resultTable.style.display = "none";
      const emptyState = document.getElementById("empty-state");
      if (emptyState) emptyState.style.display = "flex";
      const errorBox = document.getElementById("error-box");
      if (errorBox) errorBox.style.display = "none";
      const meta = document.getElementById("results-meta");
      if (meta) meta.textContent = "Ready to inspect data or execute query";
      const timer = document.getElementById("results-timer");
      if (timer) timer.textContent = "";
    }

    /* Grid Sorting, Live Searching & Pagination */
    function handleGridSearch() {
      const input = document.getElementById("grid-search-input");
      state.gridSearchQuery = (input ? input.value : "").trim().toLowerCase();
      state.gridPage = 1;
      renderFilteredGrid();
    }

    function changePageSize() {
      const sel = document.getElementById("grid-page-size");
      const val = sel ? sel.value : "50";
      state.gridPageSize = val === "all" ? 999999 : parseInt(val, 10);
      state.gridPage = 1;
      renderFilteredGrid();
    }

    function changeGridPage(delta) {
      state.gridPage += delta;
      renderFilteredGrid();
    }

    function sortGridByColumn(colIndex) {
      if (state.gridSort.colIndex === colIndex) {
        state.gridSort.direction = state.gridSort.direction === "asc" ? "desc" : "asc";
      } else {
        state.gridSort.colIndex = colIndex;
        state.gridSort.direction = "asc";
      }
      renderFilteredGrid();
    }

    function getFilteredAndSortedRows() {
      let rows = [...(state.gridData.rows || [])];

      // 1. Text Search Filter across all columns
      if (state.gridSearchQuery) {
        rows = rows.filter(r =>
          r.some(val => val !== null && val !== undefined && String(val).toLowerCase().includes(state.gridSearchQuery))
        );
      }

      // 2. Column Sorting
      if (state.gridSort.colIndex >= 0) {
        const idx = state.gridSort.colIndex;
        const dir = state.gridSort.direction === "asc" ? 1 : -1;
        rows.sort((a, b) => {
          const valA = (a[idx] !== null && a[idx] !== undefined) ? a[idx] : "";
          const valB = (b[idx] !== null && b[idx] !== undefined) ? b[idx] : "";
          const numA = Number(valA);
          const numB = Number(valB);
          if (!isNaN(numA) && !isNaN(numB) && valA !== "" && valB !== "") {
            return (numA - numB) * dir;
          }
          return String(valA).localeCompare(String(valB)) * dir;
        });
      }

      return rows;
    }

    function renderFilteredGrid() {
      const thead = document.getElementById("result-thead");
      const tbody = document.getElementById("result-tbody");
      const table = document.getElementById("result-table");
      const pageInfo = document.getElementById("grid-page-info");
      const prevBtn = document.getElementById("btn-page-prev");
      const nextBtn = document.getElementById("btn-page-next");
      if (!thead || !tbody || !table) return;

      const columns = state.gridData.columns || [];
      const allFiltered = getFilteredAndSortedRows();
      const totalRows = allFiltered.length;
      const pageSize = state.gridPageSize || 50;
      const totalPages = Math.max(1, Math.ceil(totalRows / pageSize));

      if (state.gridPage > totalPages) state.gridPage = totalPages;
      if (state.gridPage < 1) state.gridPage = 1;

      const startIdx = (state.gridPage - 1) * pageSize;
      const pageRows = allFiltered.slice(startIdx, startIdx + pageSize);

      if (pageInfo) pageInfo.textContent = `Page ${state.gridPage} of ${totalPages} (${totalRows} row${totalRows === 1 ? '' : 's'})`;
      if (prevBtn) prevBtn.disabled = state.gridPage <= 1;
      if (nextBtn) nextBtn.disabled = state.gridPage >= totalPages;

      // Render Header
      thead.innerHTML = "";
      const trHead = document.createElement("tr");
      const thIdx = document.createElement("th");
      thIdx.textContent = "#";
      thIdx.style.width = "40px";
      trHead.appendChild(thIdx);

      columns.forEach((col, i) => {
        const th = document.createElement("th");
        th.className = "sortable";
        th.onclick = () => sortGridByColumn(i);

        let indicator = "";
        if (state.gridSort.colIndex === i) {
          indicator = state.gridSort.direction === "asc" ? " ▲" : " ▼";
        }
        th.innerHTML = `${escapeHtml(col)}<span class="sort-indicator">${indicator}</span>`;
        trHead.appendChild(th);
      });
      thead.appendChild(trHead);

      // Render Body
      tbody.innerHTML = "";
      pageRows.forEach((row, i) => {
        const tr = document.createElement("tr");
        const tdIdx = document.createElement("td");
        tdIdx.textContent = startIdx + i + 1;
        tdIdx.style.color = "var(--text-muted)";
        tr.appendChild(tdIdx);

        row.forEach(val => {
          const td = document.createElement("td");
          td.textContent = (val === null || val === undefined) ? "NULL" : val;
          tr.appendChild(td);
        });
        tbody.appendChild(tr);
      });

      table.style.display = "table";
    }

    async function runQuery() {
      if (!state.selectedContainer) {
        showToast("Please select a running database first.", true);
        return;
      }

      const editor = document.getElementById("sql-editor");
      const query = editor ? editor.value.trim() : "";
      if (!query) {
        showToast("Query cannot be empty.", true);
        return;
      }

      // Sync active console query
      const currentTab = state.consoles.find(c => c.id === state.activeConsoleId);
      if (currentTab) currentTab.query = query;

      const errorBox = document.getElementById("error-box");
      const resultTable = document.getElementById("result-table");
      const emptyState = document.getElementById("empty-state");
      const meta = document.getElementById("results-meta");
      const timer = document.getElementById("results-timer");

      if (meta) meta.textContent = "Executing query...";
      if (timer) timer.textContent = "";
      if (errorBox) errorBox.style.display = "none";

      try {
        const readOnlyEl = document.getElementById("readonly-mode-toggle");
        const isReadOnly = readOnlyEl ? !!readOnlyEl.checked : false;
        const res = await fetch("/api/query", {
          method: "POST",
          headers: getApiHeaders(),
          body: JSON.stringify({
            container: state.selectedContainer.name,
            engine: state.selectedContainer.engine,
            query: query,
            readOnly: isReadOnly
          })
        });

        const data = await res.json();
        state.lastQueryResult = data;

        if (data.status === "error") {
          saveQueryToHistory(query, 0, 0, "error");
          if (currentTab) {
            currentTab.error = data.message;
            currentTab.result = null;
          }
          if (meta) meta.textContent = "Query execution error";
          if (timer) timer.textContent = "";
          if (emptyState) emptyState.style.display = "none";
          if (resultTable) resultTable.style.display = "none";
          if (errorBox) {
            errorBox.textContent = data.message;
            errorBox.style.display = "block";
          }
          return;
        }

        saveQueryToHistory(query, data.rowCount, data.executionTimeMs, "ok");
        if (currentTab) {
          currentTab.result = data;
          currentTab.timeMs = data.executionTimeMs;
          currentTab.error = null;
        }

        if (meta) meta.textContent = `Success: Returned ${data.rowCount} row${data.rowCount === 1 ? '' : 's'}`;
        if (timer) timer.textContent = `⏱ ${data.executionTimeMs} ms`;
        if (emptyState) emptyState.style.display = "none";
        if (errorBox) errorBox.style.display = "none";

        state.gridData = { columns: data.columns, rows: data.rows };
        state.gridPage = 1;
        renderFilteredGrid();
      } catch (err) {
        if (meta) meta.textContent = "Network Error";
        if (errorBox) {
          errorBox.textContent = err.message;
          errorBox.style.display = "block";
        }
      }
    }

    /* Query History */
    function saveQueryToHistory(query, rowCount, executionTimeMs, status) {
      try {
        let history = JSON.parse(localStorage.getItem("spindb_query_history") || "[]");
        history.unshift({
          id: Date.now(),
          query: query,
          database: state.selectedContainer ? state.selectedContainer.name : "default",
          rowCount: rowCount,
          timeMs: executionTimeMs,
          status: status,
          timestamp: new Date().toLocaleTimeString()
        });
        if (history.length > 50) history = history.slice(0, 50);
        localStorage.setItem("spindb_query_history", JSON.stringify(history));
      } catch (e) {
        console.error("Failed to save query history:", e);
      }
    }

    function openHistoryModal() {
      const modal = document.getElementById("history-modal");
      const list = document.getElementById("history-list");
      if (!modal || !list) return;

      let history = [];
      try {
        history = JSON.parse(localStorage.getItem("spindb_query_history") || "[]");
      } catch (e) { history = []; }

      if (history.length === 0) {
        list.innerHTML = `<div style="padding:24px; text-align:center; color:var(--text-muted); font-size:0.85rem;">No queries recorded yet. Execute queries in the SQL Console to build your history.</div>`;
      } else {
        list.innerHTML = "";
        history.forEach(item => {
          const div = document.createElement("div");
          div.style.cssText = "background:var(--bg-primary); border:1px solid var(--border-color); border-radius:6px; padding:10px; cursor:pointer;";
          div.onclick = () => {
            loadHistoryQuery(item.query);
            closeHistoryModal();
          };
          const badgeColor = item.status === "ok" ? "var(--accent-emerald)" : "var(--accent-red)";
          div.innerHTML = `
            <div style="display:flex; justify-content:space-between; align-items:center; margin-bottom:6px; font-size:0.75rem;">
              <span style="color:var(--accent-cyan); font-family:var(--font-mono);">${escapeHtml(item.database)} • ${escapeHtml(item.timestamp)}</span>
              <span style="color:${badgeColor}; font-weight:600;">${item.status === "ok" ? `✔ ${escapeHtml(item.rowCount)} rows (${escapeHtml(item.timeMs)}ms)` : '✖ Error'}</span>
            </div>
            <div style="font-family:var(--font-mono); font-size:0.82rem; color:var(--text-primary); white-space:pre-wrap; max-height:60px; overflow:hidden; text-overflow:ellipsis;">${escapeHtml(item.query)}</div>
          `;
          list.appendChild(div);
        });
      }

      modal.classList.add("show");
    }

    function closeHistoryModal() {
      const modal = document.getElementById("history-modal");
      if (modal) modal.classList.remove("show");
    }

    function clearQueryHistory() {
      localStorage.removeItem("spindb_query_history");
      openHistoryModal();
      showToast("Query history cleared.");
    }

    function loadHistoryQuery(q) {
      const editor = document.getElementById("sql-editor");
      if (editor) editor.value = q;
      const current = state.consoles.find(c => c.id === state.activeConsoleId);
      if (current) current.query = q;
      showToast("Loaded query into console.");
    }

    /* SQL Snippet Library */
    const SQL_SNIPPETS = [
      {
        name: "SELECT Top 50 Records",
        category: "Read",
        sql: "SELECT * FROM {table} LIMIT 50;"
      },
      {
        name: "Count Total Table Rows",
        category: "Read",
        sql: "SELECT COUNT(*) AS total_records FROM {table};"
      },
      {
        name: "Group By & Frequency Count",
        category: "Aggregation",
        sql: "SELECT {column}, COUNT(*) AS total\nFROM {table}\nGROUP BY {column}\nORDER BY total DESC;"
      },
      {
        name: "Inspect Table Indexes",
        category: "Inspection",
        sql: "SELECT indexname, indexdef\nFROM pg_indexes\nWHERE tablename = '{tablename}';"
      },
      {
        name: "INSERT Record Template",
        category: "Write",
        sql: "INSERT INTO {table} (col1, col2)\nVALUES ('value1', 'value2');"
      },
      {
        name: "Truncate / Purge Table",
        category: "Maintenance",
        sql: "TRUNCATE TABLE {table};"
      }
    ];

    function openSqlSnippetsModal() {
      const modal = document.getElementById("sql-snippets-modal");
      const grid = document.getElementById("snippets-library-grid");
      if (!modal || !grid) return;

      const table = state.selectedTable ? `${(state.selectedTable.schema && state.selectedTable.schema !== 'default' && state.selectedTable.schema !== 'public') ? state.selectedTable.schema + '.' : ''}${state.selectedTable.table}` : "my_table";
      const tablename = state.selectedTable ? state.selectedTable.table : "my_table";

      grid.innerHTML = "";
      SQL_SNIPPETS.forEach(s => {
        const div = document.createElement("div");
        div.style.cssText = "background:var(--bg-primary); border:1px solid var(--border-color); border-radius:6px; padding:12px; display:flex; flex-direction:column; justify-content:space-between; gap:8px;";
        const sqlFormatted = s.sql.replace(/\{table\}/g, table).replace(/\{tablename\}/g, tablename).replace(/\{column\}/g, "status");

        div.innerHTML = `
          <div>
            <div style="display:flex; justify-content:space-between; align-items:center; margin-bottom:6px;">
              <span style="font-weight:600; font-size:0.85rem; color:var(--text-strong);">${escapeHtml(s.name)}</span>
              <span style="font-size:0.72rem; padding:2px 6px; border-radius:4px; background:var(--bg-tertiary); color:var(--accent-cyan);">${escapeHtml(s.category)}</span>
            </div>
            <pre style="font-family:var(--font-mono); font-size:0.78rem; color:var(--text-secondary); white-space:pre-wrap; margin:0; line-height:1.4;">${escapeHtml(sqlFormatted)}</pre>
          </div>
          <button class="btn-secondary" style="align-self:flex-end; font-size:0.75rem; padding:4px 10px;">Insert into Console ➔</button>
        `;
        div.querySelector("button").onclick = () => {
          const editor = document.getElementById("sql-editor");
          if (editor) {
            editor.value = sqlFormatted;
            const current = state.consoles.find(c => c.id === state.activeConsoleId);
            if (current) current.query = sqlFormatted;
          }
          closeSqlSnippetsModal();
          showToast(`Inserted '${s.name}' into console.`);
        };
        grid.appendChild(div);
      });

      modal.classList.add("show");
    }

    function closeSqlSnippetsModal() {
      const modal = document.getElementById("sql-snippets-modal");
      if (modal) modal.classList.remove("show");
    }

    /* Mock Data Seeder */
    function openSeedModal() {
      if (!state.selectedTable) {
        showToast("Please select a table in the database tree first.", true);
        return;
      }
      const modal = document.getElementById("seed-modal");
      const target = document.getElementById("seed-target-table");
      if (target) target.textContent = `${state.selectedTable.schema}.${state.selectedTable.table}`;
      if (modal) modal.classList.add("show");
    }

    function closeSeedModal() {
      const modal = document.getElementById("seed-modal");
      if (modal) modal.classList.remove("show");
    }

    async function submitSeedMockData() {
      if (!state.selectedTable) return;
      const c = state.selectedTable.container;
      const schema = state.selectedTable.schema;
      const table = state.selectedTable.table;
      const countSel = document.getElementById("seed-count-select");
      const count = countSel ? parseInt(countSel.value, 10) : 10;

      const btn = document.getElementById("btn-seed-submit");
      if (btn) {
        btn.textContent = "🌱 Inserting...";
        btn.disabled = true;
      }

      try {
        const res = await fetch("/api/seed-mock-data", {
          method: "POST",
          headers: getApiHeaders(),
          body: JSON.stringify({
            container: c.name,
            engine: c.engine,
            schema: schema,
            table: table,
            count: count
          })
        });
        const data = await res.json();
        if (data.status === "ok") {
          showToast(data.message || `Successfully seeded ${count} rows!`);
          closeSeedModal();
          switchViewTab("data");
          loadTableData(c, schema, table);
        } else {
          showToast(`Seed failed: ${data.message}`, true);
        }
      } catch (err) {
        showToast(`Seed error: ${err.message}`, true);
      } finally {
        if (btn) {
          btn.textContent = "🌱 Insert Mock Records";
          btn.disabled = false;
        }
      }
    }

    /* Multi-Language Connection Boilerplate */
    function openSnippetsModal() {
      const modal = document.getElementById("snippets-modal");
      if (!modal) return;
      modal.classList.add("show");
      switchSnippetTab(state.currentSnippetLang || "spring");
    }

    function closeSnippetsModal() {
      const modal = document.getElementById("snippets-modal");
      if (modal) modal.classList.remove("show");
    }

    function switchSnippetTab(lang) {
      state.currentSnippetLang = lang;
      ["spring", "python", "node", "go", "cli"].forEach(l => {
        const btn = document.getElementById(`btn-snip-${l}`);
        if (btn) {
          if (l === lang) btn.classList.add("active");
          else btn.classList.remove("active");
        }
      });

      const c = state.selectedContainer;
      const host = (c && c.host) || "127.0.0.1";
      const port = (c && c.port) || "5432";
      const db = (c && c.database) || "pgdb";
      const user = (c && c.user) || "userid";
      const pw = (c && c.password) || "P@55w0rd";
      const driverClass = (c && c.driverClass) || "org.postgresql.Driver";
      const jdbcUrl = (c && state.customJdbcUrls[c.name]) || (c && c.jdbcUrl) || `jdbc:postgresql://${host}:${port}/${db}`;

      let code = "";
      if (lang === "spring") {
        code = `# Spring Boot application.properties
spring.datasource.url=${jdbcUrl}
spring.datasource.username=${user}
spring.datasource.password=${pw}
spring.datasource.driver-class-name=${driverClass}
spring.jpa.hibernate.ddl-auto=update
spring.jpa.show-sql=true

# Or application.yml format:
spring:
  datasource:
    url: ${jdbcUrl}
    username: ${user}
    password: ${pw}
    driver-class-name: ${driverClass}`;
      } else if (lang === "python") {
        code = `# Python (psycopg2 / SQLAlchemy connection snippet)
import psycopg2

conn = psycopg2.connect(
    host="${host}",
    port=${port},
    dbname="${db}",
    user="${user}",
    password="${pw}"
)
cur = conn.cursor()
cur.execute("SELECT 1;")
print("Connected:", cur.fetchone())

# SQLAlchemy Connection URL:
# postgresql://${user}:${pw}@${host}:${port}/${db}`;
      } else if (lang === "node") {
        code = `// Node.js (node-postgres / pg client)
const { Client } = require('pg');

const client = new Client({
  host: '${host}',
  port: ${port},
  database: '${db}',
  user: '${user}',
  password: '${pw}',
});

async function testConnection() {
  await client.connect();
  const res = await client.query('SELECT 1 AS connected');
  console.log('Result:', res.rows[0]);
  await client.end();
}

testConnection();`;
      } else if (lang === "go") {
        code = `// Go (database/sql + lib/pq)
package main

import (
    "database/sql"
    "fmt"
    _ "github.com/lib/pq"
)

func main() {
    connStr := "host=${host} port=${port} user=${user} password=${pw} dbname=${db} sslmode=disable"
    db, err := sql.Open("postgres", connStr)
    if err != nil {
        panic(err)
    }
    defer db.Close()

    var status int
    err = db.QueryRow("SELECT 1").Scan(&status)
    fmt.Printf("Connected successfully: %d\\n", status)
}`;
      } else if (lang === "cli") {
        code = `# Connect via psql command line
PGPASSWORD='${pw}' psql -h ${host} -p ${port} -U ${user} -d ${db}

# Connect via Container Exec (Podman / Docker)
podman exec -it ${c ? c.name : 'container'} psql -U ${user} -d ${db}
# Or:
docker exec -it ${c ? c.name : 'container'} psql -U ${user} -d ${db}`;
      }

      const box = document.getElementById("snippet-code-box");
      if (box) box.textContent = code;
    }

    function copySnippetCode() {
      const box = document.getElementById("snippet-code-box");
      if (!box || !box.textContent) return;
      navigator.clipboard.writeText(box.textContent).then(() => {
        showToast("Code snippet copied to clipboard!");
      }).catch(() => {
        showToast("Failed to copy snippet.", true);
      });
    }

    /* Database Backup Dump & Multi-Statement Script Runner */
    function downloadDatabaseDump() {
      if (!state.selectedContainer) {
        showToast("Please select a running database first.", true);
        return;
      }
      const c = state.selectedContainer;
      showToast(`Preparing SQL dump for '${c.name}'...`);
      window.open(`/api/dump?container=${encodeURIComponent(c.name)}&engine=${encodeURIComponent(c.engine)}&token=${encodeURIComponent(window.__STUDIO_TOKEN__ || "")}`, "_blank");
    }

    function openScriptRunnerModal() {
      if (!state.selectedContainer) {
        showToast("Please select a running database first.", true);
        return;
      }
      const modal = document.getElementById("script-runner-modal");
      const target = document.getElementById("script-target-container");
      const output = document.getElementById("script-runner-output");
      const status = document.getElementById("script-runner-status");
      if (target) target.textContent = state.selectedContainer.name;
      if (output) output.style.display = "none";
      if (status) status.textContent = "";
      if (modal) modal.classList.add("show");
    }

    function closeScriptRunnerModal() {
      const modal = document.getElementById("script-runner-modal");
      if (modal) modal.classList.remove("show");
    }

    async function submitRunScript() {
      if (!state.selectedContainer) return;
      const c = state.selectedContainer;
      const textEl = document.getElementById("script-runner-text");
      const script = textEl ? textEl.value.trim() : "";
      if (!script) {
        showToast("Script cannot be empty.", true);
        return;
      }

      const btn = document.getElementById("btn-script-execute");
      const status = document.getElementById("script-runner-status");
      const output = document.getElementById("script-runner-output");

      if (btn) {
        btn.textContent = "⏳ Running...";
        btn.disabled = true;
      }
      if (status) status.textContent = "Executing script against database...";
      if (output) output.style.display = "none";

      try {
        const res = await fetch("/api/execute-script", {
          method: "POST",
          headers: getApiHeaders(),
          body: JSON.stringify({
            container: c.name,
            engine: c.engine,
            script: script
          })
        });
        const data = await res.json();
        if (data.status === "ok") {
          if (status) status.textContent = `Completed in ${data.executionTimeMs} ms`;
          if (output) {
            output.textContent = data.output || data.message;
            output.style.background = "rgba(16, 185, 129, 0.15)";
            output.style.color = "#34d399";
            output.style.display = "block";
          }
          showToast("Script executed successfully!");
          fetchContainerSchema(c, true);
        } else {
          if (status) status.textContent = "Execution failed";
          if (output) {
            output.textContent = data.message;
            output.style.background = "rgba(239, 68, 68, 0.15)";
            output.style.color = "#fca5a5";
            output.style.display = "block";
          }
          showToast("Script error occurred.", true);
        }
      } catch (err) {
        if (status) status.textContent = "Network error";
        showToast(`Error: ${err.message}`, true);
      } finally {
        if (btn) {
          btn.textContent = "▶ Execute Script";
          btn.disabled = false;
        }
      }
    }

    function presetQuery(type) {
      const editor = document.getElementById("sql-editor");
      if (!editor) return;
      const engine = state.selectedContainer ? state.selectedContainer.engine : "postgres";

      if (type === "tables") {
        if (engine === "clickhouse") editor.value = "SHOW TABLES;";
        else if (engine === "mysql" || engine === "mariadb") editor.value = "SHOW TABLES;";
        else if (engine === "redis") editor.value = "KEYS *";
        else if (engine === "mongodb") editor.value = "db.getCollectionNames();";
        else editor.value = "SELECT table_schema, table_name FROM information_schema.tables WHERE table_schema NOT IN ('information_schema', 'pg_catalog') ORDER BY table_name;";
      } else if (type === "version") {
        if (["postgres", "pgvector", "postgis", "timescaledb", "cockroach", "duckdb"].includes(engine)) editor.value = "SELECT version();";
        else if (engine === "mysql" || engine === "mariadb") editor.value = "SELECT VERSION(), CURRENT_USER();";
        else if (engine === "clickhouse") editor.value = "SELECT version();";
        else if (engine === "mssql") editor.value = "SELECT @@VERSION;";
        else if (engine === "redis") editor.value = "INFO SERVER";
        else editor.value = "SELECT 1;";
      } else if (type === "sample") {
        if (engine === "redis") editor.value = "SET test_key 'Hello from SpinDB Web Studio'\nGET test_key";
        else if (engine === "mongodb") editor.value = "db.test_collection.insertOne({ name: 'SpinDB', created_at: new Date() })";
        else editor.value = "SELECT 1 AS id, 'SpinDB' AS name, NOW() AS launched_at;";
      }
    }

    function clearEditor() {
      const editor = document.getElementById("sql-editor");
      if (editor) editor.value = "";
      const table = document.getElementById("result-table");
      if (table) table.style.display = "none";
      const emptyState = document.getElementById("empty-state");
      if (emptyState) emptyState.style.display = "flex";
      const errorBox = document.getElementById("error-box");
      if (errorBox) errorBox.style.display = "none";
      const meta = document.getElementById("results-meta");
      if (meta) meta.textContent = "Editor cleared";
      const timer = document.getElementById("results-timer");
      if (timer) timer.textContent = "";
    }

    function exportResultsCsv() {
      if (!state.lastQueryResult || !state.lastQueryResult.columns) {
        showToast("No query results to export.", true);
        return;
      }
      const cols = state.lastQueryResult.columns;
      const rows = state.lastQueryResult.rows;
      let csvContent = "data:text/csv;charset=utf-8," + cols.join(",") + "\n";
      rows.forEach(r => {
        csvContent += r.map(c => `"${String(c).replace(/"/g, '""')}"`).join(",") + "\n";
      });
      const encodedUri = encodeURI(csvContent);
      const link = document.createElement("a");
      link.setAttribute("href", encodedUri);
      link.setAttribute("download", `spindb_query_export_${Date.now()}.csv`);
      document.body.appendChild(link);
      link.click();
      document.body.removeChild(link);
      showToast("Exported results to CSV!");
    }

    async function handleContainerAction(action, targetName = null) {
      const name = targetName || (state.selectedContainer && state.selectedContainer.name);
      if (!name) return;
      showToast(`Executing ${action} on container '${name}'...`);
      try {
        const res = await fetch("/api/container-action", {
          method: "POST",
          headers: getApiHeaders(),
          body: JSON.stringify({ action, name })
        });
        const data = await res.json();
        if (data.status === "ok") {
          showToast(`Container '${name}' ${action}ed successfully.`);
          await loadAllData();
        } else {
          showToast(`Action failed: ${data.message}`, true);
        }
      } catch (err) {
        showToast(`Failed: ${err.message}`, true);
      }
    }

    const engineVersionsCache = {};

    function openSpinModal() {
      const modal = document.getElementById("spin-modal");
      if (modal) modal.classList.add("show");
      onSpinEngineChange();
    }

    function closeSpinModal() {
      const modal = document.getElementById("spin-modal");
      if (modal) modal.classList.remove("show");
    }

    async function onSpinEngineChange() {
      const engSelect = document.getElementById("spin-engine");
      const portInput = document.getElementById("spin-port");
      const majorSelect = document.getElementById("spin-major-version");
      const subSelect = document.getElementById("spin-sub-version");
      const spinner = document.getElementById("spin-version-loading");
      const customGroup = document.getElementById("spin-custom-version-group");

      if (!engSelect) return;
      const eng = engSelect.value;

      // Notice for large images
      const noticeBox = document.getElementById("spin-image-notice");
      const noticeText = document.getElementById("spin-image-notice-text");
      if (noticeBox && noticeText) {
        if (eng === "oracle") {
          noticeText.innerHTML = "ℹ️ <b>Oracle Autonomous Database Free</b> image is ~2.7 GB compressed (~8 GB unpacked). The first run streams download in the background with live progress tracking in the Database Navigator.";
          noticeBox.style.display = "block";
        } else if (eng === "db2") {
          noticeText.innerHTML = "ℹ️ <b>IBM DB2 Community</b> image is ~2.5 GB. Initial download may take a few minutes depending on network bandwidth.";
          noticeBox.style.display = "block";
        } else {
          noticeBox.style.display = "none";
        }
      }

      // Update port placeholder
      const defaultPort = (state.drivers[eng] && state.drivers[eng].defaultPort) || "";
      if (portInput) {
        portInput.placeholder = `Default: ${defaultPort} (or leave empty)`;
      }

      if (customGroup) customGroup.style.display = "none";

      // Show spinner while loading version catalog
      if (spinner) spinner.style.display = "inline-flex";
      if (majorSelect) {
        majorSelect.disabled = true;
        majorSelect.innerHTML = "<option value=''>⏳ Fetching available versions...</option>";
      }
      if (subSelect) {
        subSelect.disabled = true;
        subSelect.innerHTML = "<option value=''>⏳ Waiting for major version...</option>";
      }

      try {
        let vdata = engineVersionsCache[eng];
        if (!vdata) {
          const res = await fetch(`/api/versions?engine=${encodeURIComponent(eng)}`);
          vdata = await res.json();
          if (vdata.status === "success") {
            engineVersionsCache[eng] = vdata;
          }
        }

        if (vdata && vdata.status === "success") {
          renderMajorVersions(vdata);
        } else {
          fallbackVersionDropdowns(eng);
        }
      } catch (err) {
        console.error("Failed to load versions for", eng, err);
        fallbackVersionDropdowns(eng);
      } finally {
        if (spinner) spinner.style.display = "none";
        if (majorSelect) majorSelect.disabled = false;
        if (subSelect) subSelect.disabled = false;
      }
    }

    function fallbackVersionDropdowns(engine) {
      const majorSelect = document.getElementById("spin-major-version");
      const subSelect = document.getElementById("spin-sub-version");
      if (majorSelect) {
        majorSelect.innerHTML = `<option value="latest">${escapeHtml(engine)} (latest)</option>`;
      }
      if (subSelect) {
        subSelect.innerHTML = `<option value="latest">latest</option><option value="__custom__">⚙️ Custom Tag...</option>`;
      }
    }

    function renderMajorVersions(vdata) {
      const majorSelect = document.getElementById("spin-major-version");
      if (!majorSelect) return;

      majorSelect.innerHTML = "";
      const majors = vdata.majorVersions || [];
      majors.forEach(m => {
        const opt = document.createElement("option");
        opt.value = m.id;
        opt.textContent = m.label || m.id;
        if (m.id === vdata.defaultMajor) opt.selected = true;
        majorSelect.appendChild(opt);
      });

      // Render subversions for current selected major
      onMajorVersionChange();
    }

    function onMajorVersionChange() {
      const engSelect = document.getElementById("spin-engine");
      const majorSelect = document.getElementById("spin-major-version");
      const subSelect = document.getElementById("spin-sub-version");
      const customGroup = document.getElementById("spin-custom-version-group");

      if (!engSelect || !majorSelect || !subSelect) return;
      const eng = engSelect.value;
      const major = majorSelect.value;
      const vdata = engineVersionsCache[eng];

      subSelect.innerHTML = "";
      if (!vdata || !vdata.subVersions) {
        subSelect.innerHTML = `<option value="${escapeHtml(major)}">${escapeHtml(major)}</option><option value="__custom__">⚙️ Custom Tag...</option>`;
        return;
      }

      const subs = vdata.subVersions[major] || [major, "latest"];
      const localCached = vdata.localCached || [];
      const cachedMap = {};
      localCached.forEach(c => {
        if (c.tag) cachedMap[c.tag] = c.size || "cached";
      });

      subs.forEach(sub => {
        const opt = document.createElement("option");
        opt.value = sub;
        if (cachedMap[sub]) {
          opt.textContent = `${sub} ⚡ (Cached - ${cachedMap[sub]})`;
        } else {
          opt.textContent = sub;
        }
        if (sub === vdata.defaultSub || (!vdata.defaultSub && sub === major)) {
          opt.selected = true;
        }
        subSelect.appendChild(opt);
      });

      // Add Custom Option
      const customOpt = document.createElement("option");
      customOpt.value = "__custom__";
      customOpt.textContent = "⚙️ Custom Tag / Micro-Release...";
      subSelect.appendChild(customOpt);

      if (customGroup) customGroup.style.display = "none";
    }

    function onSubVersionChange() {
      const subSelect = document.getElementById("spin-sub-version");
      const customGroup = document.getElementById("spin-custom-version-group");
      const customInput = document.getElementById("spin-custom-version");

      if (!subSelect || !customGroup) return;
      if (subSelect.value === "__custom__") {
        customGroup.style.display = "block";
        if (customInput) customInput.focus();
      } else {
        customGroup.style.display = "none";
      }
    }

    async function submitSpinDB() {
      const engSelect = document.getElementById("spin-engine");
      const nameInput = document.getElementById("spin-name");
      const portInput = document.getElementById("spin-port");
      const subSelect = document.getElementById("spin-sub-version");
      const customInput = document.getElementById("spin-custom-version");

      const engine = engSelect ? engSelect.value : "postgres";
      const name = nameInput ? nameInput.value.trim() : "";
      const port = portInput ? portInput.value.trim() : "";

      let version = "latest";
      if (subSelect) {
        if (subSelect.value === "__custom__") {
          version = customInput ? (customInput.value.trim() || "latest") : "latest";
        } else {
          version = subSelect.value || "latest";
        }
      }

      const btn = document.getElementById("btn-spin-submit");
      if (btn) {
        btn.textContent = "🚀 Spinning...";
        btn.disabled = true;
      }

      try {
        const res = await fetch("/api/spin", {
          method: "POST",
          headers: getApiHeaders(),
          body: JSON.stringify({ engine, name, port, version })
        });
        const data = await res.json();
        if (data.status === "in_progress") {
          showToast(`⚠️ ${data.message}`, true);
          closeSpinModal();
          await loadAllData(false);
          if (data.job && data.job.id) openSpinLogsModal(data.job.id);
        } else if (data.status === "ok") {
          showToast(`🚀 Initiated ${engine} launch! Tracking live progress in Database Navigator.`);
          closeSpinModal();
          await loadAllData(false);
          if (data.jobId) openSpinLogsModal(data.jobId);
        } else {
          showToast(`Spin failed: ${data.message}`, true);
        }
      } catch (err) {
        showToast(`Spin error: ${err.message}`, true);
      } finally {
        if (btn) {
          btn.textContent = "🚀 Launch Container";
          btn.disabled = false;
        }
      }
    }

    let spinLogPollTimer = null;
    let activeSpinLogJobId = null;

    async function openSpinLogsModal(jobId) {
      activeSpinLogJobId = jobId;
      const modal = document.getElementById("spin-logs-modal");
      if (modal) modal.classList.add("show");
      await refreshSpinLogs();
      if (spinLogPollTimer) clearInterval(spinLogPollTimer);
      spinLogPollTimer = setInterval(refreshSpinLogs, 2000);
    }

    function closeSpinLogsModal() {
      const modal = document.getElementById("spin-logs-modal");
      if (modal) modal.classList.remove("show");
      if (spinLogPollTimer) {
        clearInterval(spinLogPollTimer);
        spinLogPollTimer = null;
      }
      activeSpinLogJobId = null;
    }

    async function refreshSpinLogs() {
      if (!activeSpinLogJobId) return;
      try {
        const res = await fetch(`/api/spin-status?jobId=${encodeURIComponent(activeSpinLogJobId)}`);
        const data = await res.json();
        const job = data.job || (state.pendingSpins && state.pendingSpins.find(p => p.id === activeSpinLogJobId));
        if (!job) return;

        const titleEl = document.getElementById("spin-logs-title");
        const statusEl = document.getElementById("spin-logs-status");
        const contentEl = document.getElementById("spin-logs-content");
        const spinner = document.getElementById("spin-logs-spinner");
        const dismissBtn = document.getElementById("btn-dismiss-spin-job");

        if (titleEl) titleEl.textContent = `Launch Progress: ${job.name} (${job.engine})`;
        if (statusEl) {
          const st = (job.status || "running").toUpperCase();
          const startedStr = job.startTime ? new Date(job.startTime * 1000).toLocaleTimeString() : "";
          statusEl.textContent = `Status: ${st}${startedStr ? ' | Started: ' + startedStr : ''}`;
          statusEl.style.color = job.status === "failed" ? "var(--accent-red)" : (job.status === "ready" ? "var(--accent-emerald)" : "var(--accent-cyan)");
        }
        if (spinner) spinner.style.display = (job.status === "pulling" || job.status === "starting" || job.status === "launching") ? "inline-block" : "none";
        if (dismissBtn) dismissBtn.style.display = job.status === "failed" ? "inline-block" : "none";

        if (contentEl) {
          const logText = (job.logs && job.logs.length > 0) ? job.logs.join("\n") : (job.lastLog || "No log messages captured yet.");
          contentEl.textContent = logText;
          contentEl.scrollTop = contentEl.scrollHeight;
        }

        if (job.status === "ready") {
          showToast(`✓ Database ${job.name} is now online and healthy!`);
          setTimeout(() => {
            closeSpinLogsModal();
            loadAllData(false);
          }, 1800);
        }
      } catch (err) {
        console.error("Error refreshing spin logs", err);
      }
    }

    async function dismissSpinJob(jobId) {
      try {
        await fetch("/api/dismiss-spin", {
          method: "POST",
          headers: getApiHeaders(),
          body: JSON.stringify({ jobId })
        });
        state.pendingSpins = (state.pendingSpins || []).filter(p => p.id !== jobId);
        renderTree();
        if (activeSpinLogJobId === jobId) closeSpinLogsModal();
      } catch (err) {
        console.error("Error dismissing spin job", err);
      }
    }

    function dismissActiveSpinJob() {
      if (activeSpinLogJobId) dismissSpinJob(activeSpinLogJobId);
    }

    /* Container Telemetry & Logs */
    async function refreshContainerStats() {
      try {
        const res = await fetch("/api/stats");
        if (!res.ok) return;
        const data = await res.json();
        if (data.status === "ok" && data.stats) {
          state.statsByContainer = data.stats;
          if (state.selectedContainer) {
            updateSelectedStatsBadge(state.selectedContainer.name);
          }
        }
      } catch (e) {
        // Ignore transient background telemetry errors
      }
    }

    function updateSelectedStatsBadge(name) {
      const el = document.getElementById("selected-db-stats");
      if (!el) return;
      const st = state.statsByContainer && state.statsByContainer[name];
      if (!st) {
        el.style.display = "none";
        return;
      }
      el.textContent = `CPU ${st.cpu} | MEM ${st.memUsage}`;
      el.style.display = "inline-block";
    }

    async function openContainerLogsModal() {
      if (!state.selectedContainer) {
        showToast("Please select a container first.", true);
        return;
      }
      const modal = document.getElementById("container-logs-modal");
      const nameEl = document.getElementById("container-logs-name");
      if (nameEl) nameEl.textContent = state.selectedContainer.name;
      if (modal) modal.classList.add("show");
      await refreshContainerLogs();
    }

    function closeContainerLogsModal() {
      const modal = document.getElementById("container-logs-modal");
      if (modal) modal.classList.remove("show");
    }

    async function refreshContainerLogs() {
      if (!state.selectedContainer) return;
      const out = document.getElementById("container-logs-output");
      if (out) out.textContent = "Loading container logs...";
      try {
        const res = await fetch(`/api/container-logs?container=${encodeURIComponent(state.selectedContainer.name)}&tail=200`, { headers: getApiHeaders() });
        const data = await res.json();
        if (out) {
          if (data.status === "ok") {
            out.textContent = (data.logs && data.logs.length > 0) ? data.logs.join("\n") : "(No container output yet)";
            out.scrollTop = out.scrollHeight;
          } else {
            out.textContent = data.message || "Unable to fetch container logs.";
          }
        }
      } catch (err) {
        if (out) out.textContent = "Error fetching logs: " + err.message;
      }
    }

    /* Query Explain Plan */
    async function explainQuery() {
      if (!state.selectedContainer) {
        showToast("Please select a running database first.", true);
        return;
      }
      const editor = document.getElementById("sql-editor");
      const query = editor ? editor.value.trim() : "";
      if (!query) {
        showToast("Enter a SQL query to explain.", true);
        return;
      }
      switchViewTab("data");
      const errorBox = document.getElementById("error-box");
      const resultTable = document.getElementById("result-table");
      const emptyState = document.getElementById("empty-state");
      const meta = document.getElementById("results-meta");
      const timer = document.getElementById("results-timer");
      if (meta) meta.textContent = "Running EXPLAIN plan...";
      if (errorBox) errorBox.style.display = "none";

      try {
        const res = await fetch("/api/explain", {
          method: "POST",
          headers: getApiHeaders(),
          body: JSON.stringify({
            container: state.selectedContainer.name,
            engine: state.selectedContainer.engine,
            query: query
          })
        });
        const data = await res.json();
        if (data.status === "error") {
          if (meta) meta.textContent = "Explain error";
          if (resultTable) resultTable.style.display = "none";
          if (emptyState) emptyState.style.display = "none";
          if (errorBox) {
            errorBox.textContent = data.message;
            errorBox.style.display = "block";
          }
          return;
        }
        state.lastQueryResult = data;
        if (meta) meta.textContent = `Execution Plan (${data.rowCount} line${data.rowCount === 1 ? '' : 's'})`;
        if (timer) timer.textContent = `⏱ ${data.executionTimeMs || 0} ms`;
        if (emptyState) emptyState.style.display = "none";
        if (errorBox) errorBox.style.display = "none";
        state.gridData = { columns: data.columns, rows: data.rows };
        state.gridPage = 1;
        renderFilteredGrid();
      } catch (err) {
        if (errorBox) {
          errorBox.textContent = err.message;
          errorBox.style.display = "block";
        }
      }
    }

    /* Saved Query Bookmarks */
    function getSavedBookmarks() {
      try {
        return JSON.parse(localStorage.getItem("spindb_query_bookmarks") || "[]");
      } catch (e) {
        return [];
      }
    }

    function openBookmarksModal() {
      const modal = document.getElementById("bookmarks-modal");
      renderBookmarksList();
      if (modal) modal.classList.add("show");
    }

    function closeBookmarksModal() {
      const modal = document.getElementById("bookmarks-modal");
      if (modal) modal.classList.remove("show");
    }

    function renderBookmarksList() {
      const list = document.getElementById("bookmarks-list");
      if (!list) return;
      const bookmarks = getSavedBookmarks();
      if (bookmarks.length === 0) {
        list.innerHTML = `<div style="padding:20px; text-align:center; color:var(--text-muted); font-size:0.85rem;">No bookmarked queries yet. Enter a title above to save your current query.</div>`;
        return;
      }
      list.innerHTML = "";
      bookmarks.forEach(item => {
        const div = document.createElement("div");
        div.style.cssText = "background:var(--bg-primary); border:1px solid var(--border-color); border-radius:6px; padding:10px; display:flex; justify-content:space-between; align-items:flex-start; gap:10px;";
        div.innerHTML = `
          <div style="flex:1; cursor:pointer;">
            <div style="font-weight:600; font-size:0.85rem; color:var(--accent-cyan); margin-bottom:4px;">${escapeHtml(item.title)}</div>
            <pre style="font-family:var(--font-mono); font-size:0.78rem; color:var(--text-secondary); white-space:pre-wrap; margin:0;">${escapeHtml(item.query)}</pre>
          </div>
          <button class="btn-danger" style="padding:3px 8px; font-size:0.74rem;">Delete</button>
        `;
        div.firstElementChild.onclick = () => {
          loadHistoryQuery(item.query);
          closeBookmarksModal();
        };
        div.querySelector("button").onclick = () => deleteBookmark(item.id);
        list.appendChild(div);
      });
    }

    function saveCurrentBookmark() {
      const editor = document.getElementById("sql-editor");
      const titleInput = document.getElementById("bookmark-title-input");
      const query = editor ? editor.value.trim() : "";
      const title = titleInput ? titleInput.value.trim() : "";
      if (!query) {
        showToast("SQL editor is empty.", true);
        return;
      }
      if (!title) {
        showToast("Please enter a bookmark title.", true);
        return;
      }
      const bookmarks = getSavedBookmarks();
      bookmarks.unshift({ id: Date.now(), title, query });
      localStorage.setItem("spindb_query_bookmarks", JSON.stringify(bookmarks.slice(0, 50)));
      if (titleInput) titleInput.value = "";
      renderBookmarksList();
      showToast(`Saved bookmark '${title}'.`);
    }

    function deleteBookmark(id) {
      const bookmarks = getSavedBookmarks().filter(b => b.id !== id);
      localStorage.setItem("spindb_query_bookmarks", JSON.stringify(bookmarks));
      renderBookmarksList();
    }

    /* CSV / JSON Row Import */
    function openImportDataModal() {
      if (!state.selectedTable) {
        showToast("Please select a table in the database tree first.", true);
        return;
      }
      const modal = document.getElementById("import-data-modal");
      const target = document.getElementById("import-target-table");
      if (target) target.textContent = `${state.selectedTable.schema}.${state.selectedTable.table}`;
      if (modal) modal.classList.add("show");
    }

    function closeImportDataModal() {
      const modal = document.getElementById("import-data-modal");
      if (modal) modal.classList.remove("show");
    }

    async function submitImportData() {
      if (!state.selectedTable) return;
      const c = state.selectedTable.container;
      const schema = state.selectedTable.schema;
      const table = state.selectedTable.table;
      const fmtEl = document.getElementById("import-format-select");
      const textEl = document.getElementById("import-data-text");
      const fmt = fmtEl ? fmtEl.value : "csv";
      const dataText = textEl ? textEl.value : "";
      if (!dataText.trim()) {
        showToast("Paste CSV or JSON rows first.", true);
        return;
      }
      const btn = document.getElementById("btn-import-submit");
      if (btn) {
        btn.textContent = "⏳ Importing...";
        btn.disabled = true;
      }
      try {
        const res = await fetch("/api/import-data", {
          method: "POST",
          headers: getApiHeaders(),
          body: JSON.stringify({
            container: c.name,
            engine: c.engine,
            schema: schema,
            table: table,
            format: fmt,
            data: dataText
          })
        });
        const data = await res.json();
        if (data.status === "ok") {
          showToast(data.message || "Rows imported!");
          closeImportDataModal();
          switchViewTab("data");
          loadTableData(c, schema, table);
        } else {
          showToast(`Import failed: ${data.message}`, true);
        }
      } catch (err) {
        showToast(`Import error: ${err.message}`, true);
      } finally {
        if (btn) {
          btn.textContent = "📤 Import Rows";
          btn.disabled = false;
        }
      }
    }

    function showToast(msg, isError = false) {
      const t = document.getElementById("toast");
      if (!t) return;
      t.textContent = msg;
      t.style.backgroundColor = isError ? "var(--accent-red)" : "var(--accent-emerald)";
      t.classList.add("show");
      setTimeout(() => t.classList.remove("show"), 3500);
    }

    function toggleReadOnlyMode(enabled) {
      try {
        localStorage.setItem("spindb_studio_readonly", enabled ? "1" : "0");
      } catch (_err) {
        // Ignore storage errors in restricted contexts
      }
      showToast(enabled ? "Safe Mode enabled: mutating queries blocked" : "Safe Mode disabled");
    }

    (function initReadOnlyMode() {
      const el = document.getElementById("readonly-mode-toggle");
      if (!el) return;
      try {
        el.checked = localStorage.getItem("spindb_studio_readonly") === "1";
      } catch (_err) {
        el.checked = false;
      }
    })();

    // --- ER Diagram Modal ---
    async function openErDiagramModal() {
      const c = state.selectedContainer;
      if (!c) {
        showToast("Select a running database first.", true);
        return;
      }
      const modal = document.getElementById("er-diagram-modal");
      const titleEl = document.getElementById("er-target-container");
      const contentEl = document.getElementById("er-diagram-content");
      if (!modal || !contentEl) return;
      if (titleEl) titleEl.textContent = c.name;
      contentEl.textContent = "Loading schema & foreign-key relationships...";
      modal.classList.add("show");

      try {
        const url = `/api/er-diagram?container=${encodeURIComponent(c.name)}&engine=${encodeURIComponent(c.engine)}`;
        const res = await fetch(url);
        const data = await res.json();
        contentEl.innerHTML = "";
        if (data.status !== "ok") {
          contentEl.textContent = data.message || "Unable to load ER diagram.";
          return;
        }
        const tables = data.tables || [];
        const edges = data.edges || [];

        const summary = document.createElement("div");
        summary.style.cssText = "font-size:0.8rem; color:var(--text-secondary); margin-bottom:10px;";
        summary.textContent = `${tables.length} table(s), ${edges.length} foreign-key relationship(s)`;
        contentEl.appendChild(summary);

        if (tables.length > 0) {
          const tableGrid = document.createElement("div");
          tableGrid.style.cssText = "display:flex; flex-wrap:wrap; gap:8px; margin-bottom:14px;";
          tables.forEach(t => {
            const chip = document.createElement("span");
            chip.className = "sql-ac-chip";
            chip.textContent = t.schema && t.schema !== "default" ? `${t.schema}.${t.name}` : t.name;
            tableGrid.appendChild(chip);
          });
          contentEl.appendChild(tableGrid);
        }

        if (edges.length === 0) {
          const none = document.createElement("div");
          none.style.cssText = "font-size:0.8rem; color:var(--text-muted); padding:10px 0;";
          none.textContent = "No foreign-key relationships detected for this engine/schema.";
          contentEl.appendChild(none);
          return;
        }

        const svgNS = "http://www.w3.org/2000/svg";
        const svg = document.createElementNS(svgNS, "svg");
        const rowH = 38;
        svg.setAttribute("width", "100%");
        svg.setAttribute("viewBox", `0 0 640 ${Math.max(edges.length * rowH + 20, 60)}`);
        svg.style.cssText = "display:block; margin-bottom:12px;";
        edges.forEach((edge, idx) => {
          const y = 26 + idx * rowH;
          const line = document.createElementNS(svgNS, "line");
          line.setAttribute("x1", "220");
          line.setAttribute("y1", String(y));
          line.setAttribute("x2", "420");
          line.setAttribute("y2", String(y));
          line.setAttribute("stroke", "#38bdf8");
          line.setAttribute("stroke-width", "1.5");
          svg.appendChild(line);

          const leftTxt = document.createElementNS(svgNS, "text");
          leftTxt.setAttribute("x", "210");
          leftTxt.setAttribute("y", String(y + 4));
          leftTxt.setAttribute("text-anchor", "end");
          leftTxt.setAttribute("fill", "#e2e8f0");
          leftTxt.setAttribute("font-size", "11");
          leftTxt.textContent = `${edge.fromTable}.${edge.fromColumn}`;
          svg.appendChild(leftTxt);

          const rightTxt = document.createElementNS(svgNS, "text");
          rightTxt.setAttribute("x", "430");
          rightTxt.setAttribute("y", String(y + 4));
          rightTxt.setAttribute("fill", "#10b981");
          rightTxt.setAttribute("font-size", "11");
          rightTxt.textContent = `${edge.toTable}.${edge.toColumn}`;
          svg.appendChild(rightTxt);
        });
        contentEl.appendChild(svg);

        edges.forEach(edge => {
          const row = document.createElement("div");
          row.className = "er-edge-row";
          row.textContent = `${edge.fromTable}.${edge.fromColumn}  →  ${edge.toTable}.${edge.toColumn}`;
          contentEl.appendChild(row);
        });
      } catch (err) {
        contentEl.textContent = `ER diagram error: ${err.message}`;
      }
    }

    function closeErDiagramModal() {
      const modal = document.getElementById("er-diagram-modal");
      if (modal) modal.classList.remove("show");
    }

    // --- SQL Autocomplete Bar ---
    const SQL_KEYWORDS = [
      "SELECT", "FROM", "WHERE", "JOIN", "LEFT JOIN", "INNER JOIN", "GROUP BY",
      "ORDER BY", "LIMIT", "OFFSET", "INSERT INTO", "UPDATE", "DELETE FROM",
      "CREATE TABLE", "ALTER TABLE", "EXPLAIN", "COUNT(*)", "DISTINCT", "HAVING"
    ];

    function updateSqlAutocomplete(forceShow = false) {
      const editor = document.getElementById("sql-editor");
      const bar = document.getElementById("sql-autocomplete-bar");
      if (!editor || !bar) return;

      const pos = editor.selectionStart || 0;
      const before = editor.value.slice(0, pos);
      const match = before.match(/([A-Za-z_][A-Za-z0-9_.]*)$/);
      const prefix = match ? match[1].toLowerCase() : "";

      if (!forceShow && prefix.length < 2) {
        bar.style.display = "none";
        return;
      }

      const tableNames = [];
      if (state.selectedContainer && state.treeSchemas[state.selectedContainer.name]) {
        state.treeSchemas[state.selectedContainer.name].forEach(t => {
          if (t.name) tableNames.push(t.name);
          if (t.schema && t.schema !== "default" && t.name) tableNames.push(`${t.schema}.${t.name}`);
        });
      }

      const pool = Array.from(new Set([...tableNames, ...SQL_KEYWORDS]));
      const hits = pool.filter(item => !prefix || item.toLowerCase().startsWith(prefix)).slice(0, 12);
      if (hits.length === 0) {
        bar.style.display = "none";
        return;
      }

      bar.innerHTML = "";
      hits.forEach(token => {
        const chip = document.createElement("button");
        chip.type = "button";
        chip.className = "sql-ac-chip";
        chip.textContent = token;
        chip.onclick = () => {
          const curPos = editor.selectionStart || editor.value.length;
          const head = editor.value.slice(0, curPos);
          const tail = editor.value.slice(curPos);
          const replaced = head.replace(/([A-Za-z_][A-Za-z0-9_.]*)$/, token);
          editor.value = (replaced === head ? head + token : replaced) + " " + tail;
          editor.focus();
          bar.style.display = "none";
        };
        bar.appendChild(chip);
      });
      bar.style.display = "flex";
    }

    (function initSqlAutocomplete() {
      const editor = document.getElementById("sql-editor");
      if (!editor) return;
      editor.addEventListener("input", () => updateSqlAutocomplete(false));
      editor.addEventListener("keydown", (e) => {
        if ((e.ctrlKey || e.metaKey) && e.code === "Space") {
          e.preventDefault();
          updateSqlAutocomplete(true);
        } else if (e.key === "Escape") {
          const bar = document.getElementById("sql-autocomplete-bar");
          if (bar) bar.style.display = "none";
        }
      });
    })();

    // --- Saved Workspaces (localStorage) ---
    const WORKSPACES_KEY = "spindb_studio_workspaces_v1";

    function loadSavedWorkspaces() {
      try {
        const raw = localStorage.getItem(WORKSPACES_KEY);
        const parsed = raw ? JSON.parse(raw) : [];
        return Array.isArray(parsed) ? parsed : [];
      } catch (_err) {
        return [];
      }
    }

    function persistWorkspaces(list) {
      try {
        localStorage.setItem(WORKSPACES_KEY, JSON.stringify(list));
      } catch (_err) {
        showToast("Unable to save workspace to localStorage", true);
      }
    }

    function renderWorkspacesList() {
      const listEl = document.getElementById("workspaces-list");
      if (!listEl) return;
      const items = loadSavedWorkspaces();
      listEl.innerHTML = "";
      if (items.length === 0) {
        listEl.textContent = "No saved workspaces yet.";
        return;
      }
      items.forEach((ws, idx) => {
        const row = document.createElement("div");
        row.className = "workspace-row";

        const meta = document.createElement("div");
        const title = document.createElement("div");
        title.style.fontWeight = "600";
        title.textContent = ws.name;
        const sub = document.createElement("div");
        sub.style.cssText = "font-size:0.75rem; color:var(--text-secondary); font-family:var(--font-mono);";
        sub.textContent = `Container: ${ws.container || "none"} · Filter: "${ws.treeFilter || ""}" · Tabs: ${(ws.tabs || []).length}`;
        meta.appendChild(title);
        meta.appendChild(sub);

        const actions = document.createElement("div");
        actions.style.cssText = "display:flex; gap:6px;";
        const loadBtn = document.createElement("button");
        loadBtn.className = "btn-secondary";
        loadBtn.textContent = "Load";
        loadBtn.onclick = () => {
          const filterInput = document.getElementById("tree-search");
          state.treeFilter = ws.treeFilter || "";
          if (filterInput) filterInput.value = state.treeFilter;
          if (Array.isArray(ws.tabs) && ws.tabs.length > 0 && typeof renderConsoleTabs === "function") {
            state.consoleTabs = ws.tabs;
            renderConsoleTabs();
          }
          if (ws.container) {
            const match = (state.containers || []).find(c => c.name === ws.container);
            if (match && typeof connectAndSelectDatabase === "function") {
              connectAndSelectDatabase(match);
            }
          }
          renderTree();
          closeWorkspacesModal();
          showToast(`Loaded workspace '${ws.name}'`);
        };
        const delBtn = document.createElement("button");
        delBtn.className = "btn-danger";
        delBtn.textContent = "Delete";
        delBtn.onclick = () => {
          const next = loadSavedWorkspaces().filter((_x, i) => i !== idx);
          persistWorkspaces(next);
          renderWorkspacesList();
        };
        actions.appendChild(loadBtn);
        actions.appendChild(delBtn);

        row.appendChild(meta);
        row.appendChild(actions);
        listEl.appendChild(row);
      });
    }

    function openWorkspacesModal() {
      const modal = document.getElementById("workspaces-modal");
      if (!modal) return;
      renderWorkspacesList();
      modal.classList.add("show");
    }

    function closeWorkspacesModal() {
      const modal = document.getElementById("workspaces-modal");
      if (modal) modal.classList.remove("show");
    }

    function saveCurrentWorkspace() {
      const input = document.getElementById("workspace-name-input");
      const name = (input ? input.value : "").trim();
      if (!name) {
        showToast("Enter a workspace name.", true);
        return;
      }
      const list = loadSavedWorkspaces().filter(ws => ws.name !== name);
      list.unshift({
        name,
        container: state.selectedContainer ? state.selectedContainer.name : "",
        treeFilter: state.treeFilter || "",
        tabs: Array.isArray(state.consoleTabs) ? state.consoleTabs.slice(0, 10) : [],
        savedAt: new Date().toISOString(),
      });
      persistWorkspaces(list.slice(0, 20));
      if (input) input.value = "";
      renderWorkspacesList();
      showToast(`Saved workspace '${name}'`);
    }
