#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG_DIR="$ROOT_DIR/.logs"

BLOG_DIR="$ROOT_DIR/src/agents/blog-agent"
PPT_DIR="$ROOT_DIR/src/agents/ppt-agent"
ORCH_DIR="$ROOT_DIR/src/orchestrator"

if [[ -f "$ROOT_DIR/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$ROOT_DIR/.env"
  set +a
fi

A2A_LOCAL_HOSTS="${A2A_AGENT_HOST:-http://localhost:8001,http://localhost:8002}"

PIDS=()
NAMES=()

require_cmd() {
  local cmd="$1"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: '$cmd' is required but not installed or not on PATH." >&2
    exit 1
  fi
}

check_port_free() {
  local port="$1"
  if ss -ltn 2>/dev/null | grep -q ":$port "; then
    echo "Error: port $port is already in use. Stop the existing process or use a different port." >&2
    return 1
  fi
}

wait_for_endpoint() {
  local name="$1"
  local url="$2"
  local max_attempts="${3:-30}"
  local delay_seconds="${4:-1}"

  for ((i = 1; i <= max_attempts; i++)); do
    if curl -fsS "$url" >/dev/null 2>&1; then
      echo "$name is ready: $url"
      return 0
    fi
    sleep "$delay_seconds"
  done

  echo "Error: $name did not become ready at $url" >&2
  return 1
}

cleanup() {
  local exit_code=$?

  if ((${#PIDS[@]} > 0)); then
    echo
    echo "Stopping services..."
    for pid in "${PIDS[@]}"; do
      if kill -0 "$pid" >/dev/null 2>&1; then
        kill "$pid" >/dev/null 2>&1 || true
      fi
    done
  fi

  exit "$exit_code"
}

start_service() {
  local name="$1"
  local dir="$2"
  local env_vars="${3:-}"
  local log_file="$LOG_DIR/$name.log"

  (
    cd "$dir"

    # Ignore any parent activated virtualenv so uv uses this project's .venv
    if [[ ! -d .venv ]]; then
      env -u VIRTUAL_ENV uv venv .venv
    fi
    env -u VIRTUAL_ENV uv sync

    if [[ -n "$env_vars" ]]; then
      env -u VIRTUAL_ENV PYTHONUNBUFFERED=1 $env_vars uv run python -u main.py
    else
      env -u VIRTUAL_ENV PYTHONUNBUFFERED=1 uv run python -u main.py
    fi
  ) >"$log_file" 2>&1 &

  local pid=$!
  PIDS+=("$pid")
  NAMES+=("$name")
  echo "Started $name (pid $pid) -> $log_file"
}

trap cleanup INT TERM EXIT

require_cmd uv
require_cmd ss
require_cmd curl
mkdir -p "$LOG_DIR"

check_port_free 8001
check_port_free 8002

if [[ -z "${COPILOT_GITHUB_TOKEN:-}" && -z "${GITHUB_COPILOT_TOKEN:-}" ]]; then
  echo "Warning: COPILOT_GITHUB_TOKEN is not set in your shell."
  echo "Ensure each agent has a valid token via environment or a local .env file."
fi

start_service "blog-agent" "$BLOG_DIR" "AGENT_PORT=8001 AGENT_BASE_URL=${BLOG_AGENT_BASE_URL:-http://localhost:8001}"
start_service "ppt-agent" "$PPT_DIR" "AGENT_PORT=8002 AGENT_BASE_URL=${PPT_AGENT_BASE_URL:-http://localhost:8002}"

wait_for_endpoint "blog-agent" "http://localhost:8001/.well-known/agent.json"
wait_for_endpoint "ppt-agent" "http://localhost:8002/.well-known/agent.json"

start_service "orchestrator" "$ORCH_DIR" "A2A_AGENT_HOST=$A2A_LOCAL_HOSTS"

echo
echo "All services started."
echo "- Blog Agent: http://localhost:8001"
echo "- PPT Agent: http://localhost:8002"
echo "- Orchestrator uses A2A_AGENT_HOST=$A2A_LOCAL_HOSTS"
echo "Press Ctrl+C to stop all services."

while true; do
  if ! wait -n; then
    echo "A service exited with an error. Check logs under $LOG_DIR."
    exit 1
  fi
done
