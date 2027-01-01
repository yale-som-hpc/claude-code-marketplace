#!/bin/bash
# One-job SGLang recipe: start a private SGLang server on one GPU, run your client against it, stop.
# Before submitting:
#   1. Set MODEL to a snapshot directory (contains config.json), e.g. from /gpfs/project2/models/models.txt.
#   2. Create the logs directory: mkdir -p logs
#   3. Have a host Python environment with `openai` (uv venv) and copy smoke.py here.
# Submit:  MODEL=... sbatch sglang-job.sbatch                                 (runs smoke.py)
#          MODEL=... sbatch sglang-job.sbatch .venv/bin/python my_client.py   (your client, same job)
#SBATCH --job-name=sglang-job
#SBATCH --partition=gpunormal
#SBATCH --gres=gpu:a100:1        # SGLang needs compute capability 8.0+ (A100/H100); untested on RTX 8000
#SBATCH --cpus-per-task=8
#SBATCH --mem=48G
#SBATCH --time=02:00:00
#SBATCH --output=logs/%x_%j.out
set -euo pipefail

SIF=${SIF:-/gpfs/project2/models/containers/sglang-v1.0.1.sif}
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

# Only the authenticated HTTP service needs a port. Use a fresh private
# rendezvous file for the single worker instead of a TCP process-group store.
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
export APPTAINERENV_SGLANG_DISTRIBUTED_INIT_METHOD_OVERRIDE=file:///stage/rdzv
export APPTAINERENV_SGLANG_JIT_CACHE_DIR=/stage/cache/sglang/jit
unset LLM_SOCKET
set +x
API_KEY=$(openssl rand -hex 16)
( umask 077; printf 'api-key: "%s"\n' "$API_KEY" > "$STAGE/server.yaml" )
export APPTAINERENV_HF_HOME=/stage/hf APPTAINERENV_HF_HUB_OFFLINE=1
export APPTAINERENV_XDG_CACHE_HOME=/stage/cache APPTAINERENV_TMPDIR=/stage/tmp
export APPTAINERENV_SGLANG_CACHE_DIR=/stage/cache/sglang
export APPTAINERENV_OUTLINES_CACHE_DIR=/stage/cache/outlines APPTAINERENV_TORCH_EXTENSIONS_DIR=/stage/cache/torch_ext
export APPTAINERENV_PYTHONNOUSERSITE=1
# SGLang's scheduler opens NCCL/gloo sockets on the node's network address unless told otherwise; keep them on loopback.
export APPTAINERENV_SGLANG_HOST_IP=127.0.0.1 APPTAINERENV_NCCL_SOCKET_IFNAME=lo APPTAINERENV_GLOO_SOCKET_IFNAME=lo
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost   # the client must not send this to a proxy

# Keep the allocation's CUDA mask through --cleanenv, including multi-device lists.
if [[ -n ${CUDA_VISIBLE_DEVICES:-} ]]; then
  export APPTAINERENV_CUDA_VISIBLE_DEVICES="$CUDA_VISIBLE_DEVICES"
fi
module purge
module load apptainer
apptainer exec --nv --cleanenv --no-home \
  --bind "$MODEL_ROOT:$MODEL_ROOT:ro" --bind "$STAGE:/stage" \
  "$SIF" python3 -m sglang.launch_server --config /stage/server.yaml \
    --model-path "$MODEL" --served-model-name model --host 127.0.0.1 --port "$PORT" \
    --context-length 8192 --mem-fraction-static 0.85 &
SERVER_PID=$!

# Wait for readiness. /health_generate answers 503 until startup finishes, then runs a one-token generation;
# both it and /health are exempt from the API key. First start compiles kernels: allow 30 minutes.
deadline=$((SECONDS + 1800))
until curl -fs --noproxy "*" --connect-timeout 2 --max-time 10 -o /dev/null "http://127.0.0.1:$PORT/health_generate"; do
  kill -0 "$SERVER_PID" 2>/dev/null || { echo "SGLang exited during startup; see the log above"; exit 1; }
  (( SECONDS < deadline )) || { echo "SGLang not ready after 30 min"; exit 1; }
  sleep 5
done

kill -0 "$SERVER_PID" 2>/dev/null || { echo "SGLang exited"; exit 1; }
# Reject accidental port collisions and a missing API-key configuration.
url="http://127.0.0.1:$PORT/v1/models"
status=$(curl --noproxy "*" -sS -o /dev/null -w '%{http_code}' --max-time 5 "$url")
[[ "$status" == 401 ]] || { echo "Unexpected unauthenticated status $status"; exit 1; }
printf 'Authorization: Bearer %s\n' "$API_KEY" | curl --noproxy "*" -fsS --max-time 10 -H @- -o /dev/null "$url"
export OPENAI_BASE_URL="http://127.0.0.1:$PORT/v1" OPENAI_API_KEY=$API_KEY MODEL_ID=model
"$@"
