#!/bin/sh
# Fake collector for testing the app without Claude Code or Codex running.
# Sends the same envelopes the real `ttc` script sends.
#
#   scripts/mock-feed.sh demo     4 sources: Claude local (working), Codex local (sweep),
#                                 Codex on "devbox" (needs input, weekly 92%),
#                                 Claude in Docker (5h window already reset)
#   scripts/mock-feed.sh many     8 extra sources, enough to make the Overview scroll
#   scripts/mock-feed.sh idle     marks every mock session idle (Stop)
#   scripts/mock-feed.sh grow     raises Claude local's context 40% → 95% over ~12 s
#   scripts/mock-feed.sh end      ends every mock session (SessionEnd)
#   scripts/mock-feed.sh state    prints what the app would show (GET /v1/state)
#
# These go through the real collector (collectors/ttc), as Claude Code / Codex hooks would.
# AGENT is claude (session mock-c1) or codex (session mock-x1), both local; run `demo` first.
#   scripts/mock-feed.sh tool AGENT TOOL [ARG]   a tool starts (enhanced display), e.g.
#                                 tool claude Bash "npm test"   tool codex apply_patch src/lib.rs
#                                 tool claude Edit Sources/App.swift   tool claude WebFetch https://x.dev/a
#                                 tool codex mcp__github__search_issues
#   scripts/mock-feed.sh done AGENT              the tool finished (PostToolUse)
#   scripts/mock-feed.sh tasks AGENT DONE TOTAL  task list (Claude TodoWrite / Codex update_plan)
#   scripts/mock-feed.sh agents AGENT N          N subagents start; `agents AGENT 0` stops them
#   scripts/mock-feed.sh compact AGENT [end]     compaction starts (or ends)
#   scripts/mock-feed.sh prompt|stop AGENT       a turn starts / ends
#   scripts/mock-feed.sh ask [bash|long|edit|plan|codex] [TIMEOUT]
#                                 a permission ask; waits like the hook does and prints what
#                                 the agent would receive (nothing = ask in the terminal)
#   scripts/mock-feed.sh answer allow|deny|terminal   answers it (app started with TTC_DEBUG=1)
#   scripts/mock-feed.sh story [AGENT]           a whole turn over ~30 s: tasks, tools,
#                                 subagents, compaction, an ask (answer it), then idle
#
# TTC_URL (default http://127.0.0.1:47800) and TTC_TOKEN work as in collectors/ttc.

URL=${TTC_URL:-http://127.0.0.1:47800}
HOST=$(hostname -s | tr -cd 'A-Za-z0-9._-')
NOW=$(date +%s)

post() {
  if [ -n "${TTC_TOKEN:-}" ]; then
    curl -s -o /dev/null -w '%{http_code}\n' -H "X-TTC-Token: $TTC_TOKEN" --data-binary "$1" "$URL/v1/report"
  else
    curl -s -o /dev/null -w '%{http_code}\n' --data-binary "$1" "$URL/v1/report"
  fi
}

# env KIND AGENT ORIGIN SESSION HARNESS PAYLOAD
env_() {
  printf '{"v":1,"kind":"%s","agent":"%s","origin":"%s","ts":%s,"collector":"mock","session":"%s","harness":%s,"payload":%s}' \
    "$1" "$2" "$3" "$NOW" "$4" "$5" "$6"
}

claude_report() { # ORIGIN SESSION HARNESS CTX FIVE FIVE_RESET WEEK WEEK_RESET CWD
  env_ report claude "$1" "" "$3" "$(printf '{"session_id":"%s","cwd":"%s","model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},"context_window":{"used_percentage":%s,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"used_percentage":%s,"resets_at":%s}}}' \
    "$2" "$9" "$4" "$5" "$6" "$7" "$8")"
}

codex_report() { # ORIGIN SESSION HARNESS TOKENS PRIMARY P_RESET SECONDARY S_RESET
  env_ report codex "$1" "$2" "$3" "$(printf '{"timestamp":"2026-11-29T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":%s},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":%s,"window_minutes":300,"resets_at":%s},"secondary":{"used_percent":%s,"window_minutes":10080,"resets_at":%s},"plan_type":"plus"}}}' \
    "$4" "$5" "$6" "$7" "$8")"
}

status() { # AGENT ORIGIN SESSION HARNESS EVENT CWD [PERMISSION_MODE]
  env_ status "$1" "$2" "$3" "$4" "$(printf '{"hook_event_name":"%s","session_id":"%s","cwd":"%s","permission_mode":"%s"}' "$5" "$3" "$6" "${7:-default}")"
}

H_CLAUDE='{"entrypoint":"cli","term":"Apple_Terminal","container":false,"ssh":false}'
H_CLAUDE_DOCKER='{"entrypoint":"cli","term":"","container":true,"ssh":false}'
H_CODEX='{"originator":"codex_cli_rs","source":"cli","term":"iTerm.app","container":false,"ssh":false}'
H_CODEX_SSH='{"originator":"codex_cli_rs","source":"cli","term":"","container":false,"ssh":true}'

TTC="$(cd "$(dirname "$0")/.." && pwd)/collectors/ttc"

# hook AGENT EXTRA_JSON_FIELDS — one hook event through the real collector (enhanced).
hook() {
  agent=$1
  if [ "$agent" = codex ]; then sid=mock-x1 cwd=/Users/me/api; else sid=mock-c1 cwd=/Users/me/my-proj; fi
  printf '{"session_id":"%s","cwd":"%s","model":"mock","permission_mode":"default",%s}' "$sid" "$cwd" "$2" |
    TTC_URL=$URL TTC_ORIGIN=$HOST sh "$TTC" hook --agent "$agent" --enhanced
  sleep 0.2   # ttc sends in the background; keep events in order
}

ev() { hook "$1" "\"hook_event_name\":\"$2\"${3:+,$3}"; }

tool_input() { # TOOL ARG
  case "$1" in
    Bash) printf '{"command":"%s"}' "${2:-make test}" ;;
    apply_patch) printf '{"command":"*** Begin Patch\\n*** Update File: %s\\n@@\\n-a\\n+b\\n*** End Patch"}' "${2:-src/lib.rs}" ;;
    Read|Edit|Write|MultiEdit) printf '{"file_path":"/Users/me/my-proj/%s"}' "${2:-README.md}" ;;
    Grep|Glob) printf '{"pattern":"%s"}' "${2:-TODO}" ;;
    WebFetch) printf '{"url":"%s"}' "${2:-https://example.com/docs}" ;;
    Task|Agent) printf '{"subagent_type":"%s","prompt":"secret"}' "${2:-Explore}" ;;
    spawn_agent) printf '{"agent_type":"%s","message":"secret"}' "${2:-explorer}" ;;
    *) printf '{}' ;;
  esac
}

tasks_json() { # AGENT DONE TOTAL
  i=1 items=""
  while [ "$i" -le "$3" ]; do
    if [ "$i" -le "$2" ]; then st=completed; elif [ "$i" -eq $(($2 + 1)) ]; then st=in_progress; else st=pending; fi
    if [ "$1" = codex ]; then item=$(printf '{"step":"Step %s","status":"%s"}' "$i" "$st")
    else item=$(printf '{"content":"Step %s","status":"%s","activeForm":"Doing step %s"}' "$i" "$st" "$i"); fi
    items="$items${items:+,}$item"
    i=$((i + 1))
  done
  if [ "$1" = codex ]; then printf '"tool_name":"update_plan","tool_input":{"plan":[%s]}' "$items"
  else printf '"tool_name":"TodoWrite","tool_input":{"todos":[%s]}' "$items"; fi
}

ask() { # KIND TIMEOUT
  case "$1" in
    codex) agent=codex sid=mock-x1 cwd=/Users/me/api body='"tool_name":"Bash","tool_input":{"command":"rm -rf build && make release"}' ;;
    long) agent=claude sid=mock-c1 cwd=/Users/me/my-proj body='"tool_name":"Bash","tool_input":{"command":"docker run --rm -it -v /Users/me/my-proj:/work -w /work -e NODE_ENV=production -e API_BASE=https://api.example.com/v2 node:22-bookworm sh -c \"npm ci && npm run build && npm test -- --runInBand --coverage\"","description":"Build in Docker"}' ;;
    edit) agent=claude sid=mock-c1 cwd=/Users/me/my-proj body='"tool_name":"Edit","tool_input":{"file_path":"/Users/me/my-proj/Sources/App.swift","old_string":"a","new_string":"b"}' ;;
    plan) agent=claude sid=mock-c1 cwd=/Users/me/my-proj body='"tool_name":"ExitPlanMode","tool_input":{"plan":"Add OAuth login\n1. Add the provider\n2. Store tokens in the Keychain"}' ;;
    *) agent=claude sid=mock-c1 cwd=/Users/me/my-proj body='"tool_name":"Bash","tool_input":{"command":"git push --force origin main","description":"Push"}' ;;
  esac
  printf '{"session_id":"%s","hook_event_name":"PermissionRequest","cwd":"%s","permission_mode":"default",%s}' "$sid" "$cwd" "$body" |
    TTC_URL=$URL TTC_ORIGIN=$HOST TTC_ASK_TIMEOUT=${2:-20} sh "$TTC" ask --agent "$agent"
}

AGENT_ARG=${2:-claude}
case "${1:-demo}" in
  tool) [ -n "${3:-}" ] || { echo "usage: tool AGENT TOOL [ARG]" >&2; exit 1; }
    ev "$AGENT_ARG" PreToolUse "\"tool_name\":\"$3\",\"tool_input\":$(tool_input "$3" "${4:-}")" ;;
  done) ev "$AGENT_ARG" PostToolUse '"tool_name":"Bash"' ;;
  tasks) ev "$AGENT_ARG" PreToolUse "$(tasks_json "$AGENT_ARG" "${3:-1}" "${4:-4}")" ;;
  agents)
    n=${3:-2} i=1
    if [ "$n" -eq 0 ]; then
      for i in 1 2 3 4 5 6; do ev "$AGENT_ARG" SubagentStop "\"agent_id\":\"mock-a$i\",\"agent_type\":\"explorer\""; done
    else
      while [ "$i" -le "$n" ]; do ev "$AGENT_ARG" SubagentStart "\"agent_id\":\"mock-a$i\",\"agent_type\":\"explorer\""; i=$((i + 1)); done
    fi ;;
  compact) if [ "${3:-}" = end ]; then ev "$AGENT_ARG" PostCompact '"trigger":"auto"'; else ev "$AGENT_ARG" PreCompact '"trigger":"auto"'; fi ;;
  prompt) ev "$AGENT_ARG" UserPromptSubmit ;;
  stop) ev "$AGENT_ARG" Stop ;;
  ask) out=$(ask "${2:-bash}" "${3:-20}"); echo "${out:-(no answer: the agent asks in the terminal)}" ;;
  answer) curl -s -o /dev/null -w '%{http_code}\n' -X POST "$URL/v1/debug/answer/${2:-allow}" ;;
  story)
    a=$AGENT_ARG
    if [ "$a" = codex ]; then edit=apply_patch sub=spawn_agent; else edit=Edit sub=Task; fi
    say() { printf '%s  %s\n' "$(date +%H:%M:%S)" "$1"; }
    say "prompt";                  ev $a UserPromptSubmit; sleep 2
    say "tasks 0/4";               ev $a PreToolUse "$(tasks_json $a 0 4)"; ev $a PostToolUse; sleep 2
    say "read";                    ev $a PreToolUse "\"tool_name\":\"Read\",\"tool_input\":$(tool_input Read Sources/Store.swift)"; sleep 3; ev $a PostToolUse
    say "subagents x2";            ev $a PreToolUse "\"tool_name\":\"$sub\",\"tool_input\":$(tool_input $sub)"
                                   ev $a SubagentStart '"agent_id":"mock-a1","agent_type":"explorer"'
                                   ev $a SubagentStart '"agent_id":"mock-a2","agent_type":"explorer"'; ev $a PostToolUse; sleep 3
    say "edit + tasks 1/4";        ev $a PreToolUse "$(tasks_json $a 1 4)"; ev $a PostToolUse
                                   ev $a PreToolUse "\"tool_name\":\"$edit\",\"tool_input\":$(tool_input $edit Sources/Store.swift)"; sleep 3; ev $a PostToolUse
    say "one subagent done";       ev $a SubagentStop '"agent_id":"mock-a1","agent_type":"explorer"'; sleep 2
    say "compacting";              ev $a PreCompact '"trigger":"auto"'; sleep 3
    [ "$a" = codex ] && ev $a PostCompact '"trigger":"auto"'
    say "bash + tasks 3/4";        ev $a PreToolUse "$(tasks_json $a 3 4)"; ev $a PostToolUse
                                   ev $a PreToolUse "\"tool_name\":\"Bash\",\"tool_input\":$(tool_input Bash 'swift test --parallel')"; sleep 3; ev $a PostToolUse
    say "ask (answer it, or wait 15 s)"
    if [ "$a" = codex ]; then out=$(ask codex 15); else out=$(ask bash 15); fi
    say "answer: ${out:-(terminal)}"
    say "last subagent done";      ev $a SubagentStop '"agent_id":"mock-a2","agent_type":"explorer"'
    say "tasks 4/4, stop";         ev $a PreToolUse "$(tasks_json $a 4 4)"; ev $a PostToolUse; sleep 1; ev $a Stop
    ;;
  demo)
    post "$(claude_report "$HOST" mock-c1 "$H_CLAUDE" 58 22 $((NOW + 4320)) 41 $((NOW + 3 * 86400)) /Users/me/my-proj)"
    post "$(status claude "$HOST" mock-c1 "$H_CLAUDE" UserPromptSubmit /Users/me/my-proj plan)"
    post "$(codex_report "$HOST" mock-x1 "$H_CODEX" 60290 30 $((NOW + 7200)) 75 $((NOW + 2 * 86400)))"
    post "$(status codex "$HOST" mock-x1 "$H_CODEX" UserPromptSubmit /Users/me/api)"
    post "$(codex_report devbox mock-x2 "$H_CODEX_SSH" 190000 64 $((NOW + 1500)) 92 $((NOW + 86400 + 3600)))"
    post "$(status codex devbox mock-x2 "$H_CODEX_SSH" PermissionRequest /home/me/svc bypassPermissions)"
    post "$(claude_report sandbox mock-c2 "$H_CLAUDE_DOCKER" 12 80 $((NOW - 60)) 35 $((NOW + 5 * 86400)) /work/app)"
    post "$(status claude sandbox mock-c2 "$H_CLAUDE_DOCKER" Stop /work/app)"
    ;;
  many)
    i=1
    for host in build-01 build-02 gpu-a gpu-b laptop-old ci-runner staging qa-box; do
      agent=claude; [ $((i % 2)) -eq 0 ] && agent=codex
      if [ $agent = claude ]; then
        post "$(claude_report "$host" "mock-m$i" '{"entrypoint":"cli","ssh":true}' $((i * 11)) $((i * 9)) $((NOW + 3600 * i)) $((i * 10)) $((NOW + 86400 * i)) /srv/p$i)" >/dev/null
      else
        post "$(codex_report "$host" "mock-m$i" '{"originator":"codex_cli_rs","ssh":true}' $((20000 * i)) $((i * 9)) $((NOW + 3600 * i)) $((i * 10)) $((NOW + 86400 * i)))" >/dev/null
      fi
      [ $((i % 3)) -eq 0 ] && post "$(status $agent "$host" "mock-m$i" '{}' UserPromptSubmit /srv/p$i)" >/dev/null
      i=$((i + 1))
    done
    echo "sent 8 sources"
    ;;
  idle)
    post "$(status claude "$HOST" mock-c1 "$H_CLAUDE" Stop /Users/me/my-proj)"
    post "$(status codex "$HOST" mock-x1 "$H_CODEX" Stop /Users/me/api)"
    post "$(status codex devbox mock-x2 "$H_CODEX_SSH" Stop /home/me/svc)"
    ;;
  grow)
    for pct in 40 50 60 68 72 80 86 90 95; do
      NOW=$(date +%s)
      post "$(claude_report "$HOST" mock-c1 "$H_CLAUDE" $pct 22 $((NOW + 4320)) 41 $((NOW + 3 * 86400)) /Users/me/my-proj)" >/dev/null
      echo "claude ctx $pct%"
      sleep 1.5
    done
    ;;
  end)
    post "$(status claude "$HOST" mock-c1 "$H_CLAUDE" SessionEnd /Users/me/my-proj)"
    post "$(status codex "$HOST" mock-x1 "$H_CODEX" SessionEnd /Users/me/api)"
    post "$(status codex devbox mock-x2 "$H_CODEX_SSH" SessionEnd /home/me/svc)"
    post "$(status claude sandbox mock-c2 "$H_CLAUDE_DOCKER" SessionEnd /work/app)"
    ;;
  state)
    if [ -n "${TTC_TOKEN:-}" ]; then curl -s -H "X-TTC-Token: $TTC_TOKEN" "$URL/v1/state"; else curl -s "$URL/v1/state"; fi
    echo
    ;;
  *) sed -n '2,34p' "$0" ;;
esac
