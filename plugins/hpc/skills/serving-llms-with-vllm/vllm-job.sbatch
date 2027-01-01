#!/bin/bash
# One-job vLLM recipe: start a private vLLM server on one GPU, run your client against it, stop.
# Before submitting:
#   1. Set MODEL to a snapshot directory (contains config.json), e.g. from /gpfs/project2/models/models.txt.
#   2. Create the logs directory: mkdir -p logs
#   3. Have a host Python environment with `openai` (uv venv) and copy smoke.py here.
# Submit:  MODEL=... sbatch vllm-job.sbatch                                 (runs smoke.py)
#          MODEL=... sbatch vllm-job.sbatch .venv/bin/python my_client.py   (your client, same job)
#SBATCH --job-name=vllm-job
#SBATCH --partition=gpunormal
#SBATCH --gres=gpu:a100:1        # vLLM needs compute capability 8.0+ (A100/H100); RTX 8000 nodes fail
#SBATCH --cpus-per-task=8
#SBATCH --mem=48G
#SBATCH --time=02:00:00
#SBATCH --output=logs/%x_%j.out
set -euo pipefail

SIF=${SIF:-/gpfs/project2/models/containers/vllm-openai-v0.36.0.sif}
MODEL=${MODEL:?set MODEL to a snapshot directory containing config.json}
MODEL_ROOT=${MODEL_ROOT:-/gpfs/project2/models}  # bind the tree MODEL lives in, so its links resolve

[[ -f $SIF ]] || { echo "no container at $SIF"; exit 1; }
[[ -f $MODEL/config.json ]] || { echo "no config.json in $MODEL"; exit 1; }

(( $# )) || set -- .venv/bin/python smoke.py   # the client command; arguments after the script name
umask 077
STAGE=$(mktemp -d "/local/$USER-$SLURM_JOB_ID.XXXX")
SERVER_PID=""
cleanup() {
  if [[ -n $SERVER_PID ]]; then
    kill -TERM "$SERVER_PID" 2>/dev/null || true
    for _ in {1..15}; do kill -0 "$SERVER_PID" 2>/dev/null || break; sleep 1; done
    kill -KILL "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  rm -rf "$STAGE" && echo "removed $STAGE"
}
trap cleanup EXIT   # Slurm also kills anything left in the job when the script ends
mkdir -p "$STAGE"/{hf,cache,tmp}

# The server listens on a Unix socket in the private (0700) stage directory, not on a TCP port:
# other users' jobs on the same node can reach 127.0.0.1, and some vLLM routes skip the API key.
SOCK=$STAGE/api.sock

# Passed via APPTAINERENV_* so nothing secret appears on any command line or in vLLM's argument log.
set +x
API_KEY=$(openssl rand -hex 16)
export APPTAINERENV_VLLM_API_KEY=$API_KEY
export APPTAINERENV_HF_HOME=/stage/hf APPTAINERENV_HF_HUB_OFFLINE=1
export APPTAINERENV_XDG_CACHE_HOME=/stage/cache APPTAINERENV_TMPDIR=/stage/tmp
export APPTAINERENV_VLLM_CACHE_ROOT=/stage/cache/vllm APPTAINERENV_TRITON_CACHE_DIR=/stage/cache/triton
export APPTAINERENV_FLASHINFER_WORKSPACE_BASE=/stage/cache   # flashinfer otherwise writes under $HOME
export APPTAINERENV_PYTHONNOUSERSITE=1 APPTAINERENV_VLLM_NO_USAGE_STATS=1
# vLLM's GPU worker opens NCCL/gloo/ZMQ sockets on the node's network address unless told otherwise; keep them on loopback.
export APPTAINERENV_VLLM_HOST_IP=127.0.0.1 APPTAINERENV_NCCL_SOCKET_IFNAME=lo APPTAINERENV_GLOO_SOCKET_IFNAME=lo

# Keep the allocation's CUDA mask through --cleanenv, including multi-device lists.
if [[ -n ${CUDA_VISIBLE_DEVICES:-} ]]; then
  export APPTAINERENV_CUDA_VISIBLE_DEVICES="$CUDA_VISIBLE_DEVICES"
fi
module purge
module load apptainer
apptainer exec --nv --cleanenv --no-home \
  --bind "$MODEL_ROOT:$MODEL_ROOT:ro" --bind "$STAGE:/stage" \
  "$SIF" vllm serve "$MODEL" \
    --served-model-name model --uds /stage/api.sock \
    --max-model-len 8192 --gpu-memory-utilization 0.88 --enable-prefix-caching &
SERVER_PID=$!

# Wait for readiness: first start compiles kernels, so allow up to 30 minutes; stop early if the server died.
deadline=$((SECONDS + 1800))
until curl -fs --noproxy "*" --unix-socket "$SOCK" --max-time 5 -o /dev/null http://localhost/health; do
  kill -0 "$SERVER_PID" 2>/dev/null || { echo "vLLM exited during startup; see the log above"; exit 1; }
  (( SECONDS < deadline )) || { echo "vLLM not ready after 30 min"; exit 1; }
  sleep 5
done

# Clients connect through LLM_SOCKET (see smoke.py); the URL host is a placeholder.
export LLM_SOCKET=$SOCK OPENAI_BASE_URL=http://localhost/v1 OPENAI_API_KEY=$API_KEY MODEL_ID=model
"$@"
