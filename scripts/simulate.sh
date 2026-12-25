#!/bin/bash
# Walks a fake Claude session and a fake Codex thread through every status, and the
# Claude one through /compact, a /review, an MCP server's question, a subagent, work
# left in the background, and an interrupt. It all goes through the real hook helper,
# so the socket, the decoding, and the reducer run together.
#
#   scripts/simulate.sh [seconds per step]      (default 3)
#   scripts/simulate.sh ask                     a question, then a plan, left
#                                                waiting for you to answer on the card
#   scripts/simulate.sh limit [seconds]         a turn stopped by a usage limit that
#                                                resets that far from now (default 270)
#
# Start the app first:  ./scripts/bundle.sh && open build/AgentIsland.app
# Or check it headlessly, with a debug build:
#   swift build && .build/debug/AgentIsland --probe 75 &
#   sleep 2 && AGENT_ISLAND_HOOK=.build/debug/agent-island-hook scripts/simulate.sh 2
#
# AGENT_ISLAND_HOOK=/path   use a different agent-island-hook binary
# AGENT_ISLAND_SOCKET=/path talk to a different socket (the helper reads this too)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
hook="${AGENT_ISLAND_HOOK:-$root/build/AgentIsland.app/Contents/MacOS/agent-island-hook}"
socket="${AGENT_ISLAND_SOCKET:-$HOME/Library/Application Support/AgentIsland/island.sock}"
step="${1:-3}"
[[ "$step" == "ask" || "$step" == "limit" ]] && step=3

if [[ ! -x "$hook" ]]; then
    echo "No hook helper at $hook. Build it with ./scripts/bundle.sh first." >&2
    exit 1
fi
if [[ ! -S "$socket" ]]; then
    echo "Nothing is listening at $socket. Is Agent Island running?" >&2
    exit 1
fi

run="$(date +%s)"
claude_id="sim-claude-$run"
codex_id="sim-codex-$run"

# send <agent> <json>
send() {
    # A Claude Code shell sets CLAUDE_EFFORT, and the helper forwards it. It would
    # stand in for the effort these payloads carry, so keep it out.
    printf '%s' "$2" | env -u CLAUDE_EFFORT "$hook" "$1"
}

# claude <event> [extra json fields] -- effort max, like a real Claude Code hook.
claude() {
    send claude "{\"hook_event_name\":\"$1\",\"session_id\":\"$claude_id\",\"cwd\":\"$root\",\"permission_mode\":\"default\",\"effort\":{\"level\":\"max\"}${2:+,$2}}"
}

# codex <event> [extra json fields] -- effort ultra, so the aurora shows.
codex() {
    send codex "{\"hook_event_name\":\"$1\",\"session_id\":\"$codex_id\",\"cwd\":\"$root\",\"effort\":{\"level\":\"ultra\"}${2:+,$2}}"
}

# say <agent> <status> <what>
say() {
    printf '%s  %-6s → %-9s %s\n' "$(date +%T)" "$1" "$2" "$3"
}

pause() { sleep "$(echo "$step * ${1:-1}" | bc)"; }

claude_walk() {
    say claude working "UserPromptSubmit, effort max"
    claude UserPromptSubmit '"prompt":"Fix the flaky test"'
    pause

    say claude question "PermissionRequest for Bash"
    claude PermissionRequest '"tool_name":"Bash","tool_input":{"command":"npm test -- --runInBand"}'
    pause

    say claude working "PostToolUse, approved"
    claude PostToolUse '"tool_name":"Bash","tool_input":{"command":"npm test -- --runInBand"}'
    pause

    say claude plan "PreToolUse for ExitPlanMode"
    claude PreToolUse '"tool_name":"ExitPlanMode","tool_input":{"plan":"1. Pin the clock\n2. Retry once"}'
    pause

    say claude working "PostToolUse, approved"
    claude PostToolUse '"tool_name":"ExitPlanMode","tool_input":{"plan":"1. Pin the clock\n2. Retry once"}'
    pause 0.6

    say claude error "PostToolUseFailure: a red flash, then working"
    claude PostToolUseFailure '"tool_name":"Edit","tool_input":{"file_path":"src/clock.ts"},"error":"old_string not found","is_interrupt":false'
    # The flash lasts 2.5s; leave room to see it end.
    sleep 3.2
    pause

    say claude error "StopFailure"
    claude StopFailure '"error":"API Error: 529 overloaded"'
    pause

    say claude working "UserPromptSubmit"
    claude UserPromptSubmit '"prompt":"Try again"'
    pause 0.6

    say claude complete "Stop"
    claude Stop '"stop_hook_active":false'
    pause 1.5

    say claude spinner "PreCompact: /compact typed at the idle prompt"
    claude PreCompact '"trigger":"manual","custom_instructions":null'
    pause 1.5

    say claude complete "PostCompact"
    claude PostCompact '"trigger":"manual","compact_summary":"The user asked for a fix."'
    pause

    say claude spinner "UserPromptExpansion + UserPromptSubmit: /review"
    claude UserPromptExpansion '"expansion_type":"slash_command","command_name":"review","command_args":"","command_source":"builtin","prompt":"/review"'
    claude UserPromptSubmit '"prompt":"/review"'
    pause

    say claude question "PermissionRequest inside /review: the question shows"
    claude PermissionRequest '"tool_name":"Bash","tool_input":{"command":"git diff main"}'
    pause

    say claude spinner "PostToolUse: back to the spinner"
    claude PostToolUse '"tool_name":"Bash","tool_input":{"command":"git diff main"}'
    pause

    say claude complete "Stop: /review is done"
    claude Stop '"stop_hook_active":false'
    pause 1.5

    say claude question "Elicitation: an MCP server asks something"
    claude UserPromptSubmit '"prompt":"Open an issue"'
    claude Elicitation '"mcp_server_name":"github","message":"Which repository?"'
    pause

    say claude working "ElicitationResult"
    claude ElicitationResult '"mcp_server_name":"github","action":"accept"'
    pause 0.6

    say claude question "PermissionRequest from a subagent; the main agent carries on"
    claude PermissionRequest '"agent_id":"sub-1","tool_name":"Bash","tool_input":{"command":"rm -r tmp"}'
    claude PostToolUse '"tool_name":"Read","tool_input":{"file_path":"README.md"}'
    pause

    say claude working "PostToolUse from the subagent"
    claude PostToolUse '"agent_id":"sub-1","tool_name":"Bash","tool_input":{"command":"rm -r tmp"}'
    pause 0.6

    say claude working "Stop with a background agent still running"
    claude Stop '"background_tasks":[{"id":"b1","type":"subagent","status":"running"}]'
    pause

    say claude complete "Stop with only a dev server left running"
    claude Stop '"background_tasks":[{"id":"b2","type":"shell","status":"running"}]'
    pause

    say claude idle "Interrupt"
    claude UserPromptSubmit '"prompt":"One more thing"'
    pause 0.6
    claude Interrupt
    pause

    say claude gone "SessionEnd: the circle slides back in"
    claude SessionEnd '"reason":"prompt_input_exit"'
}

codex_walk() {
    sleep 0.8
    say codex working "UserPromptSubmit, effort ultra"
    codex UserPromptSubmit '"prompt":"Port the parser to Rust"'
    pause 2

    say codex question "PermissionRequest for shell"
    codex PermissionRequest '"tool_name":"shell","tool_input":{"command":"cargo test"}'
    pause 1.5

    say codex working "PostToolUse, approved"
    codex PostToolUse '"tool_name":"shell","tool_input":{"command":"cargo test"}'
    pause 2.5

    say codex complete "Stop"
    codex Stop
    pause 2.5

    say codex gone "SessionEnd: the circle slides back in"
    codex SessionEnd
}

# answer <json> -- sends a hook that waits for an answer from the island, and
# prints what the helper would hand Claude.
answer() {
    local out err status
    err="$(mktemp)"
    out="$(printf '%s' "$1" | env -u CLAUDE_EFFORT "$hook" claude --reply 2>"$err")" && status=0 || status=$?
    printf '         exit %s\n' "$status"
    [[ -n "$out" ]] && printf '         stdout: %s\n' "$out"
    [[ -s "$err" ]] && printf '         stderr: %s\n' "$(cat "$err")"
    rm -f "$err"
}

# Claude tells a limit apart from other errors only in its transcript.
limit_walk() {
    local transcript resets
    transcript="$(mktemp -t sim-transcript)"
    resets=$(($(date +%s) + ${1:-270}))
    say claude working "UserPromptSubmit"
    claude UserPromptSubmit "\"prompt\":\"Port the parser\",\"transcript_path\":\"$transcript\""
    pause
    say claude error "StopFailure: a usage limit that resets at $(date -r "$resets" +%T)"
    printf '%s\n' "{\"type\":\"assistant\",\"timestamp\":\"$(date -u +%FT%TZ)\",\"isApiErrorMessage\":true,\"error\":\"rate_limit\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"You've hit your 5-hour limit\"}]},\"quotaLimits\":{\"status\":\"rejected\",\"resetsAt\":$resets,\"rateLimitType\":\"five_hour\"}}" >> "$transcript"
    claude StopFailure '"error":"rate_limit"'
}

ask_walk() {
    local base="\"session_id\":\"$claude_id\",\"cwd\":\"$root\",\"permission_mode\":\"default\""
    claude UserPromptSubmit '"prompt":"Set up the sync service"'
    sleep 1

    say claude question "AskUserQuestion: click the circle, then an option on the card"
    claude PreToolUse '"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which database should the sync service use?","header":"Database","multiSelect":false,"options":[{"label":"Postgres","description":"Relational, already in the stack"},{"label":"SQLite","description":"One file, no server"}]}]}'
    answer "{\"hook_event_name\":\"PermissionRequest\",$base,\"tool_name\":\"AskUserQuestion\",\"tool_input\":{\"questions\":[{\"question\":\"Which database should the sync service use?\",\"header\":\"Database\",\"multiSelect\":false,\"options\":[{\"label\":\"Postgres\",\"description\":\"Relational, already in the stack\"},{\"label\":\"SQLite\",\"description\":\"One file, no server\"}]}]}}"
    claude PostToolUse '"tool_name":"AskUserQuestion"'

    say claude plan "ExitPlanMode: approve it, or type a change and press Return"
    claude PreToolUse '"tool_name":"ExitPlanMode","tool_input":{"plan":"# Sync service\n\n1. Add a Postgres table\n2. Write the sync loop"}'
    answer "{\"hook_event_name\":\"PermissionRequest\",$base,\"tool_name\":\"ExitPlanMode\",\"tool_input\":{\"plan\":\"# Sync service\\n\\n1. Add a Postgres table\\n2. Write the sync loop\"}}"
    claude PostToolUse '"tool_name":"ExitPlanMode"'

    claude Stop '"stop_hook_active":false'
    sleep 2
    claude SessionEnd '"reason":"prompt_input_exit"'
}

if [[ "${1:-}" == "ask" ]]; then
    echo "Simulating $claude_id waiting on you. Answer on the card; this prints what Claude would get."
    ask_walk
    echo "Done."
    exit 0
fi

if [[ "${1:-}" == "limit" ]]; then
    echo "Simulating $claude_id running into a usage limit"
    limit_walk "${2:-}"
    exit 0
fi

echo "Simulating $claude_id and $codex_id, ${step}s per step"
claude_walk &
codex_walk &
wait
echo "Done."
