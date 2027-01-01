#!/bin/bash
# One-job batch generation with Hugging Face transformers, run inside the shared vLLM container
# (it ships torch + transformers, so you need no Python environment). The job ends when the work ends.
# Before submitting:
#   1. Set MODEL to a snapshot directory (contains config.json), e.g. from /gpfs/project2/models/models.txt.
#   2. Set INPUT to a JSONL file with one {"id": ..., "prompt": "..."} per line; OUTPUT defaults to out.jsonl.
#   3. Create the logs directory: mkdir -p logs
#   Re-submitting with the same OUTPUT skips matching completed rows, so a timed-out job just continues.
#SBATCH --job-name=transformers-job
#SBATCH --partition=gpunormal
#SBATCH --gres=gpu:a100:1        # bf16 needs A100/H100; the RTX 8000 nodes are untested here
#SBATCH --cpus-per-task=4
#SBATCH --mem=48G
#SBATCH --time=02:00:00
#SBATCH --output=logs/%x_%j.out
set -euo pipefail

SIF=${SIF:-/gpfs/project2/models/containers/vllm-openai-v0.36.0.sif}
MODEL=${MODEL:?set MODEL to a snapshot directory containing config.json}
INPUT=${INPUT:?set INPUT to a JSONL file with id and prompt fields}
OUTPUT=${OUTPUT:-out.jsonl}
MODEL_ROOT=${MODEL_ROOT:-/gpfs/project2/models}  # bind the tree MODEL lives in, so its links resolve
SCRIPT=${SCRIPT:-generate.py}   # relative to the directory you submit from (Slurm runs a copy of this file elsewhere)

[[ -f $SIF ]] || { echo "no container at $SIF"; exit 1; }
[[ -f $MODEL/config.json ]] || { echo "no config.json in $MODEL"; exit 1; }
[[ -f $INPUT ]] || { echo "no input file $INPUT"; exit 1; }
[[ -f $SCRIPT ]] || { echo "no generate.py at $SCRIPT (set SCRIPT=...)"; exit 1; }
INPUT=$(realpath "$INPUT"); SCRIPT=$(realpath "$SCRIPT")
umask 077
[[ ! "$INPUT" -ef "$OUTPUT" && ! "$SCRIPT" -ef "$OUTPUT" ]] || { echo "Choose a separate output"; exit 1; }
touch "$OUTPUT"; OUTPUT=$(realpath "$OUTPUT")
export APPTAINERENV_IMAGE_PATH="$(realpath "$SIF")"
STAGE=$(mktemp -d "/local/$USER-$SLURM_JOB_ID.XXXX")
cleanup() { rm -rf "$STAGE" && echo "removed $STAGE"; }
trap cleanup EXIT
mkdir -p "$STAGE"/{hf,cache,tmp}

export APPTAINERENV_HF_HOME=/stage/hf APPTAINERENV_HF_HUB_OFFLINE=1 APPTAINERENV_TRANSFORMERS_OFFLINE=1
export APPTAINERENV_XDG_CACHE_HOME=/stage/cache APPTAINERENV_TMPDIR=/stage/tmp APPTAINERENV_PYTHONNOUSERSITE=1
export APPTAINERENV_MODEL=$MODEL APPTAINERENV_INPUT=/data/in.jsonl APPTAINERENV_OUTPUT=/data/out.jsonl
# transformers 5 otherwise fetches optimized GPU kernels from the Hugging Face Hub at load time, which offline mode refuses.
export APPTAINERENV_USE_HUB_KERNELS=0
export APPTAINERENV_BATCH=${BATCH:-16} APPTAINERENV_MAX_NEW_TOKENS=${MAX_NEW_TOKENS:-512}

# Keep the allocation's CUDA mask through --cleanenv, including multi-device lists.
if [[ -n ${CUDA_VISIBLE_DEVICES:-} ]]; then
  export APPTAINERENV_CUDA_VISIBLE_DEVICES="$CUDA_VISIBLE_DEVICES"
fi
module purge
module load apptainer
apptainer exec --nv --cleanenv --no-home \
  --bind "$MODEL_ROOT:$MODEL_ROOT:ro" --bind "$STAGE:/stage" \
  --bind "$INPUT:/data/in.jsonl:ro" --bind "$OUTPUT:/data/out.jsonl" --bind "$SCRIPT:/data/generate.py:ro" \
  "$SIF" python3 /data/generate.py
