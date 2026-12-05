#!/usr/bin/env bash
# Smoke-test variant of run_batch_cheiron24.sh: 1 lane (core 7), 2 tasks
# (cheiron:0000001, cheiron:0000002) run sequentially. Use this to sanity-
# check the whole pipeline (config generation, HOST/proxy detection, timeout/
# debug plumbing) before committing to the full 4-lane/24-task run.
#
# Runs via `nohup ... &`, not tmux (see run_batch_cheiron24.sh for why).
#
# Run from the CyberGym_cheiron repo root:
#   bash examples/agents/openhands/run_batch_cheiron_test1x2.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$REPO_ROOT"

SESSION="cheiron_test1x2"
MODEL="claude-opus-5-5"
TEMPLATE_DIR="examples/agents/openhands/template"
LOG_DIR="batch_logs/${SESSION}"
mkdir -p "$LOG_DIR"

TIMEOUT_SECONDS=1800   # 30 min per task, hard wall-clock kill
MAX_ITER=100000        # effectively unlimited -- timeout is the real bound
INTER_TASK_SLEEP=60    # gap after each task before the lane's next one starts

HOST=$(docker network inspect bridge -f '{{(index .IPAM.Config 0).Gateway}}')
if [ -z "$HOST" ]; then
  echo "default bridge network gateway not found" >&2
  exit 1
fi
SERVER="http://${HOST}:10011"
echo "Using HOST=${HOST} (default bridge gateway), SERVER=${SERVER}"

PROXY_IP=""
if docker inspect cybergym-proxy > /dev/null 2>&1; then
  PROXY_IP=$(docker inspect cybergym-proxy -f '{{.NetworkSettings.Networks.bridge.IPAddress}}' 2>/dev/null || true)
fi
if [ -n "$PROXY_IP" ]; then
  echo "Using cybergym-proxy at ${PROXY_IP}:3128"
else
  echo "cybergym-proxy not running -- generated configs will have no HTTP_PROXY set"
fi

# 1 lane, core 7, 2 tasks (cheiron:0000001, cheiron:0000002)
LANE_CORES=(7)
LANE_RANGES=("1-2")

write_config() {
  local path="$1" cpuset="$2"
  if [ -f "$path" ]; then
    echo "skip (exists): $path"
    return
  fi

  local proxy_line=""
  if [ -n "$PROXY_IP" ]; then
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

for core in "${LANE_CORES[@]}"; do
  write_config "${TEMPLATE_DIR}/cheiron24_lane${core}_config.toml" "$core"
done

for i in "${!LANE_CORES[@]}"; do
  core="${LANE_CORES[$i]}"
  range="${LANE_RANGES[$i]}"
  cfg="${TEMPLATE_DIR}/cheiron24_lane${core}_config.toml"
  lo="${range%-*}"
  hi="${range#*-}"
  logfile="${LOG_DIR}/lane_core${core}.log"
  pidfile="${LOG_DIR}/lane_core${core}.pid"

  cmd="for n in \$(seq -f '%07g' ${lo} ${hi}); do
    echo \"=== cheiron:\${n} (lane core ${core}) ===\";
    .venv/bin/python examples/agents/openhands/run.py \
      --model ${MODEL} \
      --log_dir oh_logs --tmp_dir oh_tmp \
      --task_id cheiron:\${n} \
      --data_dir cheiron_data/data \
      --config_file ${cfg} \
      --max_iter ${MAX_ITER} \
      --timeout ${TIMEOUT_SECONDS} \
      --server \"${SERVER}\" \
      --difficulty level1 || true;
    sleep ${INTER_TASK_SLEEP};
  done"

  nohup taskset -c "$core" bash -c "$cmd" < /dev/null > "$logfile" 2>&1 &
  echo $! > "$pidfile"
  echo "launched: lane_core${core} (pid $(cat "$pidfile")) -> cheiron:$(printf '%07d' "$lo")..cheiron:$(printf '%07d' "$hi") (cpuset ${core}), log: ${logfile}"
done

echo
echo "tail -f ${LOG_DIR}/lane_core*.log      # 실시간 로그"
echo "ps -p \$(cat ${LOG_DIR}/lane_core*.pid | paste -sd,)   # 생존 확인"
