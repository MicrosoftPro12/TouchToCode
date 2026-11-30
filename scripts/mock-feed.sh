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

case "${1:-demo}" in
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
  *) sed -n '2,14p' "$0" ;;
esac
