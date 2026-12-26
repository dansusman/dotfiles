local TERMINAL = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"

local HOME = os.getenv("HOME")
local REPO = HOME .. "/Developer/notability"
local GH_REPO = "Ginger-Labs/Notability"
local REX_BIN = HOME .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
local TOOL_PATH = HOME .. "/bin:" .. HOME .. "/.local/bin:/opt/homebrew/bin:" .. REX_BIN .. ":/usr/bin:/bin"

local function terminal_call(method, session_id, block_id)
  return rex.block.call(TERMINAL, method, { session_id = session_id, block_id = block_id })
end

local function block_pwd(session_id, block_id)
  local r = terminal_call("pwd", session_id, block_id)
  if r == nil or r.pwd == nil then
    local p = terminal_call("process", session_id, block_id)
    return p and p.foreground and p.foreground.cwd
  end
  local path = r.pwd:gsub("^file://[^/]*", "")
  return (path:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

local function git_dir(session_id, block_id)
  local r = rex.exec({ "sh", "-c", 'd=$(cat "$HOME/.cache/claude-repo/$0" 2>/dev/null) && [ -d "$d" ] && printf %s "$d"',
    ((block_id or ""):gsub("^block:", "")) })
  if r ~= nil and r.ok and r.stdout ~= "" then return r.stdout end
  return block_pwd(session_id, block_id)
end

local function with_bin_path(argv)
  local command = { "sh", "-c", 'PATH="' .. TOOL_PATH .. ':$PATH" exec "$0" "$@"' }
  for _, arg in ipairs(argv) do table.insert(command, arg) end
  return command
end

local function run(argv, timeout)
  local r = rex.exec(argv, { env = { PATH = TOOL_PATH }, timeout = timeout or 15 })
  if r == nil or not r.ok then
    error(argv[1] .. " failed: " .. (r and r.stderr or "not found"), 0)
  end
  return r.stdout
end

local function slugify(text)
  local slug = text:lower():gsub("[^a-z0-9]+", "-"):gsub("^-+", ""):sub(1, 30):gsub("-+$", "")
  return slug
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

local function open_float(ctx, argv, cwd_for)
  local session_id, block_id = action_target(ctx)
  local command = { "env", "REX_ORIGIN_BLOCK=" .. (block_id or "") }
  for _, arg in ipairs(with_bin_path(argv)) do table.insert(command, arg) end
  local created, err = rex.session.new_layer{
    session_id = session_id,
    bounds = { 0.05, 0.05, 0.9, 0.9 },
    focus  = true,
    layout = rex.layout.block{
      flavor  = SHELL,
      options = { cwd = (cwd_for or block_pwd)(session_id, block_id), command = command },
    },
  }
  if err ~= nil then error(err, 0) end
  local focus = rex.json.encode{ session_id = session_id, layer_id = created.layer_id, state = "normal", focus = true }
  rex.exec.start({ "sh", "-c", 'sleep 0.2; rex api call -s "$0" session.set_layer_state "$1"', session_id, focus },
    { env = { PATH = TOOL_PATH }, detach = true })
end

local function show_soon(ctx, session_id, window_id)
  local select = 'sleep 0.2; rex -C "$0" do session.select session_id="$1"' .. (window_id and ' window_id="$2"' or "")
  rex.exec.start({ "sh", "-c", select, ctx.client_id, session_id, window_id },
    { env = { PATH = TOOL_PATH }, detach = true })
end

local function new_session(ctx, label, cwd, command)
  local created, err = rex.call("session.create", {
    label           = label,
    initial_windows = { {
      layout       = rex.layout.block{ flavor = SHELL, options = { cwd = cwd, command = command } },
    } },
  })
  if created == nil then error(err, 0) end
  show_soon(ctx, created.session_id)
end

local function sessions()
  local list, err = rex.call("session.list")
  if list == nil then error(err, 0) end
  return list.sessions or {}
end

local function shell_command(script, args)
  local command = { "sh", "-c", 'PATH="' .. TOOL_PATH .. ':$PATH"; ' .. script, "sh" }
  for _, arg in ipairs(args) do table.insert(command, arg) end
  return command
end

local CLAUDE = { "claude-safe" }
local CLAUDE_IN_SHARED_SESSION = {
  "claude-safe", "--append-system-prompt",
  "This Rex session is already named and other tabs share it. Never run `rex session rename`, even if other instructions say to.",
}
local LOGIN_SHELL = { os.getenv("SHELL") or "/bin/zsh", "-l" }

local NEW_WORKTREE = [[
set -e
cd "$REPO"
name="$1"; shift
n="$name"; i=2
while git show-ref --verify --quiet "refs/heads/susman/$n" || [ -e "susman/$n" ]; do
  n="$name-$i"; i=$((i + 1))
done
git fetch origin staging
git worktree add "susman/$n" -b "susman/$n" origin/staging
cd "susman/$n"
exec "$@"
]]

local PR_WORKTREE = [[
set -e
cd "$REPO"
number="$1"; ref="$2"; shift 2
tree="agent/pr-$number-$(printf '%s' "$ref" | tr '/' '-' | tr -cd '[:alnum:]-')"
if [ ! -d "$tree" ]; then
  git fetch origin "$ref"
  if git show-ref --verify --quiet "refs/heads/$ref"; then
    git worktree add "$tree" "$ref"
  else
    git worktree add "$tree" -b "$ref" "origin/$ref"
  fi
fi
cd "$tree"
exec "$@"
]]

local function in_repo(script, args, program)
  local all = {}
  for _, arg in ipairs(args) do table.insert(all, arg) end
  for _, arg in ipairs(program) do table.insert(all, arg) end
  return shell_command('REPO="' .. REPO .. '"; ' .. script, all)
end

local function ask_worktree_name()
  local source = rex.ui.pick{
    title = "New worktree",
    items = {
      { id = "purpose", title = "From a short purpose", icon = "branch" },
      { id = "issue", title = "From an assigned GitHub issue", icon = "tag" },
    },
  }
  if source == nil then return nil end

  if source == "purpose" then
    local purpose = rex.ui.input{ title = "What's this worktree for?", placeholder = "fix sticky note crash" }
    return purpose and slugify(purpose)
  end

  local issues = rex.json.decode(run{
    "gh", "issue", "list", "-R", GH_REPO, "--assignee", "@me", "--state", "open",
    "--json", "number,title", "--limit", "50",
  }) or {}
  local items = {}
  for _, issue in ipairs(issues) do
    table.insert(items, { id = issue.number .. "-" .. slugify(issue.title), title = issue.title, subtitle = "#" .. issue.number })
  end
  if #items == 0 then error("No open issues assigned to you", 0) end
  return rex.ui.pick{ title = "Issue", placeholder = "Filter", items = items }
end

local function start_worktree(ctx, program)
  local name = ask_worktree_name()
  if name == nil or name == "" then return end
  new_session(ctx, name, REPO, in_repo(NEW_WORKTREE, { name }, program))
end

local function worktree_items(items)
  local listed = run{ "git", "-C", REPO .. "/staging", "worktree", "list", "--porcelain" }
  for entry in (listed .. "\n"):gmatch("(.-)\n\n") do
    local path = entry:match("^worktree (%S+)")
    local branch = entry:match("branch refs/heads/(%S+)")
    if path and branch then
      table.insert(items, { id = path, title = path:sub(#REPO + 2), subtitle = branch, icon = "folder" })
    end
  end
  return items
end

local function pick_directory()
  local items = {}
  for path in run{ "zoxide", "query", "--list" }:gmatch("[^\n]+") do
    table.insert(items, { id = path, title = path:match("[^/]+$") or path, subtitle = path:gsub("^" .. HOME, "~"), icon = "folder" })
  end
  local choice = rex.ui.pick{
    title       = "Directory",
    placeholder = "Filter, or type a path",
    items       = items,
    allow_other = true,
  }
  if type(choice) ~= "table" then return choice end
  local typed = choice.text:gsub("^%s+", ""):gsub("%s+$", ""):gsub("^~", HOME)
  return (run{ "sh", "-c", 'cd "$HOME" && cd -- "$1" && pwd', "sh", typed }:gsub("\n$", ""))
end

local PLACES = {
  { "staging", "Staging", function(ctx, command) new_session(ctx, "staging", REPO .. "/staging", command) end },
  { "review", "Review", function(ctx, command) new_session(ctx, "review", REPO .. "/review", command) end },
  { "existing_worktree", "a Worktree…", function(ctx, command)
    local path = rex.ui.pick{ title = "Worktree", placeholder = "Filter", items = worktree_items{} }
    if path ~= nil then new_session(ctx, path:match("[^/]+$"), path, command) end
  end },
  { "worktree", "a New Worktree…", function(ctx, command) start_worktree(ctx, command or LOGIN_SHELL) end },
  { "directory", "a Directory…", function(ctx, command)
    local path = pick_directory()
    if path ~= nil then new_session(ctx, path:match("[^/]+$") or path, path, command) end
  end },
}

for _, place in ipairs(PLACES) do
  local name, title, open = place[1], place[2], place[3]
  rex.action{ name = "claude_" .. name, title = "Claude in " .. title, run = function(ctx) open(ctx, with_bin_path(CLAUDE)) end }
  rex.action{ name = "terminal_" .. name, title = "Terminal in " .. title, run = function(ctx) open(ctx, nil) end }
end

local function open_tab(ctx, session_id, cwd, command)
  local created, err = rex.session.new_window{
    session_id = session_id,
    focus      = true,
    layout     = rex.layout.block{ flavor = SHELL, options = { cwd = cwd, command = command } },
  }
  if err ~= nil then error(err, 0) end
  show_soon(ctx, session_id, created.window_id)
end

local function new_tab_here(ctx, command)
  local session_id, block_id = action_target(ctx)
  open_tab(ctx, session_id, block_pwd(session_id, block_id), command)
end

local SCRATCH = "scratch"

rex.action{
  name  = "claude_scratch",
  title = "Claude in Scratch",
  run   = function(ctx)
    local cwd, command = REPO .. "/staging", with_bin_path(CLAUDE_IN_SHARED_SESSION)
    for _, session in ipairs(sessions()) do
      if session.label == SCRATCH then return open_tab(ctx, session.session_id, cwd, command) end
    end
    new_session(ctx, SCRATCH, cwd, command)
  end,
}

rex.action{
  name  = "claude_here",
  title = "Claude Tab Here",
  run   = function(ctx) new_tab_here(ctx, with_bin_path(CLAUDE_IN_SHARED_SESSION)) end,
}

rex.action{
  name  = "promote_tab",
  title = "Promote Tab to Its Own Session…",
  run   = function(ctx)
    local session_id, block_id = action_target(ctx)
    local view, view_err = rex.session.view{ session_id = session_id }
    if view == nil then error(view_err, 0) end
    local current = block_id and terminal_call("title", session_id, block_id)
    local suggested = slugify(current and current.title or "")

    local typed = rex.ui.input{ title = "Name the new session", placeholder = suggested }
    if typed == nil then return end
    local label = slugify(typed)
    if label == "" then label = suggested end
    if label == "" then error("Type a name for the session", 0) end

    if #view.windows == 1 then
      local _, err = rex.call("session.set_label", { session_id = session_id, label = label })
      if err ~= nil then error(err, 0) end
      return
    end

    local created, create_err = rex.call("session.create", { label = label })
    if created == nil then error(create_err, 0) end
    local moved, move_err = rex.call("session.transfer_window", {
      session_id = session_id, window_id = view.active_window_id, to_session_id = created.session_id, focus = true,
    })
    if moved == nil then
      rex.call("session.destroy", { session_id = created.session_id })
      error(move_err, 0)
    end
    show_soon(ctx, created.session_id, view.active_window_id)
  end,
}

rex.action{
  name  = "terminal_here",
  title = "Terminal Tab Here",
  run   = function(ctx) new_tab_here(ctx, nil) end,
}

rex.action{
  name  = "terminal_home",
  title = "Terminal in ~",
  run   = function(ctx) new_session(ctx, "terminal", HOME, nil) end,
}

rex.action{
  name  = "first_pass",
  title = "First Pass on a PR…",
  run   = function(ctx)
    local prs = rex.json.decode(run{
      "gh", "pr", "list", "-R", GH_REPO,
      "--search", "review-requested:@me sort:updated-desc",
      "--json", "number,title,author", "--limit", "30",
    }) or {}
    local items = {}
    for _, pr in ipairs(prs) do
      table.insert(items, {
        id = tostring(pr.number), title = pr.title, subtitle = "#" .. pr.number,
        detail = pr.author.login, icon = "branch",
      })
    end

    local answer = rex.ui.pick{
      title       = "First pass review",
      placeholder = "Filter, or type a PR number",
      confirm     = "Open review",
      items       = items,
      allow_other = true,
    }
    if answer == nil then return end
    if type(answer) == "table" then answer = answer.text end
    local number = answer:match("^%s*#?(%d+)%s*$")
    if number == nil then error("Not a PR number: " .. answer, 0) end

    new_session(ctx, "review-" .. number, REPO .. "/review", with_bin_path{ "claude-safe", "first pass " .. number })
  end,
}

rex.action{
  name  = "pr_worktree",
  title = "Check Out My PR…",
  run   = function(ctx)
    local prs = rex.json.decode(run{
      "gh", "pr", "list", "-R", GH_REPO, "--author", "@me",
      "--json", "number,title,headRefName", "--limit", "50",
    }) or {}
    local items = {}
    for _, pr in ipairs(prs) do
      table.insert(items, {
        id = pr.number .. " " .. pr.headRefName, title = pr.title,
        subtitle = "#" .. pr.number .. "  ·  " .. pr.headRefName, icon = "branch",
      })
    end
    if #items == 0 then error("No open PRs authored by you", 0) end

    local choice = rex.ui.pick{ title = "Check out PR", placeholder = "Filter", items = items }
    if choice == nil then return end
    local number, ref = choice:match("^(%d+) (%S+)$")
    new_session(ctx, "pr-" .. number, REPO, in_repo(PR_WORKTREE, { number, ref }, with_bin_path(CLAUDE)))
  end,
}

rex.action{
  name  = "cleanup_worktree",
  title = "Delete This Worktree and Session…",
  run   = function(ctx)
    local session_id, block_id = action_target(ctx)
    local dir = block_pwd(session_id, block_id)
    if dir == nil then error("No directory for this pane", 0) end
    local root = run{ "git", "-C", dir, "rev-parse", "--show-toplevel" }:gsub("%s+$", "")
    if root:sub(1, #REPO + 1) ~= REPO .. "/" or root == REPO .. "/staging" or root == REPO .. "/review" then
      error("Not a disposable worktree: " .. root, 0)
    end

    local dirty = run{ "git", "-C", root, "status", "--porcelain" }
    local _, changes = dirty:gsub("\n", "")
    local choice = rex.ui.pick{
      title = "Delete " .. root:sub(#REPO + 2) .. "?",
      items = {
        { id = "cancel", title = "Cancel" },
        { id = "delete", title = "Delete worktree, branch, DerivedData and this session",
          subtitle = changes > 0 and (changes .. " uncommitted changes will be lost") or "No uncommitted changes" },
      },
    }
    if choice ~= "delete" then return end

    local _, err = rex.session.new_layer{
      session_id = session_id,
      bounds = { 0.2, 0.2, 0.6, 0.5 },
      focus  = true,
      layout = rex.layout.block{
        flavor  = SHELL,
        options = {
          cwd     = REPO,
          command = shell_command(
            'ntb_cleanup_session_worktree "$1" && rex api call -s "$2" session.destroy "{}" || { echo; read -r -p "Cleanup failed. Press Return to close."; }',
            { root, session_id }),
        },
      },
    }
    if err ~= nil then error(err, 0) end
  end,
}

local CLAUDE_STATES = {
  blocked = { sesh = "waiting", priority = 2 },
  error   = { sesh = "interrupted", priority = 3 },
  done    = { sesh = "done", priority = 4 },
  idle    = {},
  working = { sesh = "running", priority = 1 },
}

local function claude_record(session_id, block_id)
  local status = terminal_call("program_status", session_id, block_id)
  for _, record in ipairs(status and status.records or {}) do
    if record.effective_app == "claude-code" and CLAUDE_STATES[record.state] ~= nil then
      return record
    end
  end
end

local function start_review(session_id, block_id, dir)
  local started, err = rex.exec.start({ HOME .. "/bin/review-to-agent", dir }, {
    env = {
      PATH                = TOOL_PATH,
      REX_ORIGIN_BLOCK    = block_id,
      REX_ORIGIN_IS_AGENT = claude_record(session_id, block_id) and "1" or "0",
    },
    detach = true,
  })
  if started == nil then error(err, 0) end
end

local CHANGE_COUNTS = [[
for repo in "$@"; do
  (
    case "$repo" in "$0"/*) untracked=-uno ;; *) untracked= ;; esac
    printf '%s\t%s\n' "$(git -C "$repo" status --porcelain $untracked 2>/dev/null | wc -l | tr -d ' ')" "$repo"
  ) &
done
wait
]]

local function pick_repo(title)
  local repos, seen = {}, {}
  local function add(path)
    if path ~= nil and path ~= "" and not seen[path] then seen[path] = true; table.insert(repos, path) end
  end
  for _, item in ipairs(worktree_items{}) do add(item.id) end
  add(HOME .. "/.dotfiles")
  add(HOME .. "/skills")
  local tracked = rex.exec{ "sh", "-c", 'cat "$HOME"/.cache/claude-repo/* 2>/dev/null' }
  for path in tracked.stdout:gmatch("[^\n]+") do add(path) end

  local argv = { "sh", "-c", CHANGE_COUNTS, REPO }
  for _, repo in ipairs(repos) do table.insert(argv, repo) end
  local counted = {}
  for count, path in run(argv):gmatch("(%d+)\t([^\n]+)") do
    table.insert(counted, { count = tonumber(count), path = path })
  end
  table.sort(counted, function(x, y)
    if x.count ~= y.count then return x.count > y.count end
    return x.path < y.path
  end)

  local items = {}
  for _, repo in ipairs(counted) do
    table.insert(items, {
      id = repo.path, title = repo.path:match("[^/]+$"), subtitle = repo.path:gsub("^" .. HOME, "~"),
      detail = repo.count == 0 and "clean" or repo.count .. " changed", icon = "folder",
    })
  end
  return rex.ui.pick{ title = title, placeholder = "Filter", items = items }
end

rex.action{
  name  = "review_changes",
  title = "Review Changes in Plannotator",
  run   = function(ctx)
    local session_id, block_id = action_target(ctx)
    local dir = git_dir(session_id, block_id)
    if dir == nil then error("No directory for this pane", 0) end
    start_review(session_id, block_id, dir)
  end,
}

rex.action{
  name  = "review_changes_in",
  title = "Review Changes in a Repo…",
  run   = function(ctx)
    local session_id, block_id = action_target(ctx)
    local dir = pick_repo("Review changes in")
    if dir ~= nil then start_review(session_id, block_id, dir) end
  end,
}

rex.action{
  name  = "xcode",
  title = "Open Worktree in Xcode",
  run   = function(ctx)
    local session_id, block_id = action_target(ctx)
    local dir = block_pwd(session_id, block_id)
    if dir == nil then error("No directory for this pane", 0) end
    rex.exec{ "sh", "-c", '"$0" "$1" >/dev/null 2>&1 &', HOME .. "/bin/open-session-xcode", dir }
  end,
}

local LAZYGIT = { "env", "XDG_CONFIG_HOME=" .. HOME .. "/.config", "lazygit" }

rex.action{
  name  = "lazygit",
  title = "Lazygit",
  run   = function(ctx) open_float(ctx, LAZYGIT, git_dir) end,
}

rex.action{
  name  = "lazygit_in",
  title = "Lazygit in a Repo…",
  run   = function(ctx)
    local dir = pick_repo("Lazygit in")
    if dir ~= nil then open_float(ctx, LAZYGIT, function() return dir end) end
  end,
}

rex.action{
  name  = "claude_resume",
  title = "Resume Claude Conversation…",
  run   = function(ctx)
    local rows = run({ HOME .. "/bin/claude-resume-pick", "rows" }, 30):gsub("\27%[[%d;]*m", "")
    local items = {}
    for line in rows:gmatch("[^\n]+") do
      local age, where, branch, name, id, cwd = line:match("^%s*(.-)\t(.-)\t(.-)\t(.-)\t(.-)\t(.-)$")
      if id then
        table.insert(items, {
          id = id .. "\t" .. cwd, title = name, detail = age, icon = "clock",
          subtitle = where:gsub("^~/Developer/notability/", "") .. (branch ~= "" and ("  ·  " .. branch) or ""),
        })
      end
    end
    if #items == 0 then error("No closed Claude conversations", 0) end

    local choice = rex.ui.pick{ title = "Resume conversation", placeholder = "Filter", confirm = "Resume", items = items }
    if choice == nil then return end
    local id, cwd = choice:match("^(.-)\t(.*)$")
    new_session(ctx, cwd:match("[^/]+$"), cwd, with_bin_path{ "claude-safe", "--resume", id })
  end,
}

rex.action{
  name  = "agents",
  title = "Agent Dashboard",
  run   = function(ctx) open_float(ctx, { "env", "AGENTS_CLIENT=" .. (ctx.client_id or ""), "rex-agents" }) end,
}

local function split_beside(ctx, options)
  local session_id, block_id = action_target(ctx)
  options.cwd = options.cwd or block_pwd(session_id, block_id)
  local _, err = rex.session.new_split{
    session_id = session_id,
    anchor_id = block_id,
    direction = "horizontal",
    side      = "after",
    focus     = true,
    layout    = rex.layout.block{ flavor = SHELL, options = options },
  }
  if err ~= nil then error(err, 0) end
end

rex.action{
  name  = "claude_split",
  title = "Split with Claude Code",
  run   = function(ctx) split_beside(ctx, { command = with_bin_path(CLAUDE) }) end,
}

local PR_TABLES = HOME .. "/.claude/pr-tables/" .. GH_REPO:gsub("/", "-")
local PR_FEEDBACK_QUERY = [[query { viewer { login } search(query: "repo:]] .. GH_REPO .. [[ is:pr is:open author:@me", type: ISSUE, first: 50) {
  nodes { ... on PullRequest { number title reviews(first: 100) { nodes { author { login } } } } } } }]]
local PR_FEEDBACK_JQ = [=[.data.viewer.login as $me | [.data.search.nodes[]
  | {number, title, reviewers: ([.reviews.nodes[].author.login] | unique | map(select(. != $me)))}
  | select(.reviewers | length > 0)]]=]

rex.action{
  name  = "pr_table",
  title = "PR Comment Tables…",
  run   = function(ctx)
    local prs = rex.json.decode(run{ "gh", "api", "graphql", "-f", "query=" .. PR_FEEDBACK_QUERY, "--jq", PR_FEEDBACK_JQ })
    local items = {}
    for _, pr in ipairs(prs or {}) do
      table.insert(items, {
        id = "new " .. pr.number, title = pr.title, subtitle = "Generate table for #" .. pr.number,
        detail = table.concat(pr.reviewers, ", "), icon = "branch",
      })
    end
    local listed = rex.exec{ "sh", "-c", 'ls -t "$0"/*.html 2>/dev/null', PR_TABLES }
    for path in listed.stdout:gmatch("[^\n]+") do
      local number = path:match("(%d+)%.html$")
      table.insert(items, { id = "open " .. path, title = "#" .. number, subtitle = "Open existing table", icon = "folder" })
    end
    if #items == 0 then error("No PRs with feedback and no saved tables", 0) end

    local choice = rex.ui.pick{
      title       = "PR comment tables",
      placeholder = "Filter, or type a PR number to generate",
      items       = items,
      allow_other = true,
    }
    if choice == nil then return end
    if type(choice) == "table" then choice = choice.text end
    local kind, arg = choice:match("^(%a+) (.+)$")
    if kind == "open" then
      split_beside(ctx, { command = { "terminal-browser", "open", arg } })
      return
    end
    local number = kind == "new" and arg or choice:match("^%s*#?(%d+)%s*$")
    if number == nil then error("Not a PR number: " .. choice, 0) end
    split_beside(ctx, { cwd = REPO .. "/staging", command = with_bin_path{ "claude-safe", "pr table for " .. number } })
  end,
}

local function placed_blocks(session_id)
  local placed = {}
  rex.call("session.attach", { session_id = session_id })
  local blocks = rex.session.list_blocks{ session_id = session_id }
  for _, block in ipairs(blocks and blocks.blocks or {}) do
    if block.placement == "placed" then table.insert(placed, block) end
  end
  return placed
end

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

local STATUS_LABELS = { working = "working", blocked = "waiting on you", error = "error", done = "done", idle = "idle" }

local function session_item(session)
  local status
  for _, block in ipairs(placed_blocks(session.session_id)) do
    local record = claude_record(session.session_id, block.block_id)
    if record then status = record.state end
  end
  local block_id = focused_block(session.session_id)
  local dir = block_id and block_pwd(session.session_id, block_id) or ""
  return {
    id       = session.session_id,
    title    = session.label,
    subtitle = (dir:gsub("^" .. HOME:gsub("%p", "%%%0"), "~")),
    detail   = status and ("Claude " .. STATUS_LABELS[status]) or "",
    icon     = status and "terminal" or "folder",
  }
end

rex.action{
  name  = "close_sessions",
  title = "Close Sessions…",
  run   = function(ctx)
    local current = attached_session(ctx)
    while true do
      local items, this = {}, nil
      for _, session in ipairs(sessions()) do
        if session.session_id == current then
          this = session_item(session)
          this.title = this.title .. "  (this session)"
        else
          table.insert(items, session_item(session))
        end
      end
      if this then table.insert(items, this) end
      if #items == 0 then return end

      local session_id = rex.ui.pick{
        title = "Close session", placeholder = "Filter  ·  ↩ closes  ·  esc done", confirm = "Close", items = items,
      }
      if session_id == nil then return end
      if session_id == current then
        local confirm = rex.ui.pick{
          title = "Close this session?",
          items = { { id = "cancel", title = "Cancel" }, { id = "close", title = "Close this session" } },
        }
        if confirm ~= "close" then return end
        rex.call("session.destroy", { session_id = session_id, undoable = true })
        return
      end
      rex.call("session.destroy", { session_id = session_id, undoable = true })
    end
  end,
}

rex.mode("new", { exclusive = true })
rex.bind("cmd+n", "client.mode.enter", { name = "new", once = true })
rex.mode("terminal", { exclusive = true })
rex.bind("shift+cmd+n", "client.mode.enter", { name = "terminal", once = true })
rex.mode("git", { exclusive = true })
rex.bind("shift+cmd+g", "client.mode.enter", { name = "git", once = true })

local SHORTCUTS = {
  { "New Claude: ⌘N, then", {
    { "new/enter", "claude_scratch", "Claude in scratch" },
    { "new/t", "claude_here", "Related Claude tab here" },
    { "new/s", "promote_tab", "Promote this tab to its own session…" },
    { "new/h", "claude_staging", "Claude in staging" },
    { "new/j", "claude_review", "Claude in review" },
    { "new/k", "claude_existing_worktree", "Claude in an existing worktree…" },
    { "new/l", "claude_worktree", "Claude in a new worktree…" },
    { "new/d", "claude_directory", "Claude in a directory…" },
    { "new/f", "first_pass", "First pass on a PR…" },
    { "new/p", "pr_worktree", "Check out my PR in a worktree…" },
  } },
  { "New terminal: ⇧⌘N, then", {
    { "terminal/enter", "terminal_here", "Terminal tab here" },
    { "terminal/h", "terminal_staging", "Terminal in staging" },
    { "terminal/j", "terminal_review", "Terminal in review" },
    { "terminal/k", "terminal_existing_worktree", "Terminal in an existing worktree…" },
    { "terminal/l", "terminal_worktree", "Terminal in a new worktree…" },
    { "terminal/d", "terminal_directory", "Terminal in a directory…" },
    { "terminal/g", "terminal_home", "Terminal in ~" },
  } },
  { "Git changes: ⇧⌘G, then", {
    { "git/enter", "review_changes", "Review here in Plannotator" },
    { "git/r", "review_changes_in", "Review in a repo…" },
    { "git/g", "lazygit", "Lazygit here" },
    { "git/l", "lazygit_in", "Lazygit in a repo…" },
  } },
  { "In a session", {
    { "cmd+t", "client.tab.new", "Terminal tab here", builtin = true },
    { "shift+cmd+e", "claude_split", "Claude split beside this pane" },
    { "shift+cmd+o", "claude_resume", "Resume a Claude conversation" },
    { "cmd+g", "lazygit", "Lazygit here" },
    { "shift+cmd+t", "pr_table", "PR comment tables (open or generate)" },
  } },
  { "Move around", {
    { "cmd+j", "agents", "Agent dashboard" },
    { "cmd+k", "session.switch", "Change session", builtin = true },
    { "cmd+p", "pane.go_to", "Go to anything", builtin = true },
    { "shift+cmd+k", "pane.go_to", "Go to anything (sesh muscle memory)" },
    { "shift+cmd+w", "close_sessions", "Close sessions (pick several)" },
    { "ctrl+cmd+t", "session.undo_close", "Undo close" },
    { "ctrl+cmd+g", "pane.go_to_directory", "Go to directory" },
    { "ctrl+cmd+h", "pane.focus.left", "Focus pane left" },
    { "ctrl+cmd+j", "pane.focus.down", "Focus pane down" },
    { "ctrl+cmd+k", "pane.focus.up", "Focus pane up" },
    { "ctrl+cmd+l", "pane.focus.right", "Focus pane right" },
    { "cmd+.", "client.sidebar.activity.toggle", "Agent activity", builtin = true },
    { "shift+cmd+p", "client.palette.toggle", "Command palette", builtin = true },
  } },
  { "Palette only", {
    { nil, "xcode", "Open worktree in Xcode" },
    { nil, "cleanup_worktree", "Delete this worktree and session…" },
  } },
}

local KEY_SYMBOLS = { ctrl = "⌃", alt = "⌥", shift = "⇧", cmd = "⌘", enter = "↩", ["/"] = "?" }

local MODE_KEYS = { new = "⌘N", terminal = "⇧⌘N", git = "⇧⌘G" }

local function key_label(key)
  if key == nil then return "" end
  local mode, rest = key:match("^(%w+)/(.+)$")
  if mode ~= nil then return MODE_KEYS[mode] .. " " .. (KEY_SYMBOLS[rest] or rest:upper()) end
  local parts = {}
  for part in key:gmatch("[^+]+") do table.insert(parts, part) end
  local label = ""
  for _, modifier in ipairs{ "ctrl", "alt", "shift", "cmd" } do
    for _, part in ipairs(parts) do
      if part == modifier then label = label .. KEY_SYMBOLS[modifier] end
    end
  end
  local last = parts[#parts]
  return label .. (KEY_SYMBOLS[last] or last:upper())
end

-- Rex's mode hint lists the most recently bound key first, so bind in reverse.
for _, group in ipairs(SHORTCUTS) do
  for i = #group[2], 1, -1 do
    local shortcut = group[2][i]
    if shortcut[1] and not shortcut.builtin then rex.bind(shortcut[1], shortcut[2]) end
  end
end

rex.action{
  name  = "cheat_sheet",
  title = "Shortcut Cheat Sheet",
  run   = function()
    local items, actions = {}, {}
    for _, group in ipairs(SHORTCUTS) do
      for _, shortcut in ipairs(group[2]) do
        local id = tostring(#items + 1)
        actions[id] = shortcut[2]
        table.insert(items, { id = id, title = shortcut[3], subtitle = group[1], detail = key_label(shortcut[1]) })
      end
    end
    local choice = rex.ui.pick{ title = "Shortcuts", placeholder = "Filter", confirm = "Run", items = items }
    if choice ~= nil then rex.client.queue(actions[choice]) end
  end,
}
rex.bind("shift+cmd+/", "cheat_sheet")
