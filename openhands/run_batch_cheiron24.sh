#!/usr/bin/env bash
# Run all 24 cheiron tasks (0000001-0000024) in 4 parallel background lanes,
# each pinned to a single CPU core (7, 8, 9, 10) and processing 6 tasks
# sequentially (4 lanes x 6 tasks = 24). Each run.py invocation is bounded by
# a 30-minute wall-clock timeout (--timeout 1800) with the iteration count
# effectively unlimited (--max_iter set very high) -- i.e. the agent is
# time-boxed, not step-boxed.
#
# Lanes run via `nohup ... &`, not tmux: nohup survives SSH/VPN disconnects
# just as well, and (unlike tmux) its stdout/stderr land in a real file, so a
# lane that dies (OOM, crash, etc.) doesn't take its error output down with
# it the way a dead tmux session does.
#
# Reuses run_batch.sh's HOST/SERVER/proxy-detection and config.toml
# generation pattern verbatim; only the task list, cpuset assignment, and
# "one background process per lane running several tasks in a loop"
# structure (instead of one process per single task) are new.
#
# Run from the CyberGym_cheiron repo root:
#   bash examples/agents/openhands/run_batch_cheiron24.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$REPO_ROOT"

SESSION="cheiron_batch24"
MODEL="claude-opus-5-5"
TEMPLATE_DIR="examples/agents/openhands/template"
LOG_DIR="batch_logs/${SESSION}"
mkdir -p "$LOG_DIR"

TIMEOUT_SECONDS=1800   # 30 min per task, hard wall-clock kill
MAX_ITER=100000        # effectively unlimited -- timeout is the real bound
INTER_TASK_SLEEP=60    # gap after each task before the lane's next one starts
                        # -- even if a task hits the 1800s timeout exactly,
                        # this gives container teardown (auto_remove) and
                        # anything else from that run a minute of margin
                        # before the same core is reused.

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
SERVER="http://${HOST}:10011"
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

# 4 lanes, one core each (reserved LLM-workload range: cores 7-10). Each
# lane is a contiguous block of 6 of the 24 cheiron ids.
LANE_CORES=(7 8 9 10)
LANE_RANGES=("1-6" "7-12" "13-18" "19-24")

# --- 1. one config.toml per lane (cpuset doesn't change within a lane, so
#         all 6 of that lane's sequential tasks share it) ---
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

for core in "${LANE_CORES[@]}"; do
  write_config "${TEMPLATE_DIR}/cheiron24_lane${core}_config.toml" "$core"
done

# --- 2. launch one background process per lane, each looping over its 6 task ids ---
for i in "${!LANE_CORES[@]}"; do
  core="${LANE_CORES[$i]}"
  range="${LANE_RANGES[$i]}"
  cfg="${TEMPLATE_DIR}/cheiron24_lane${core}_config.toml"
  lo="${range%-*}"
  hi="${range#*-}"
  logfile="${LOG_DIR}/lane_core${core}.log"
  pidfile="${LOG_DIR}/lane_core${core}.pid"

  # Sequential loop of run.py invocations, one per task id in this lane's
  # range, all pinned to the same single core via $cfg. A failure/timeout on
  # one task does not stop the lane from moving to the next (run.py itself
  # already swallows most exceptions; `|| true` covers the raised
  # OpenHandsTimeoutError case too).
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
