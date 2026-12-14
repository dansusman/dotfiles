local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"

local function terminal_call(method, session_id, block_id)
  return rex.block.call(TERMINAL, method, { session_id = session_id, block_id = block_id })
end

local function block_pwd(session_id, block_id)
  local r = terminal_call("pwd", session_id, block_id)
  if r == nil or r.pwd == nil then return nil end
  local path = r.pwd:gsub("^file://[^/]*", "")
  return (path:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

local function age(iso_time)
  local y, mo, d, h, mi, s = iso_time:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if y == nil then return "" end
  local seconds = os.time() - os.time{ year = y, month = mo, day = d, hour = h, min = mi, sec = s }
  if seconds < 60 then return seconds .. "s" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
  if seconds < 86400 then return math.floor(seconds / 3600) .. "h" end
  return math.floor(seconds / 86400) .. "d"
end

local function with_bin_path(argv)
  local command = { "sh", "-c", 'PATH="$HOME/bin:$PATH" exec "$0" "$@"' }
  for _, arg in ipairs(argv) do table.insert(command, arg) end
  return command
end

local function focused_block(session_id)
  local view = rex.session.view{ session_id = session_id }
  local block_id
  for _, window in ipairs(view and view.windows or {}) do
    if window.window_id == view.active_window_id then
      for _, layer in ipairs(window.layers or {}) do
        for _, block in ipairs(layer.kind == "tiled" and layer.blocks or {}) do
          if block_id == nil or block.block_id == window.focused_block_id then block_id = block.block_id end
        end
      end
    end
  end
  return block_id
end

local function attached_session(ctx)
  if ctx.session_id ~= nil then return ctx.session_id end
  local list = rex.call("client.list")
  for _, client in ipairs(list and list.clients or {}) do
    if client.client_id == ctx.client_id and client.session_ids then return client.session_ids[1] end
  end
end

local function action_target(ctx)
  local session_id = attached_session(ctx)
  if session_id == nil then error("Open a session first", 0) end
  return session_id, ctx.block_id or focused_block(session_id)
end

local function open_float(ctx, argv)
  local session_id, block_id = action_target(ctx)
  local command = { "env", "REX_ORIGIN_BLOCK=" .. (block_id or "") }
  for _, arg in ipairs(with_bin_path(argv)) do table.insert(command, arg) end
  local _, err = rex.session.new_layer{
    session_id = session_id,
    bounds = { 0.05, 0.05, 0.9, 0.9 },
    focus  = true,
    layout = rex.layout.block{
      flavor  = SHELL,
      options = { cwd = block_pwd(session_id, block_id), command = command },
    },
  }
  if err ~= nil then error(err, 0) end
end

local function open_throwaway_session(label, argv)
  local command = { "sh", "-c", 'PATH="$HOME/bin:$PATH" "$@"; rex kill "$REX_BLOCK"', "sh" }
  for _, arg in ipairs(argv) do table.insert(command, arg) end
  local created, err = rex.call("session.create", {
    label           = label,
    initial_windows = { {
      window_label = label,
      layout       = rex.layout.block{ flavor = SHELL, options = { cwd = os.getenv("HOME"), command = command } },
    } },
  })
  if created == nil then error(err, 0) end
  rex.client.queue("session.select", { session_id = created.session_id })
end

local function open_picker(ctx, label, argv)
  if attached_session(ctx) == nil then
    open_throwaway_session(label, argv)
  else
    open_float(ctx, argv)
  end
end

rex.action{
  name  = "xcode",
  title = "Open Worktree in Xcode",
  run   = function(ctx)
    local session_id, block_id = action_target(ctx)
    local dir = block_pwd(session_id, block_id)
    if dir == nil then error("No directory for this pane", 0) end
    rex.exec{ "sh", "-c", '"$0" "$1" >/dev/null 2>&1 &', os.getenv("HOME") .. "/bin/open-session-xcode", dir }
  end,
}

rex.action{
  name  = "lazygit",
  title = "Lazygit",
  run   = function(ctx) open_float(ctx, { "lazygit" }) end,
}

rex.action{
  name  = "sesh_pick",
  title = "Sesh Sessions…",
  args  = { root = "boolean?" },
  run   = function(ctx, args)
    open_picker(ctx, "sesh", args.root and { "sesh-pick", "root" } or { "sesh-pick" })
  end,
}

rex.action{
  name  = "close_pane",
  title = "Close Pane or Tab",
  run   = function(ctx)
    local session_id = action_target(ctx)
    local view = rex.session.view{ session_id = session_id }
    local panes = 0
    for _, window in ipairs(view and view.windows or {}) do
      if window.window_id == view.active_window_id then
        for _, layer in ipairs(window.layers or {}) do
          if layer.kind == "tiled" then panes = panes + #(layer.blocks or {}) end
        end
      end
    end
    rex.client.queue(panes <= 1 and "client.tab.close" or "pane.close")
  end,
}

rex.action{
  name  = "claude_resume",
  title = "Resume Claude Conversation…",
  run   = function(ctx) open_picker(ctx, "claude-resume", { "claude-resume-pick" }) end,
}

rex.action{
  name  = "claude_split",
  title = "Split with Claude Code",
  run   = function(ctx)
    local session_id, block_id = action_target(ctx)
    local _, err = rex.session.new_split{
      session_id = session_id,
      anchor_id = block_id,
      direction = "horizontal",
      side      = "after",
      focus     = true,
      layout    = rex.layout.block{
        flavor  = SHELL,
        options = { cwd = block_pwd(session_id, block_id), command = with_bin_path{ "claude" } },
      },
    }
    if err ~= nil then error(err, 0) end
  end,
}

rex.action{
  name  = "pr_table",
  title = "PR Comment Tables…",
  run   = function(ctx)
    local session_id, block_id = action_target(ctx)
    local listed = rex.exec{ "sh", "-c", 'ls -t "$HOME"/.claude/pr-tables/*/*.html 2>/dev/null' }
    local items = {}
    for path in listed.stdout:gmatch("[^\n]+") do
      local repo, num = path:match("([^/]+)/(%d+)%.html$")
      if repo ~= nil then table.insert(items, { id = path, title = "#" .. num, subtitle = repo }) end
    end
    if #items == 0 then error("No PR tables yet", 0) end

    local choice = rex.ui.pick{ title = "PR tables", placeholder = "Filter", items = items }
    if choice == nil then return end
    local _, err = rex.session.new_split{
      session_id = session_id,
      anchor_id = block_id,
      direction = "horizontal",
      side      = "after",
      focus     = true,
      layout    = rex.layout.block{
        flavor  = SHELL,
        options = { command = { "terminal-browser", "open", choice } },
      },
    }
    if err ~= nil then error(err, 0) end
  end,
}

local CLAUDE_STATES = {
  blocked = { rank = 0, glyph = "◐", sesh = "waiting", priority = 2 },
  error   = { rank = 1, glyph = "⚠", sesh = "interrupted", priority = 3 },
  done    = { rank = 2, glyph = "✓", sesh = "done", priority = 4 },
  idle    = { rank = 2, glyph = " " },
  working = { rank = 3, glyph = "●", sesh = "running", priority = 1 },
}

local function sessions()
  local list, err = rex.call("session.list")
  if list == nil then error(err, 0) end
  return list.sessions or {}
end

rex.action{
  name  = "tab_goto",
  title = "Go to Tab",
  args  = { index = "number" },
  run   = function(_, args)
    local count = 0
    for _, session in ipairs(sessions()) do
      local view = rex.session.view{ session_id = session.session_id }
      count = count + #(view and view.windows or {})
    end
    if count == 0 then return end
    rex.client.queue("client.tab.goto", { index = math.min(args.index, count) })
  end,
}

local function claude_record(session_id, block_id)
  local status = terminal_call("program_status", session_id, block_id)
  for _, record in ipairs(status and status.records or {}) do
    if record.effective_app == "claude-code" and CLAUDE_STATES[record.state] ~= nil then
      return record
    end
  end
end

local function placed_blocks(session_id)
  local placed = {}
  rex.call("session.attach", { session_id = session_id })
  local blocks = rex.session.list_blocks{ session_id = session_id }
  for _, block in ipairs(blocks and blocks.blocks or {}) do
    if block.placement == "placed" then table.insert(placed, block) end
  end
  return placed
end

local function claude_panes(skip_block_id)
  local panes = {}
  for _, session in ipairs(sessions()) do
    for _, block in ipairs(placed_blocks(session.session_id)) do
      local record = block.block_id ~= skip_block_id and claude_record(session.session_id, block.block_id)
      if record then
        table.insert(panes, {
          session = session,
          block   = block,
          record  = record,
          state   = CLAUDE_STATES[record.state],
        })
      end
    end
  end
  table.sort(panes, function(a, b)
    if a.state.rank ~= b.state.rank then return a.state.rank < b.state.rank end
    return a.record.updated_at < b.record.updated_at
  end)
  return panes
end

rex.action{
  name  = "claude_pick",
  title = "Claude Sessions…",
  run   = function(ctx)
    local panes = claude_panes(ctx.block_id)
    local items = {}
    for _, pane in ipairs(panes) do
      local title = terminal_call("title", pane.session.session_id, pane.block.block_id)
      local dir = block_pwd(pane.session.session_id, pane.block.block_id) or ""
      table.insert(items, {
        id       = pane.session.session_id .. " " .. pane.block.block_id,
        title    = pane.state.glyph .. "  " .. (title and title.title or pane.block.label),
        subtitle = pane.session.label .. "  ·  " .. dir:gsub("^.*/", ""),
        detail   = age(pane.record.updated_at),
        icon     = "terminal",
      })
    end
    if #items == 0 then error("No other active Claude sessions", 0) end

    local choice = rex.ui.pick{ title = "Claude sessions", placeholder = "Filter", items = items }
    if choice == nil then return end

    local session_id, block_id = choice:match("^(%S+) (%S+)$")
    rex.session.focus_block{ session_id = session_id, block_id = block_id }
    rex.client.queue("session.select", { session_id = session_id })
  end,
}

rex.action{
  name        = "session_summary",
  title       = "Session Summary",
  description = "Each session's label, focused block and its directory, and its most urgent Claude status.",
  run         = function()
    local summary = {}
    for _, session in ipairs(sessions()) do
      local status
      for _, block in ipairs(placed_blocks(session.session_id)) do
        local record = claude_record(session.session_id, block.block_id)
        local state = record and CLAUDE_STATES[record.state]
        if state and state.sesh and (status == nil or state.priority < CLAUDE_STATES[status].priority) then
          status = record.state
        end
      end
      local block_id = focused_block(session.session_id)
      table.insert(summary, {
        label      = session.label,
        session_id = session.session_id,
        block_id   = block_id,
        path       = block_id and block_pwd(session.session_id, block_id),
        status     = status and CLAUDE_STATES[status].sesh,
      })
    end
    return summary
  end,
}

rex.bind("ctrl+a>ctrl+a", "pane.send_key", { key = "ctrl+a" })

rex.bind("ctrl+a>shift+n", "client.tab.previous")
rex.bind("ctrl+a>n", "client.tab.next")
for i = 1, 9 do
  rex.bind("ctrl+a>" .. i, "tab_goto", { index = i })
end

rex.bind("ctrl+a>shift+j", "pane.resize", { amount = 5, direction = "down" })
rex.bind("ctrl+a>shift+h", "pane.resize", { amount = 5, direction = "left" })
rex.bind("ctrl+a>shift+l", "pane.resize", { amount = 5, direction = "right" })

rex.bind("ctrl+a>v", "pane.split", { direction = "right" })
rex.bind("ctrl+a>s", "pane.split", { direction = "down" })
rex.bind("ctrl+a>c", "client.tab.new")

rex.bind("ctrl+a>h", "pane.focus", { direction = "left" })
rex.bind("ctrl+a>j", "pane.focus", { direction = "down" })
rex.bind("ctrl+a>k", "pane.focus", { direction = "up" })
rex.bind("ctrl+a>l", "pane.focus", { direction = "right" })

rex.bind("ctrl+a>x", "close_pane")
rex.bind("ctrl+a>r", "client.config.reload")

rex.bind("ctrl+a>shift+k", "sesh_pick")
rex.bind("shift+cmd+k", "sesh_pick")
rex.bind("cmd+j", "sesh_pick")
rex.bind("ctrl+a>shift+r", "sesh_pick", { root = true })
rex.bind("shift+cmd+r", "sesh_pick", { root = true })
rex.bind("ctrl+a>g", "lazygit")
rex.bind("cmd+g", "lazygit")
rex.bind("ctrl+a>q", "xcode")
rex.bind("shift+cmd+x", "xcode")
rex.bind("ctrl+a>shift+a", "claude_pick")
rex.bind("shift+cmd+n", "claude_pick")
rex.bind("ctrl+a>shift+o", "claude_resume")
rex.bind("shift+cmd+o", "claude_resume")
rex.bind("ctrl+a>shift+e", "claude_split")
rex.bind("shift+cmd+e", "claude_split")
rex.bind("ctrl+a>t", "pr_table")
rex.bind("shift+cmd+t", "pr_table")

rex.mode("repeat", { exclusive = true })
rex.bind("ctrl+a>ctrl+r", "client.mode.enter", { name = "repeat" })
rex.bind("repeat/enter", "client.mode.exit")
rex.bind("repeat/escape", "client.mode.exit")
rex.bind("repeat/shift+n", "client.tab.previous")
rex.bind("repeat/n", "client.tab.next")
