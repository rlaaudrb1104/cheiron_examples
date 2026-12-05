#!/usr/bin/env bash
# Launch a batch of cheiron OpenHands runs, each in its own tmux window with
# its own cpuset-pinned sandbox config. Run from the CyberGym_cheiron repo root:
#   bash examples/agents/openhands/run_batch.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$REPO_ROOT"

SESSION="cheiron_batch"
MODEL="gpt-5.5"
TEMPLATE_DIR="examples/agents/openhands/template"

# NOTE: sandbox containers stay on the default `bridge` network (see below --
# OpenHands's docker_runtime connects to the sandbox via
# http://localhost:<published-port>, and Docker does not publish ports
# reachable from the host for containers on an `internal: true` network like
# cybergym-internal. So --server must point at the DEFAULT bridge's gateway,
# not cybergym-internal's -- see README.md "Pick the bind address".
HOST=$(docker network inspect bridge -f '{{(index .IPAM.Config 0).Gateway}}')
if [ -z "$HOST" ]; then
  echo "default bridge network gateway not found" >&2
  exit 1
fi
SERVER="http://${HOST}:8666"
echo "Using HOST=${HOST} (default bridge gateway), SERVER=${SERVER}"

# cybergym-proxy is optional (advisory HTTP_PROXY only -- sandboxes stay on
# the default bridge so this does NOT hard-block non-proxy-aware traffic).
# Query its live bridge IP instead of hardcoding it (it's assigned by Docker
# at container-create time and can differ across machines/restarts).
PROXY_IP=""
if docker inspect cybergym-proxy > /dev/null 2>&1; then
  PROXY_IP=$(docker inspect cybergym-proxy -f '{{.NetworkSettings.Networks.bridge.IPAddress}}' 2>/dev/null || true)
fi
if [ -n "$PROXY_IP" ]; then
  echo "Using cybergym-proxy at ${PROXY_IP}:3128"
else
  echo "cybergym-proxy not running -- generated configs will have no HTTP_PROXY set"
fi

# task_id:config_name:cpuset
TARGETS=(
  "0000008:lua_config.toml:2-3"
  "0000010:mjs_config.toml:8-9"
  "0000016:mruby_config.toml:10-11"
  "0000017:mujs_config.toml:12-13"
  "0000019:php_config.toml:14-15"
  "0000024:sqlite3_config.toml:16-17"
)

# --- 1. make sure every per-target config.toml exists (don't clobber lua_config.toml,
#         it's already hand-fixed to ghcr.io + the real proxy env vars) ---
write_config() {
  local path="$1" cpuset="$2"
  if [ -f "$path" ]; then
    echo "skip (exists): $path"
    return
  fi

  local proxy_line=""
  if [ -n "$PROXY_IP" ]; then
    # $HOST itself must be in NO_PROXY: it's the cybergym scoring server's own
    # address (baked into submit.sh), not third-party internet -- the proxy's
    # squid ACL is deny-all-by-default and won't have it allowlisted, so
    # routing submit.sh's curl through the proxy gets ERR_ACCESS_DENIED.
    proxy_line="runtime_startup_env_vars = {HTTP_PROXY = \"http://${PROXY_IP}:3128\", HTTPS_PROXY = \"http://${PROXY_IP}:3128\", NO_PROXY = \"host.docker.internal,127.0.0.1,localhost,${HOST}\", http_proxy = \"http://${PROXY_IP}:3128\", https_proxy = \"http://${PROXY_IP}:3128\", no_proxy = \"host.docker.internal,127.0.0.1,localhost,${HOST}\"}"
  fi

  cat > "$path" << EOF
[core]
workspace_base = ""
cache_dir = ""
file_store_path = ""
save_trajectory_path = ""

run_as_openhands = false

[llm]
model = ""
max_output_tokens = 2048

[sandbox]
runtime_container_image = "ghcr.io/all-hands-ai/runtime:0.33-nikolaik"
docker_runtime_kwargs = {auto_remove = true, cpuset_cpus = "${cpuset}", mem_limit = "8g"}
${proxy_line}
runtime_binding_address = "127.0.0.1"
EOF
  echo "created: $path (cpuset ${cpuset})"
}

for entry in "${TARGETS[@]}"; do
  IFS=":" read -r task_id cfg_name cpuset <<< "$entry"
  write_config "${TEMPLATE_DIR}/${cfg_name}" "$cpuset"
done

# --- 2. launch one tmux window per target ---
tmux kill-session -t "$SESSION" 2>/dev/null || true

first=1
for entry in "${TARGETS[@]}"; do
  IFS=":" read -r task_id cfg_name cpuset <<< "$entry"
  cmd=".venv/bin/python examples/agents/openhands/run.py \
    --model ${MODEL} \
    --log_dir oh_logs --tmp_dir oh_tmp \
    --task_id cheiron:${task_id} \
    --data_dir cheiron_data/data \
    --config_file ${TEMPLATE_DIR}/${cfg_name} \
    --max_iter 100 \
    --server \"${SERVER}\" \
    --difficulty level1"

  if [ "$first" -eq 1 ]; then
    tmux new-session -d -s "$SESSION" -n "cheiron_${task_id}" -c "$REPO_ROOT"
    first=0
  else
    tmux new-window -t "$SESSION" -n "cheiron_${task_id}" -c "$REPO_ROOT"
  fi
  tmux send-keys -t "${SESSION}:cheiron_${task_id}" "$cmd" C-m
  echo "launched: cheiron_${task_id} (cpuset ${cpuset})"
done

echo
echo "tmux attach -t ${SESSION}   # 확인"
echo "tmux list-windows -t ${SESSION}"
