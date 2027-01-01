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
  if [[ -n $SERVER_PID ]]; then kill -TERM "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; fi
  rm -rf "$STAGE" && echo "removed $STAGE"
}
trap cleanup EXIT   # Slurm also kills anything left in the job when the script ends
mkdir -p "$STAGE"/{hf,cache,tmp}

# Two free loopback ports. --port is HTTP. --nccl-port is the rendezvous port the GPU worker binds later, on
# 127.0.0.1; SGLang's own default picks randomly from 22000-29999, so pick from that range (not the ephemeral
# range, where outgoing connections can take it first). Its other channels are unix sockets under TMPDIR
# (/stage/tmp), not ports. Small race between choosing and binding; the server fails loudly if it loses it.
read -r PORT NCCL_PORT < <(python3 - <<'PY'
import random, socket
def free(port):
    s = socket.socket()
    try:
        s.bind(("127.0.0.1", port)); return s.getsockname()[1]
    except OSError:
        return None
    finally:
        s.close()
http = free(0)
nccl = next(p for p in (free(random.randint(22000, 29999)) for _ in range(200)) if p)
print(http, nccl)
PY
)

# SGLang has no environment variable for the API key (only SGLANG_ADMIN_API_KEY, which leaves /v1 open), and
# --api-key on the command line is visible to other users via ps. --config reads it from a 0600 YAML file
# instead; the process command line holds only the file name, and SGLang redacts the key in its logs.
set +x
API_KEY=$(openssl rand -hex 16)
( umask 077; printf 'api-key: "%s"\n' "$API_KEY" > "$STAGE/server.yaml" )
export APPTAINERENV_HF_HOME=/stage/hf APPTAINERENV_HF_HUB_OFFLINE=1
export APPTAINERENV_XDG_CACHE_HOME=/stage/cache APPTAINERENV_TMPDIR=/stage/tmp
export APPTAINERENV_SGLANG_CACHE_DIR=/stage/cache/sglang   # also moves triton, inductor, CUDA, flashinfer, deep_gemm caches
export APPTAINERENV_OUTLINES_CACHE_DIR=/stage/cache/outlines APPTAINERENV_TORCH_EXTENSIONS_DIR=/stage/cache/torch_ext
export APPTAINERENV_PYTHONNOUSERSITE=1
# SGLang's scheduler opens NCCL/gloo sockets on the node's network address unless told otherwise; keep them on loopback.
export APPTAINERENV_SGLANG_HOST_IP=127.0.0.1 APPTAINERENV_NCCL_SOCKET_IFNAME=lo APPTAINERENV_GLOO_SOCKET_IFNAME=lo
# FP8 checkpoints on A100 (no native FP8): uncomment these and drop --mem-fraction-static if it runs out of memory.
# export APPTAINERENV_SGLANG_FORCE_FP8_MARLIN=1
# ...and add to the server command below:  --attention-backend triton --kv-cache-dtype bfloat16
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost   # the client must not send this to a proxy

module purge
module load apptainer
apptainer exec --nv --cleanenv --no-home \
  --bind "$MODEL_ROOT:$MODEL_ROOT:ro" --bind "$STAGE:/stage" \
  "$SIF" python3 -m sglang.launch_server --config /stage/server.yaml \
    --model-path "$MODEL" --served-model-name model --host 127.0.0.1 --port "$PORT" --nccl-port "$NCCL_PORT" \
    --context-length 8192 --mem-fraction-static 0.85 &
SERVER_PID=$!

# Wait for readiness. /health_generate answers 503 until startup finishes, then runs a one-token generation;
# both it and /health are exempt from the API key. First start compiles kernels: allow 30 minutes.
deadline=$((SECONDS + 1800))
until curl -fs --connect-timeout 2 --max-time 10 -o /dev/null "http://127.0.0.1:$PORT/health_generate"; do
  kill -0 "$SERVER_PID" 2>/dev/null || { echo "SGLang exited during startup; see the log above"; exit 1; }
  (( SECONDS < deadline )) || { echo "SGLang not ready after 30 min"; exit 1; }
  sleep 5
done

export OPENAI_BASE_URL="http://127.0.0.1:$PORT/v1" OPENAI_API_KEY=$API_KEY MODEL_ID=model
"$@"
