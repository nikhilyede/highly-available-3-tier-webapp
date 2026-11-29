(() => {
  "use strict";
  const columns = [
    { key: "todo", title: "To do", empty: "Nothing queued. Add a task above." },
    { key: "doing", title: "In progress", empty: "Drag a task here when you start it." },
    { key: "done", title: "Done", empty: "Finished tasks land here." }
  ];
  let tasks = [];
  let priorityFilter = "all";
  let searchText = "";
  let draggedId = null;
  let isAdmin = false;
  let csrfToken = "";
  const $ = id => document.getElementById(id);
  const api = "/api/tasks";

  function notify(message, error = false) {
    const el = $("notice");
    el.textContent = message;
    el.classList.toggle("error", error);
    if (message) window.setTimeout(() => { if (el.textContent === message) el.textContent = ""; }, 4000);
  }
  function escapeHtml(value) {
    return String(value ?? "").replace(/[&<>"']/g, c => ({
      "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
    }[c]));
  }
  function isLate(task) {
    return Boolean(task.due_date && task.status !== "done" &&
      task.due_date < new Date().toISOString().slice(0, 10));
  }
  async function request(url, options = {}) {
    const response = await fetch(url, {
      ...options,
      headers: {
        "Content-Type": "application/json",
        ...(csrfToken ? { "X-CSRF-Token": csrfToken } : {}),
        ...(options.headers || {})
      },
      credentials: "same-origin"
    });
    const body = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(body.error || `Request failed (${response.status})`);
    return body;
  }
  async function loadTasks(showMessage = false) {
    $("board").innerHTML = '<div class="loading">Loading tasks from your database…</div>';
    try {
      tasks = await request(api);
      render();
      if (showMessage) notify("Tasks refreshed from MySQL.");
    } catch (error) {
      $("board").innerHTML = '<div class="loading">Could not load tasks. Check the Flask service and database.</div>';
      notify(error.message, true);
    }
  }
  function updateStats() {
    const total = tasks.length;
    const done = tasks.filter(t => t.status === "done").length;
    $("totalCount").textContent = total;
    $("doingCount").textContent = tasks.filter(t => t.status === "doing").length;
    $("doneCount").textContent = done;
    $("lateCount").textContent = tasks.filter(isLate).length;
    const percent = total ? Math.round(done / total * 100) : 0;
    $("progressPercent").textContent = `${percent}%`;
    $("progressArc").style.strokeDashoffset = 257.6 * (1 - percent / 100);
  }
  function visibleTasks(status) {
    return tasks.filter(task =>
      task.status === status &&
      (priorityFilter === "all" || task.priority === priorityFilter) &&
      `${task.title} ${task.service} ${task.description || ""}`.toLowerCase().includes(searchText)
    );
  }
  function render() {
    const board = $("board");
    board.innerHTML = "";
    columns.forEach(column => {
      const list = visibleTasks(column.key);
      const section = document.createElement("section");
      section.className = "column";
      section.dataset.status = column.key;
      let html = `<div class="column-head"><h2>${column.title}</h2><span class="count">${list.length}</span></div>`;
      if (!list.length) html += `<div class="empty">${column.empty}</div>`;
      list.forEach(task => {
        const due = task.due_date
          ? `<span class="due ${isLate(task) ? "late" : ""}">${isLate(task) ? "Overdue · " : "Due · "}${escapeHtml(task.due_date)}</span>`
          : "";
        html += `<article class="task-card ${escapeHtml(task.priority)} ${task.status === "done" ? "done" : ""}" draggable="${isAdmin ? "true" : "false"}" data-id="${task.id}">
          <p class="task-title">${escapeHtml(task.title)}</p>
          ${task.description ? `<p class="task-description">${escapeHtml(task.description)}</p>` : ""}
          <div class="meta"><span class="tag">${escapeHtml(task.service)}</span>
          <span class="priority ${escapeHtml(task.priority)}">${escapeHtml(task.priority)} priority</span>${due}</div>
          ${isAdmin ? `<div class="card-actions">
            <button type="button" data-action="edit">Edit</button>
            ${task.status !== "todo" ? '<button type="button" data-action="left" aria-label="Move left">←</button>' : ""}
            ${task.status !== "done" ? '<button type="button" data-action="right" aria-label="Move right">→</button>' : ""}
            <button type="button" class="delete" data-action="delete">Delete</button>
          </div>` : ""}</article>`;
      });
      section.innerHTML = html;
      board.appendChild(section);
    });
    updateStats();
  }
  async function updateTask(id, changes) {
    await request(`${api}/${id}`, { method: "PUT", body: JSON.stringify(changes) });
    await loadTasks();
  }
  function openEdit(task) {
    $("editId").value = task.id;
    $("editTitle").value = task.title;
    $("editDescription").value = task.description || "";
    $("editService").value = task.service || "General";
    $("editPriority").value = task.priority;
    $("editStatus").value = task.status;
    $("editDue").value = task.due_date || "";
    $("editDialog").showModal();
  }

  async function initializeAccess() {
    try {
      const response = await fetch("/api/auth/status", { credentials: "same-origin" });
      const state = await response.json();
      isAdmin = response.ok && state.authenticated === true;
      csrfToken = typeof state.csrf_token === "string" ? state.csrf_token : "";
      const composer = document.querySelector(".composer");
      const clearButton = $("clearCompleted");
      const editDialog = $("editDialog");
      if (composer) composer.hidden = !isAdmin;
      if (clearButton) clearButton.hidden = !isAdmin;
      if (editDialog) editDialog.hidden = !isAdmin;
      const authState = $("cloudops-auth-state");
      const loginLink = $("cloudops-login");
      const logoutForm = $("cloudops-logout");
      const logoutToken = $("cloudops-csrf");
      if (authState) authState.textContent = isAdmin ? `Admin: ${state.username || "signed in"}` : "Public read-only";
      if (loginLink) loginLink.style.display = isAdmin ? "none" : "inline";
      if (logoutForm) logoutForm.style.display = isAdmin ? "inline" : "none";
      if (logoutToken) logoutToken.value = csrfToken;
      window.CLOUDOPS_CSRF_TOKEN = csrfToken;
    } catch (_) {
      isAdmin = false;
      const composer = document.querySelector(".composer");
      if (composer) composer.hidden = true;
      if ($("clearCompleted")) $("clearCompleted").hidden = true;
    }
  }

  $("addForm").addEventListener("submit", async event => {
    event.preventDefault();
    const title = $("taskTitle").value.trim();
    if (!title) return;
    const payload = {
      title,
      service: $("taskService").value,
      priority: $("taskPriority").value,
      due_date: $("taskDue").value,
      status: "todo"
    };
    try {
      await request(api, { method: "POST", body: JSON.stringify(payload) });
      $("addForm").reset();
      $("taskService").value = "General";
      $("taskPriority").value = "medium";
      await loadTasks();
      notify("Task added and saved to MySQL.");
    } catch (error) { notify(error.message, true); }
  });

  $("board").addEventListener("click", async event => {
    const button = event.target.closest("button[data-action]");
    const card = event.target.closest(".task-card");
    if (!button || !card) return;
    const task = tasks.find(t => t.id === Number(card.dataset.id));
    if (!task) return;
    const action = button.dataset.action;
    try {
      if (action === "edit") return openEdit(task);
      if (action === "delete") {
        if (!confirm(`Delete "${task.title}"?`)) return;
        await request(`${api}/${task.id}`, { method: "DELETE" });
        await loadTasks();
        notify("Task deleted.");
      } else {
        const index = columns.findIndex(c => c.key === task.status);
        const next = columns[index + (action === "right" ? 1 : -1)];
        if (next) await updateTask(task.id, { status: next.key });
      }
    } catch (error) { notify(error.message, true); }
  });

  $("board").addEventListener("dragstart", event => {
    const card = event.target.closest(".task-card");
    if (!isAdmin || !card) return;
    draggedId = Number(card.dataset.id);
    card.classList.add("dragging");
    event.dataTransfer.effectAllowed = "move";
    event.dataTransfer.setData("text/plain", String(draggedId));
  });
  $("board").addEventListener("dragend", () => {
    draggedId = null;
    document.querySelectorAll(".column").forEach(c => c.classList.remove("over"));
  });
  $("board").addEventListener("dragover", event => {
    const column = event.target.closest(".column");
    if (!column) return;
    event.preventDefault();
    document.querySelectorAll(".column").forEach(c => c.classList.toggle("over", c === column));
  });
  $("board").addEventListener("drop", async event => {
    const column = event.target.closest(".column");
    if (!isAdmin || !column || !draggedId) return;
    event.preventDefault();
    const id = draggedId;
    draggedId = null;
    try {
      await updateTask(id, { status: column.dataset.status });
      notify("Task moved and saved.");
    } catch (error) { notify(error.message, true); }
  });

  $("editForm").addEventListener("submit", async event => {
    event.preventDefault();
    const id = $("editId").value;
    const payload = {
      title: $("editTitle").value.trim(),
      description: $("editDescription").value,
      service: $("editService").value,
      priority: $("editPriority").value,
      status: $("editStatus").value,
      due_date: $("editDue").value
    };
    try {
      await updateTask(id, payload);
      $("editDialog").close();
      notify("Task updated.");
    } catch (error) { notify(error.message, true); }
  });
  $("closeDialog").addEventListener("click", () => $("editDialog").close());
  $("cancelEdit").addEventListener("click", () => $("editDialog").close());
  $("searchInput").addEventListener("input", event => {
    searchText = event.target.value.trim().toLowerCase();
    render();
  });
  $("priorityFilters").addEventListener("click", event => {
    const button = event.target.closest("button[data-filter]");
    if (!button) return;
    priorityFilter = button.dataset.filter;
    document.querySelectorAll(".chip").forEach(chip => {
      const active = chip === button;
      chip.classList.toggle("active", active);
      chip.setAttribute("aria-pressed", String(active));
    });
    render();
  });
  $("clearCompleted").addEventListener("click", async () => {
    const count = tasks.filter(t => t.status === "done").length;
    if (!count) return notify("There are no completed tasks to clear.");
    if (!confirm(`Delete all ${count} completed task(s)?`)) return;
    try {
      const result = await request(`${api}/completed`, { method: "DELETE" });
      await loadTasks();
      notify(`${result.deleted} completed task(s) cleared.`);
    } catch (error) { notify(error.message, true); }
  });
  $("refreshBtn").addEventListener("click", () => loadTasks(true));
  $("themeBtn").addEventListener("click", () => {
    const root = document.documentElement;
    const dark = root.dataset.theme === "dark";
    root.dataset.theme = dark ? "light" : "dark";
    $("themeBtn").textContent = dark ? "☾ Theme" : "☀ Theme";
    try { localStorage.setItem("cloudops-theme", root.dataset.theme); } catch (_) {}
  });
  let themeInitialized = false;
  try {
    const savedTheme = localStorage.getItem("cloudops-theme");
    if (savedTheme === "dark" || savedTheme === "light") {
      document.documentElement.dataset.theme = savedTheme;
      $("themeBtn").textContent = savedTheme === "dark" ? "☀ Theme" : "☾ Theme";
      themeInitialized = true;
    }
  } catch (_) {}
  if (!themeInitialized) {
    document.documentElement.dataset.theme = "dark";
    $("themeBtn").textContent = "☀ Theme";
    try { localStorage.setItem("cloudops-theme", "dark"); } catch (_) {}
  }
  initializeAccess().then(() => loadTasks());
})();
