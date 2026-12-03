#!/bin/bash
# usage-guard.sh claude|codex: stop the agent once its own plan limit is used up, so it
# doesn't keep running on paid extra usage (Claude) or credits (Codex). The owner starts it
# again after the reset, or with USAGE_GUARD=off to push through on paid usage.
# Claude Code: PreToolUse hook. Codex: PostToolUse and UserPromptSubmit hooks.
AGENT="$1"
[ "$USAGE_GUARD" = off ] && exit 0
cat >/dev/null # the hook payload isn't needed
DIR="${USAGE_GUARD_CACHE:-$HOME/.claude/cache}" F="$DIR/usage-guard-$1"
NOW=$(date +%s) AT=0 OVER=""
[ -r "$F" ] && read -r AT OVER < "$F"

# Limits are account-wide: one fetch a minute, shared by every session and helper.
if (( NOW - AT > 60 )); then
  mkdir -p "$DIR"
  printf '%s %s\n' "$NOW" "$OVER" > "$F" # claim the refresh so parallel calls don't all fetch
  if [ "$AGENT" = claude ]; then
    TOKEN="$(security find-generic-password -s 'Claude Code-credentials' -w 2>/dev/null | jq -r '.claudeAiOauth.accessToken // empty')"
    JSON="$(curl -sf -m 5 https://api.anthropic.com/api/oauth/usage \
      -H "Authorization: Bearer ${TOKEN}" -H 'anthropic-beta: oauth-2025-04-20')"
    FILTER='[.limits[]? | select((.kind == "session" or .kind == "weekly_all") and .percent >= 100)
             | if .kind == "session" then "5-hour" else "weekly" end] | join("+")'
  else
    CX="$(jq -r '[.tokens.access_token // "", .tokens.account_id // ""] | join(" ")' "$HOME/.codex/auth.json" 2>/dev/null)"
    JSON="$(curl -sf -m 5 https://chatgpt.com/backend-api/wham/usage \
      -H "Authorization: Bearer ${CX% *}" -H "ChatGPT-Account-Id: ${CX#* }" -H 'User-Agent: codex-cli')"
    FILTER='if .rate_limit.limit_reached or (.rate_limit.primary_window.used_percent // 0) >= 100
            then "weekly" else "" end'
  fi
  # A failed fetch keeps the last answer (fails open when there is none).
  if [ -n "$JSON" ]; then
    OVER="$(jq -r "$FILTER" <<<"$JSON" 2>/dev/null)"
    printf '%s %s\n' "$NOW" "$OVER" > "$F"
  fi
fi

[ -z "$OVER" ] && exit 0
if [ "$AGENT" = codex ]; then
  # Codex only hands a mid-run stop to the model as feedback, so interrupt the codex process (Ctrl-C)
  P=$PPID
  while [ "${P:-1}" -gt 1 ] && [[ "$(ps -o comm= -p "$P")" != *codex* ]]; do P=$(ps -o ppid= -p "$P" | tr -d ' '); done
  [ "${P:-1}" -gt 1 ] && kill -INT "$P"
fi
jq -n --arg r "Usage guard: the $AGENT $OVER limit is used up, so this run is paused instead of going on paid usage. Start it again after the reset, or run with USAGE_GUARD=off." \
  --arg a "$AGENT" '{continue: false, stopReason: $r}
    # Claude also refuses the tool call in hand (it could start a Codex job); Codex rejects this field
    + if $a == "claude" then {hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}} else {} end'
