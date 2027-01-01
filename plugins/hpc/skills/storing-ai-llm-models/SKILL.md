---
name: storing-ai-llm-models
description: Find, use, and store AI/LLM model weights and inference container images on the Yale SOM HPC cluster without duplicate downloads or Python environment sprawl. TRIGGER when downloading Hugging Face models or GGUF files on the cluster, setting HF_HOME/HF_HUB_CACHE, choosing where model weights live, pointing vLLM/SGLang/transformers/llama.cpp at weights, building or choosing Apptainer images for inference, or cleaning up model, pip, uv or container caches.
related:
  - running-ai-llm-models
  - using-the-filesystem
  - using-gpus
  - installing-software
updated: 2027-01-01
---
# Storing AI/LLM models

Rule: check the shared model library before downloading. Download only what is not there, once, on a CPU node, pinned to a revision, and run GPU jobs offline. Run engines from the shared container images instead of installing them.

Model weights are big (a 35B-parameter model is ~35–70 GB). Ten people downloading the same model wastes hundreds of GB and fills scratch, which is purged.

## The shared library: `/gpfs/project2/models`

```bash
cat /gpfs/project2/models/models.txt
```

Each line lists the Hugging Face repo, the exact revision, format, size, license, the snapshot path to use, and which loaders were tested with it. Use that path as given. If the file is missing or you cannot read it, or your model is not listed, ask HPC support or download your own copy (below). Gated models such as Llama and Gemma are not in the library: they need your own Hugging Face approval.

## Using a library model

Use the snapshot path and tested loader listed in `models.txt`. For example, copy the [vLLM recipe](../serving-llms-with-vllm/SKILL.md) and its smoke client, then submit from your prepared project directory.

```bash
mkdir -p logs
MODEL=/gpfs/project2/models/by-name/Qwen/Qwen3-4B sbatch vllm-job.sbatch
```

- For a paper, record the exact revision. A friendly name can change.
- If a model needs `trust_remote_code=True` (`models.txt` says so), enable it only for that model, never globally. It runs Python shipped with the model.
- To load by repo name (`"Qwen/Qwen3-4B"`) instead, set this in the job before Python starts, not in `~/.bashrc`:

  ```bash
  export HF_HUB_CACHE=/gpfs/project2/models/hub HF_HUB_OFFLINE=1
  ```

  Offline lookup needs the requested revision or a matching cached reference; anything else fails instead of downloading. Leave `HF_HOME` alone: it holds your Hugging Face token and other personal caches.
- vLLM and SGLang: never pass the library as `--download-dir`. They write a lock file there, and you cannot.
- llama.cpp: `llama-server -m <path to .gguf>` (first shard of split files; `--mmproj` for vision models).
- Ollama is not recommended on the cluster (see [running-ai-llm-models](../running-ai-llm-models/SKILL.md)); it also copies every model into its own store. Use llama.cpp with the library's GGUF file.

## Models you download yourself

Pick a durable directory you own. Not the default `~/.cache/huggingface`, and not scratch for anything you will reuse:

```text
/gpfs/project/<project>/models/hub      models for a project (durable)
/gpfs/scratch60/$USER/hf/hub            one-off experiments (purged after ~60 days without access)
```

Save this as `hf-download.sbatch`. Choose a project directory you can write to. Use a private directory for gated models.

```bash
#!/bin/bash
#SBATCH --job-name=hf-download
#SBATCH --partition=cpunormal,default_queue
#SBATCH --cpus-per-task=2
#SBATCH --mem=4G
#SBATCH --time=04:00:00
#SBATCH --output=logs/%x_%j.out
set -euo pipefail
umask 077
unset HF_HUB_OFFLINE
[[ ${REV:-} =~ ^[[:xdigit:]]{40}$ ]] || { echo "Set REV to a full 40-character commit SHA"; exit 1; }
export HF_HUB_CACHE="${MODEL_ROOT:?Set MODEL_ROOT to your cache directory}"
mkdir -p "$HF_HUB_CACHE"
uvx --from huggingface_hub hf download "$REPO" --revision "$REV"   # prints the snapshot path
```

```bash
mkdir -p logs
export MODEL_ROOT=/gpfs/project/myproject/models/hub  # edit this
export REPO=Qwen/Qwen3-4B  # replace with the model you need
read -r -p "Full commit SHA from the model history: " REV
export REV
sbatch hf-download.sbatch
```

Once the CPU job succeeds, pass the snapshot directory as `MODEL`. Export `MODEL_ROOT` too so the recipes mount the whole cache read-only, including the blobs that the snapshot links to. For example, in the same shell with the vLLM recipe ready:

```bash
MODEL="$MODEL_ROOT/models--${REPO//\//--}/snapshots/$REV" sbatch vllm-job.sbatch
```

For gated models, read `HF_TOKEN` from a private 0600 file inside the download job only. Never write a token into the script.

Download the whole snapshot. Repos often include custom code, tokenizer `.model` files and configs that a narrow `--include` filter would miss. The exception is GGUF repos, which hold one file per quantization: download only the one you need, e.g. `--include "*Q4_K_M.gguf"`.

Never download inside a GPU job: the GPU sits idle while you wait.

## Sharing with your team

Share only openly licensed weights, in a dedicated project directory owned by your team's group. Use `umask 027` in place of `umask 077` in the download job for shared open weights, then check a colleague can read both the snapshot directory and the files its links point to. Snapshot files are links into `blobs/`, and recent `huggingface_hub` versions add a cache-wide `hub/blobs/` store as well, so give each team a separate cache root and keep its entire link tree together. Keep gated downloads private.

If a model would help more than your team, ask HPC support to add it to `/gpfs/project2/models` instead of keeping a second copy.

## Containers

Engines (vLLM, SGLang, llama.cpp) run from pinned Apptainer images, so nobody needs a ~90,000-file Python environment per engine:

```bash
ls /gpfs/project2/models/containers/     # e.g. vllm-openai-v0.36.0.sif, sglang-v1.0.1.sif, llama.cpp-server-cuda12-b13849.sif
```

The engine skills' job scripts use these by default. Your own environment then holds only your client code and `openai`.

If you need a version that is not there, build it once on a CPU node into your project directory (not the login node, not a GPU job), and pin the tag; never resolve `:latest` or `:nightly` at job time:

```bash
# Inside a CPU job. Check df -h /local for at least 40 GB free.
set -euo pipefail
module load apptainer
DEST=/gpfs/project/myproject/containers  # edit this
mkdir -p "$DEST"
BUILD=$(mktemp -d "/local/$USER-apptainer.XXXXXX")
trap 'rm -rf -- "$BUILD"' EXIT
export APPTAINER_TMPDIR=$BUILD APPTAINER_CACHEDIR=$BUILD/cache
export APPTAINER_CONFIGDIR=$BUILD/config
mkdir -p "$APPTAINER_CACHEDIR" "$APPTAINER_CONFIGDIR"
IMAGE="$DEST/vllm-openai-v0.36.0.sif"
[[ ! -e $IMAGE ]] || { echo "Choose a new image name"; exit 1; }
apptainer build "$BUILD/vllm.sif" docker://vllm/vllm-openai:v0.36.0
mv -n "$BUILD/vllm.sif" "$IMAGE"
```

- Build one image at a time. A private config directory also avoids stale registry logins for public images.
- If others would use your image, ask HPC support to add it to the shared directory.

## Housekeeping

- Check the size first: `hf download "$REPO" --revision "$REV" --dry-run`, or the model page.
- Look before downloading: `models.txt`, then your own caches.
- Review your own cache with `uvx --from huggingface_hub hf cache ls --cache-dir "$MODEL_ROOT"`. Preview removals with `uvx --from huggingface_hub hf cache rm "$TARGET" --cache-dir "$MODEL_ROOT" --dry-run` after setting `TARGET` to an unused revision. Leave shared caches alone.
- Avoid `du` or `find` across GPFS. Check your own caches. Use `uv cache prune` for unused uv entries and `apptainer cache list` to review image layers. The recipes put temporary engine caches in per-job `/local`.

## Further reading

- [Hugging Face cache layout](https://huggingface.co/docs/huggingface_hub/en/guides/manage-cache), [environment variables](https://huggingface.co/docs/huggingface_hub/package_reference/environment_variables), [`hf` CLI](https://huggingface.co/docs/huggingface_hub/en/package_reference/cli).
- [YCRC shared LLM cache on Hopper](https://docs.ycrc.yale.edu/clusters/hopper/) — the same idea on another Yale cluster.
- [Apptainer build](https://apptainer.org/docs/user/latest/build_a_container.html), [uv cache](https://docs.astral.sh/uv/concepts/cache/), [llama.cpp multimodal](https://github.com/ggml-org/llama.cpp/blob/master/docs/multimodal.md).
