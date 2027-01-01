---
name: storing-ai-llm-models
description: Find, use, and store AI/LLM model weights and inference container images on the Yale SOM HPC cluster without duplicate downloads or Python environment sprawl. TRIGGER when downloading Hugging Face models or GGUF files on the cluster, setting HF_HOME/HF_HUB_CACHE, choosing where model weights live, pointing vLLM/SGLang/transformers/llama.cpp at weights, building or choosing Apptainer images for inference, or cleaning up model, pip, uv or container caches.
related:
  - running-ai-llm-models
  - using-the-filesystem
  - using-gpus
  - installing-software
updated: 2026-12-31
---
# Storing AI/LLM models

Rule: check the shared model library before downloading. Download only what is not there, once, on a CPU node, pinned to a revision, and run GPU jobs offline. Run engines from the shared container images instead of installing them.

Model weights are big (a 35B-parameter model is ~35–70 GB). Ten people downloading the same model wastes terabytes and fills scratch, which is purged.

## The shared library: `/gpfs/project2/models`

```bash
cat /gpfs/project2/models/models.txt
```

Each line lists the Hugging Face repo, the exact revision, format, size, license, the snapshot path to use, and which loaders were tested with it. Use that path as given. If the file is missing or you cannot read it, or your model is not listed, ask HPC support or download your own copy (below). Gated models such as Llama and Gemma are not in the library: they need your own Hugging Face approval.

## Using a library model

Pass the snapshot path from `models.txt` to your tool. Paths work with any loader and need no environment setup.

```bash
MODEL=/gpfs/project2/models/by-name/Qwen/Qwen3-4B    # from models.txt
vllm serve "$MODEL" --served-model-name model ...
```

```python
from transformers import AutoModelForCausalLM, AutoTokenizer
M = "/gpfs/project2/models/by-name/Qwen/Qwen3-4B"
tok = AutoTokenizer.from_pretrained(M)
model = AutoModelForCausalLM.from_pretrained(M, torch_dtype="auto", device_map="cuda")
```

- Check `models.txt` says your loader was tested and the format suits your GPU (FP8 checkpoints are for H100s).
- If a model needs `trust_remote_code=True` (`models.txt` says so), enable it only for that model, never globally. It runs Python shipped with the model.
- To load by repo name (`"Qwen/Qwen3-4B"`) instead, set this in the job before Python starts, not in `~/.bashrc`:

  ```bash
  export HF_HUB_CACHE=/gpfs/project2/models/hub HF_HUB_OFFLINE=1
  ```

  Offline lookup then finds only what the library has; anything else fails instead of downloading. Leave `HF_HOME` alone: it holds your Hugging Face token and other personal caches.
- vLLM and SGLang: never pass the library as `--download-dir`. They write a lock file there, and you cannot.
- llama.cpp: `llama-server -m <path to .gguf>` (first shard of split files; `--mmproj` for vision models).
- Ollama is not recommended on the cluster (see [running-ai-llm-models](../running-ai-llm-models/SKILL.md)); it also copies every model into its own store. Use llama.cpp with the library's GGUF file.

## Models you download yourself

Pick a durable directory you own. Not the default `~/.cache/huggingface`, and not scratch for anything you will reuse:

```text
/gpfs/project/<project>/models/hub      models for a project (durable)
/gpfs/scratch60/$USER/hf/hub            one-off experiments (purged after ~60 days without access)
```

Download on a CPU node, pinned to a full commit SHA (copy it from the model's "Files and versions" → history page on huggingface.co):

```bash
#!/bin/bash
#SBATCH --job-name=hf-download
#SBATCH --partition=cpunormal,default_queue
#SBATCH --cpus-per-task=2
#SBATCH --mem=4G
#SBATCH --time=04:00:00
#SBATCH --output=logs/%x_%j.out
set -euo pipefail
unset HF_HUB_OFFLINE
[[ ${REV:-} =~ ^[[:xdigit:]]{40}$ ]] || { echo "Set REV to a full 40-character commit SHA"; exit 1; }
export HF_HUB_CACHE=/gpfs/project/myproject/models/hub
uvx --from huggingface_hub hf download "$REPO" --revision "$REV"   # prints the snapshot path
```

```bash
mkdir -p logs
REPO=Qwen/Qwen3-4B REV=<full sha> sbatch hf-download.sbatch
```

The job log ends with `path: <snapshot directory>`. Use it as `MODEL` in GPU jobs; it pins the exact version and needs no network. For gated models, export `HF_TOKEN` from a 0600 file inside the job; never write the token into the script.

Download the whole snapshot. Repos often include custom code, tokenizer `.model` files and configs that a narrow `--include` filter would miss. The exception is GGUF repos, which hold one file per quantization: download only the one you need, e.g. `--include "*Q4_K_M.gguf"`.

Never download inside a GPU job: the GPU sits idle while you wait.

## Sharing with your team

Share only openly licensed weights, in a dedicated project directory owned by your team's group. Use `umask 027` before downloading (group can read, nobody else, nobody but you writes), then check a colleague can read both the snapshot directory and the files its links point to. Snapshot files are links into `blobs/`, and recent `huggingface_hub` versions add a cache-wide `hub/blobs/` store as well, so share and move the whole `hub/` directory, never a single `models--*` folder. Keep gated downloads private.

If a model would help more than your team, ask HPC support to add it to `/gpfs/project2/models` instead of keeping a second copy.

## Containers

Engines (vLLM, SGLang, llama.cpp) run from pinned Apptainer images, so nobody needs a ~90,000-file Python environment per engine:

```bash
ls /gpfs/project2/models/containers/     # e.g. vllm-openai-v0.36.0.sif, sglang-v1.0.1.sif, llama.cpp-server-cuda12-b13849.sif
```

The engine skills' job scripts use these by default. Your own environment then holds only your client code and `openai`.

If you need a version that is not there, build it once on a CPU node into your project directory (not the login node, not a GPU job), and pin the tag; never resolve `:latest` or `:nightly` at job time:

```bash
# in a CPU job; check `df -h /local` has ~40 GB free
module load apptainer
BUILD=$(mktemp -d "/local/$USER-apptainer.XXXX")
export APPTAINER_TMPDIR=$BUILD APPTAINER_CACHEDIR=$BUILD/cache
apptainer build "$BUILD/vllm.sif" docker://vllm/vllm-openai:v0.36.0
mv "$BUILD/vllm.sif" /gpfs/project/myproject/containers/vllm-openai-v0.36.0.sif
rm -rf "$BUILD"
```

- Build one image at a time. Concurrent builds share a cache file in your home directory and can corrupt it (`panic: misplaced bucket header`).
- A `403 Forbidden` from a public registry (ghcr.io) can come from an old stored registry login. `export APPTAINER_CONFIGDIR=$BUILD/config` for the build ignores it.
- If others would use your image, ask HPC support to add it to the shared directory.

## Housekeeping

- Check the size first: `hf download "$REPO" --revision "$REV" --dry-run`, or the model page.
- Look before downloading: `models.txt`, then your own caches.
- Review your own cache with `HF_HUB_CACHE=<your cache> hf cache ls`. Preview deletions with `hf cache rm <target> --dry-run`, then run without `--dry-run`.
- Do not run `du` or `find` across whole GPFS trees to find models; look in specific cache directories.

Python and container caches grow silently in your home directory. Check and clear them (in a CPU job if large):

```bash
du -sh ~/.cache/* 2>/dev/null | sort -h | tail     # your own cache directory only
uv cache prune            # unused uv entries;  uv cache clean  removes everything
pip cache purge
apptainer cache clean -f  # image layers from pulls and builds
conda clean --all         # if you use conda
```

- Kernel caches left by running engines outside containers (`~/.cache/flashinfer`, `deep_gemm`, `torch`, `triton`, `vllm`) are rebuilt on demand; delete them when you stop using that setup. The container recipes put these in per-job `/local` instead.
- Delete project `.venv` directories you no longer use; `uv sync` recreates them from `uv.lock`.
- uv copies files instead of linking when its cache and your `.venv` are on different filesystems. Keep `UV_CACHE_DIR` on the same filesystem as your projects, or accept the copies and prune.

## Checklist

- [ ] Checked `/gpfs/project2/models/models.txt` first.
- [ ] Using a snapshot path (or `HF_HUB_CACHE` + `HF_HUB_OFFLINE=1` set inside the job).
- [ ] Own downloads: durable directory, CPU node, full commit SHA.
- [ ] GPU job downloads nothing.
- [ ] `HF_HOME` and tokens stay personal.
- [ ] Engines run from a pinned container, preferably the shared one; caches pruned.
- [ ] Gated models not copied anywhere others can read.

## Further reading

- [Hugging Face cache layout](https://huggingface.co/docs/huggingface_hub/en/guides/manage-cache), [environment variables](https://huggingface.co/docs/huggingface_hub/package_reference/environment_variables), [`hf` CLI](https://huggingface.co/docs/huggingface_hub/en/package_reference/cli).
- [YCRC shared LLM cache on Hopper](https://docs.ycrc.yale.edu/clusters/hopper/) — the same idea on another Yale cluster.
- [Apptainer build](https://apptainer.org/docs/user/latest/build_a_container.html), [uv cache](https://docs.astral.sh/uv/concepts/cache/), [llama.cpp multimodal](https://github.com/ggml-org/llama.cpp/blob/master/docs/multimodal.md).
