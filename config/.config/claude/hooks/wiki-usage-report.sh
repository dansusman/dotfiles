#!/bin/bash
# Summarizes ~/.claude/wiki-usage.jsonl. Optional arg: only entries on or after this date (YYYY-MM-DD).

log="$HOME/.claude/wiki-usage.jsonl"
since="${1:-0000}"

jq -rs --arg since "$since" '
  map(select(.ts >= $since)) as $all
  | ($all | map(select(.event == "SessionStart" and .source == "startup")) | map(.session) | unique) as $sessions
  | ($all | map(select(.event == "PostToolUse"))) as $reads
  | ($reads | map(.session) | unique) as $readers
  | "Sessions started: \($sessions | length)",
    "Sessions that touched the wiki: \($readers | length)" +
      (if ($sessions | length) > 0 then " (\(($readers | length) * 100 / ($sessions | length) | floor)%)" else "" end),
    "Read by subagents: \($reads | map(select(.agent)) | length) of \($reads | length) tool calls",
    "",
    "Top pages:",
    ($reads | map(.pages[]) | group_by(.) | map({page: .[0], n: length}) | sort_by(-.n) | .[:15][]
      | "  \(.n)\t\(.page)"),
    "",
    "By worktree (sessions touching wiki / started):",
    ($all | group_by(.worktree)[]
      | "  \(map(select(.event == "PostToolUse")) | map(.session) | unique | length)/\(map(select(.event == "SessionStart" and .source == "startup")) | length)\t\(.[0].worktree)")
' "$log"
