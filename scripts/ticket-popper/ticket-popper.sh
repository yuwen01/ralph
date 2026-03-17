#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ticket-popper.sh

Runs Claude Code against ready `tk` tickets one at a time until:
  - there are no ready tickets left
  - Claude reports a usage/budget/rate limit
  - Claude exits non-zero for another reason

Environment:
  TICKET_POPPER_CLAUDE_MODEL        Optional Claude model override
  TICKET_POPPER_CLAUDE_EFFORT       Effort level: low|medium|high (default: high)
  TICKET_POPPER_MAX_TICKETS         Stop after this many tickets (0 = unlimited)
  TICKET_POPPER_CLAUDE_RETRIES      Retry count for transient Claude failures (default: 3)
  TICKET_POPPER_RETRY_DELAY_SECONDS Base delay between retries in seconds (default: 5)
  TICKET_POPPER_ASSIGNEE            Optional `tk ready -a` filter
  TICKET_POPPER_TYPE                Optional `tk ready -T` filter
  TICKET_POPPER_PERMISSION_MODE     Claude permission mode (default: bypassPermissions)
  TICKET_POPPER_ALLOWED_TOOLS       Optional Claude tool allow-list
  TICKET_POPPER_PROMPT_FILE         Path to prompt file
                                    (default: scripts/ticket-popper/prompt.md)

The script expects:
  - `tk` available in PATH
  - `.tickets/` in the current repo
  - `claude` available in PATH
  - a clean git worktree before starting
EOF
}

log() {
  printf '[ticket-popper] %s\n' "$*"
}

die() {
  log "$*" >&2
  exit 1
}

ticket_status() {
  tk show "$1" | awk -F': ' '/^status: / { print $2; exit }'
}

ticket_title() {
  tk show "$1" | awk '/^# / { sub(/^# /, ""); print; exit }'
}

git_worktree_clean() {
  [[ -z "$(git status --short)" ]]
}

commit_completed_ticket() {
  local ticket_id=$1
  local title commit_title

  if git_worktree_clean; then
    log "ticket=$ticket_id closed with no git changes to commit"
    return 0
  fi

  title="$(ticket_title "$ticket_id")"
  commit_title=${title:-completed ticket}

  git add -A
  git commit -m "feat: $ticket_id - $commit_title" >/dev/null
  log "committed ticket=$ticket_id"
}

restore_ticket_if_claim_stale() {
  local ticket_id=$1
  local status

  status="$(ticket_status "$ticket_id")"
  if [[ "$status" == "in_progress" ]]; then
    tk reopen "$ticket_id" >/dev/null
    log "restored ticket=$ticket_id to open after failed run"
  fi
}

claim_next_ticket() {
  local ready_args=(ready)
  local line ticket_id status

  if [[ -n "$ASSIGNEE_FILTER" ]]; then
    ready_args+=(-a "$ASSIGNEE_FILTER")
  fi

  if [[ -n "$TYPE_FILTER" ]]; then
    ready_args+=(-T "$TYPE_FILTER")
  fi

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    ticket_id="${line%% *}"
    [[ -z "$ticket_id" ]] && continue

    status="$(ticket_status "$ticket_id")"
    if [[ "$status" != "open" ]]; then
      continue
    fi

    tk start "$ticket_id" >/dev/null
    printf '%s\n' "$ticket_id"
    return 0
  done < <(tk "${ready_args[@]}" || true)

  return 1
}

usage_limit_hit() {
  local file=$1

  grep -Eqi \
    'usage limit|rate limit|quota|budget|credit balance|try again later|too many requests|exceeded.*limit' \
    "$file"
}

retryable_claude_error() {
  local file=$1

  grep -Eqi \
    'API Error: 5[0-9]{2}|internal server error|service unavailable|bad gateway|gateway timeout|temporarily unavailable|overloaded|timeout|timed out|ECONNRESET|socket hang up|connection reset|network error' \
    "$file"
}

build_user_prompt() {
  local ticket_id=$1
  local ticket_file=$2

  cat "$PROMPT_FILE"
  printf '\n\n## Context\n\n'
  printf 'Repo: %s\n\n' "$(pwd)"
  printf 'Current Ticket: %s\n\n' "$ticket_id"
  cat "$ticket_file"
  printf '\n'
}

run_claude_for_ticket() {
  local output_file=$1
  local prompt_file=$2
  local -a claude_args
  local attempt=1
  local max_attempts=$((CLAUDE_RETRIES + 1))
  local delay

  claude_args=(
    --print
    --dangerously-skip-permissions
    --permission-mode "$PERMISSION_MODE"
    --effort "$CLAUDE_EFFORT"
  )

  if [[ -n "$CLAUDE_MODEL" ]]; then
    claude_args+=(--model "$CLAUDE_MODEL")
  fi

  if [[ -n "$ALLOWED_TOOLS" ]]; then
    claude_args+=(--allowedTools "$ALLOWED_TOOLS")
  fi

  while true; do
    : >"$output_file"

    if cat "$prompt_file" | claude "${claude_args[@]}" 2>&1 | tee "$output_file"; then
      return 0
    fi

    if usage_limit_hit "$output_file"; then
      return 1
    fi

    if (( attempt >= max_attempts )) || ! retryable_claude_error "$output_file"; then
      return 1
    fi

    delay=$((RETRY_DELAY_SECONDS * attempt))
    log "Claude hit a retryable error; retrying attempt=$((attempt + 1))/$max_attempts after ${delay}s"
    sleep "$delay"
    attempt=$((attempt + 1))
  done
}

if [[ ${1:-} == "--help" || ${1:-} == "-h" ]]; then
  usage
  exit 0
fi

command -v git >/dev/null 2>&1 || die "git is required"
command -v tk >/dev/null 2>&1 || die "tk is required"
command -v claude >/dev/null 2>&1 || die "claude is required"
[[ -d .tickets ]] || die "no .tickets directory found in $(pwd)"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROMPT_FILE=${TICKET_POPPER_PROMPT_FILE:-"$SCRIPT_DIR/prompt.md"}
[[ -f "$PROMPT_FILE" ]] || die "prompt file not found: $PROMPT_FILE"

CLAUDE_MODEL=${TICKET_POPPER_CLAUDE_MODEL:-}
CLAUDE_EFFORT=${TICKET_POPPER_CLAUDE_EFFORT:-high}
MAX_TICKETS=${TICKET_POPPER_MAX_TICKETS:-0}
CLAUDE_RETRIES=${TICKET_POPPER_CLAUDE_RETRIES:-3}
RETRY_DELAY_SECONDS=${TICKET_POPPER_RETRY_DELAY_SECONDS:-5}
ASSIGNEE_FILTER=${TICKET_POPPER_ASSIGNEE:-}
TYPE_FILTER=${TICKET_POPPER_TYPE:-}
PERMISSION_MODE=${TICKET_POPPER_PERMISSION_MODE:-bypassPermissions}
ALLOWED_TOOLS=${TICKET_POPPER_ALLOWED_TOOLS:-}

if ! [[ "$MAX_TICKETS" =~ ^[0-9]+$ ]]; then
  die "TICKET_POPPER_MAX_TICKETS must be a non-negative integer"
fi

if ! [[ "$CLAUDE_RETRIES" =~ ^[0-9]+$ ]]; then
  die "TICKET_POPPER_CLAUDE_RETRIES must be a non-negative integer"
fi

if ! [[ "$RETRY_DELAY_SECONDS" =~ ^[0-9]+$ ]]; then
  die "TICKET_POPPER_RETRY_DELAY_SECONDS must be a non-negative integer"
fi

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "current directory is not a git repository"
git_worktree_clean || die "git worktree must be clean before starting ticket-popper"

processed=0

while true; do
  if (( MAX_TICKETS > 0 && processed >= MAX_TICKETS )); then
    log "reached TICKET_POPPER_MAX_TICKETS=$MAX_TICKETS"
    exit 0
  fi

  if ! ticket_id="$(claim_next_ticket)"; then
    if tk blocked >/dev/null 2>&1; then
      log "no ready tickets left; blocked tickets remain"
    else
      log "all ready work is done"
    fi
    exit 0
  fi

  processed=$((processed + 1))
  ticket_snapshot="$(mktemp)"
  prompt_file="$(mktemp)"
  output_file="$(mktemp)"

  tk show "$ticket_id" >"$ticket_snapshot"
  build_user_prompt "$ticket_id" "$ticket_snapshot" >"$prompt_file"

  log "starting Claude for ticket=$ticket_id"

  if run_claude_for_ticket "$output_file" "$prompt_file"; then
    status="$(ticket_status "$ticket_id")"
    if [[ "$status" == "closed" ]]; then
      commit_completed_ticket "$ticket_id"
    fi
    log "Claude finished ticket=$ticket_id status=$status"
    rm -f "$ticket_snapshot" "$prompt_file" "$output_file"
    continue
  fi

  exit_code=$?
  if usage_limit_hit "$output_file"; then
    restore_ticket_if_claim_stale "$ticket_id"
    log "Claude stopped due to usage limits while working on ticket=$ticket_id"
    rm -f "$ticket_snapshot" "$prompt_file" "$output_file"
    exit 0
  fi

  restore_ticket_if_claim_stale "$ticket_id"
  status="$(ticket_status "$ticket_id")"
  log "Claude failed for ticket=$ticket_id exit_code=$exit_code status=$status"
  rm -f "$ticket_snapshot" "$prompt_file" "$output_file"
  exit "$exit_code"
done
