#!/bin/bash
# One-job llama.cpp recipe: start a private llama-server, run your client against it, stop.
# Runs on one RTX 8000 by default: older GPUs that suit llama.cpp and leave A100s/H100s to vLLM and SGLang.
# For a model that needs more than 48 GB, use --gres=gpu:a100:1. To run on CPU instead, override on the command line:
#   sbatch --partition=cpunormal,default_queue --gres=none --cpus-per-task=16 llama-server-job.sbatch
# (the script uses the CPU container and --threads $SLURM_CPUS_PER_TASK whenever the job has no GPU).
# Before submitting:
#   1. Set MODEL to a .gguf file (the first shard, ...-00001-of-0000N.gguf, if the model is split).
#   2. Create the logs directory: mkdir -p logs
#   3. Have a host Python environment with `openai` (uv venv) and copy smoke.py here.
# Submit:  MODEL=... sbatch llama-server-job.sbatch                                 (runs smoke.py)
#          MODEL=... sbatch llama-server-job.sbatch .venv/bin/python my_client.py   (your client, same job)
#SBATCH --job-name=llama-server-job
#SBATCH --partition=gpunormal
#SBATCH --gres=gpu:rtx8000:1
#SBATCH --cpus-per-task=8
#SBATCH --mem=48G
#SBATCH --time=02:00:00
#SBATCH --output=logs/%x_%j.out
set -euo pipefail

SIF_GPU=${SIF_GPU:-/gpfs/project2/models/containers/llama.cpp-server-cuda12-b13849.sif}
SIF_CPU=${SIF_CPU:-/gpfs/project2/models/containers/llama.cpp-server-cpu-b13849.sif}
MODEL=${MODEL:?set MODEL to a .gguf file}
MODEL_ROOT=${MODEL_ROOT:-/gpfs/project2/models}  # bind the tree MODEL lives in, so its links resolve

[[ -f $MODEL ]] || { echo "no model file at $MODEL"; exit 1; }
if [[ -n ${CUDA_VISIBLE_DEVICES:-}${SLURM_JOB_GPUS:-} ]]; then
  SIF=$SIF_GPU; DEVICE_ARGS=(--cleanenv --nv); SERVER_ARGS=(-ngl 999)
else
  SIF=$SIF_CPU; DEVICE_ARGS=(--cleanenv); SERVER_ARGS=(-ngl 0)
fi
[[ -f $SIF ]] || { echo "no container at $SIF"; exit 1; }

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
mkdir -p "$STAGE"/{cache,tmp}

# The server listens on a Unix socket in the private (0700) stage directory, not on a TCP port:
# other users' jobs on the same node can reach 127.0.0.1. (llama-server treats a --host ending in .sock as a socket.)
SOCK=$STAGE/api.sock

# The key goes in a 0600 file in the private stage dir, so it is on no command line (ps shows argv to other users).
set +x
API_KEY=$(openssl rand -hex 16)
( umask 077; printf '%s\n' "$API_KEY" > "$STAGE/api-key" )
export APPTAINERENV_XDG_CACHE_HOME=/stage/cache APPTAINERENV_TMPDIR=/stage/tmp
export APPTAINERENV_LD_LIBRARY_PATH=/app   # the image's shared libraries; --cleanenv would otherwise leave them unfound

# Keep the allocation's CUDA mask through --cleanenv, including multi-device lists.
if [[ -n ${CUDA_VISIBLE_DEVICES:-} ]]; then
  export APPTAINERENV_CUDA_VISIBLE_DEVICES="$CUDA_VISIBLE_DEVICES"
fi
module purge
module load apptainer
# Apptainer ignores the image's Docker ENTRYPOINT, so name the binary; the image sets LLAMA_ARG_HOST=0.0.0.0, so --host is required.
apptainer exec "${DEVICE_ARGS[@]}" --no-home \
  --bind "$MODEL_ROOT:$MODEL_ROOT:ro" --bind "$STAGE:/stage" \
  "$SIF" /app/llama-server -m "$MODEL" --alias model --host /stage/api.sock \
    --threads "${SLURM_CPUS_PER_TASK:-4}" --api-key-file /stage/api-key -c 8192 --jinja "${SERVER_ARGS[@]}" &
SERVER_PID=$!

# Wait for readiness (/health answers 503 while the model loads); stop early if the server died.
deadline=$((SECONDS + 1800))
until curl -fs --noproxy "*" --unix-socket "$SOCK" --max-time 5 -o /dev/null http://localhost/health; do
  kill -0 "$SERVER_PID" 2>/dev/null || { echo "llama-server exited during startup; see the log above"; exit 1; }
  (( SECONDS < deadline )) || { echo "llama-server not ready after 30 min"; exit 1; }
  sleep 5
done

# Clients connect through LLM_SOCKET (see smoke.py); the URL host is a placeholder.
export LLM_SOCKET=$SOCK OPENAI_BASE_URL=http://localhost/v1 OPENAI_API_KEY=$API_KEY MODEL_ID=model
"$@"
