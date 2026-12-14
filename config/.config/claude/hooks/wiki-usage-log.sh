#!/bin/bash
# Appends notability session starts and wiki (docs/*.md) reads to ~/.claude/wiki-usage.jsonl.

input=$(cat)
log="$HOME/.claude/wiki-usage.jsonl"

event=$(jq -r '.hook_event_name' <<<"$input")
pages=$(jq -c '
  [ (.tool_input // {} | tostring | scan("docs/[A-Za-z0-9_./-]+\\.md")),
    (if (.tool_name == "Grep" or .tool_name == "Glob")
        and ((.tool_input.path // "") | test("(^|/)docs/?$"))
     then "(search)" else empty end)
  ] | unique' <<<"$input")

[ "$event" = "PostToolUse" ] && [ "$pages" = "[]" ] && exit 0

cwd=$(jq -r '.cwd' <<<"$input")
root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || exit 0
[ -f "$root/docs/wiki.md" ] || exit 0
branch=$(git -C "$root" branch --show-current 2>/dev/null)

jq -c \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg worktree "$(basename "$root")" \
  --arg branch "$branch" \
  --argjson pages "$pages" \
  '{ts: $ts, event: .hook_event_name, session: .session_id, worktree: $worktree, branch: $branch,
    source: .source, tool: .tool_name, agent: .agent_type, pages: $pages}
   | with_entries(select(.value != null and .value != []))' <<<"$input" >> "$log"
