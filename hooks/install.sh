#!/usr/bin/env bash
set -euo pipefail

# Standalone hook installer for Claude Code, Codex CLI, Grok CLI, and Antigravity.
# zydock.app also installs these automatically on launch via HookInstaller.swift.

DAEMON_BASE="http://localhost:6767/events"

if ! command -v jq &>/dev/null; then
  echo "error: jq is required but not installed. Run: brew install jq"
  exit 1
fi

install_grouped_http() {
  local file="$1"
  local url="$2"
  local label="$3"
  local events_json="$4"

  mkdir -p "$(dirname "$file")"
  if [ -f "$file" ]; then
    cp "$file" "${file}.bak"
  else
    echo '{}' > "$file"
  fi

  local updated
  updated=$(jq --arg url "$url" --argjson events "$events_json" '
    .hooks = (.hooks // {}) |
    reduce $events[] as $ev (.;
      .hooks[$ev.name] = (
        [(.hooks[$ev.name] // [])[] | select(((.hooks // []) | any(.url? // "" | startswith("http://localhost:6767/events"))) | not)]
        + [if $ev.matcher then {matcher: $ev.matcher, hooks: [{type: "http", url: $url, timeout: 5}]} else {hooks: [{type: "http", url: $url, timeout: 5}]} end]
      )
    )
  ' "$file")

  echo "$updated" > "$file"
  echo "installed $label hooks -> $file"
}

# 1. Claude Code
if [ -f "$HOME/.claude/settings.json" ]; then
  install_grouped_http "$HOME/.claude/settings.json" "$DAEMON_BASE/claude" "Claude Code" '[
    {"name":"SessionStart"},{"name":"SessionEnd"},{"name":"UserPromptSubmit"},
    {"name":"PreToolUse"},{"name":"PostToolUse"},{"name":"PostToolUseFailure"},
    {"name":"PermissionDenied"},{"name":"Stop"},
    {"name":"Notification","matcher":"permission_prompt"}
  ]'
fi

# 2. Codex CLI (uses command hook via zydockd emit codex)
if [ -d "$HOME/.codex" ]; then
  ZYDOCKD_BIN="/Applications/zydock.app/Contents/MacOS/zydockd"
  if [ ! -x "$ZYDOCKD_BIN" ] && [ -x "$(dirname "$0")/../daemon/zydockd" ]; then
    ZYDOCKD_BIN="$(cd "$(dirname "$0")/../daemon" && pwd)/zydockd"
  fi
  if [ -x "$ZYDOCKD_BIN" ]; then
    CODEX_HOOKS="$HOME/.codex/hooks.json"
    [ -f "$CODEX_HOOKS" ] && cp "$CODEX_HOOKS" "${CODEX_HOOKS}.bak" || echo '{}' > "$CODEX_HOOKS"
    CMD="'$ZYDOCKD_BIN' emit codex"
    jq --arg cmd "$CMD" '
      .hooks = (.hooks // {}) |
      reduce ["SessionStart","SessionEnd","UserPromptSubmit","PreToolUse","PostToolUse","PermissionRequest","Stop"][] as $ev (.;
        .hooks[$ev] = (
          [(.hooks[$ev] // [])[] | select(((.hooks // []) | any((.url? // "" | startswith("http://localhost:6767/events")) or (.command? // "" | contains("zydockd") and contains(" emit ")))) | not)]
          + [{hooks: [{type: "command", command: $cmd, timeout: 5}]}]
        )
      )
    ' "$CODEX_HOOKS" > "${CODEX_HOOKS}.tmp" && mv "${CODEX_HOOKS}.tmp" "$CODEX_HOOKS"
    echo "installed Codex CLI hooks -> $CODEX_HOOKS"
    echo "note: ensure [features] hooks = true in ~/.codex/config.toml and run /hooks in Codex to trust."
  fi
fi

# 3. Grok CLI
if [ -d "$HOME/.grok" ]; then
  install_grouped_http "$HOME/.grok/hooks/zydock.json" "$DAEMON_BASE/grok" "Grok CLI" '[
    {"name":"SessionStart"},{"name":"SessionEnd"},{"name":"UserPromptSubmit"},
    {"name":"PreToolUse"},{"name":"PostToolUse"},{"name":"PostToolUseFailure"},
    {"name":"PermissionDenied"},{"name":"Stop"},{"name":"StopFailure"},
    {"name":"Notification","matcher":"permission_prompt"}
  ]'
fi

# 4. Antigravity
if [ -d "$HOME/.gemini" ]; then
  ZYDOCKD_BIN="/Applications/zydock.app/Contents/MacOS/zydockd"
  if [ ! -x "$ZYDOCKD_BIN" ] && [ -x "$(dirname "$0")/../daemon/zydockd" ]; then
    ZYDOCKD_BIN="$(cd "$(dirname "$0")/../daemon" && pwd)/zydockd"
  fi
  if [ -x "$ZYDOCKD_BIN" ]; then
    AGY_HOOKS="$HOME/.gemini/config/hooks.json"
    mkdir -p "$(dirname "$AGY_HOOKS")"
    [ -f "$AGY_HOOKS" ] && cp "$AGY_HOOKS" "${AGY_HOOKS}.bak" || echo '{}' > "$AGY_HOOKS"
    CMD="'$ZYDOCKD_BIN' emit antigravity"
    jq --arg cmd "$CMD" '.zydock = {
      SessionStart: [{type: "command", command: $cmd, timeout: 5}],
      PreInvocation: [{type: "command", command: $cmd, timeout: 5}],
      PostInvocation: [{type: "command", command: $cmd, timeout: 5}],
      Stop: [{type: "command", command: $cmd, timeout: 5}],
      PostToolUse: [{matcher: "*", hooks: [{type: "command", command: $cmd, timeout: 5}]}]
    }' "$AGY_HOOKS" > "${AGY_HOOKS}.tmp" && mv "${AGY_HOOKS}.tmp" "$AGY_HOOKS"
    echo "installed Antigravity hooks -> $AGY_HOOKS"
  else
    echo "skipping Antigravity hooks (zydockd binary not found; launch zydock.app to auto-install)"
  fi
fi
