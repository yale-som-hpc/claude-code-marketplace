---
name: running-gguf-models
description: Run quantized GGUF models with llama.cpp's llama-server on the Yale SOM HPC cluster, on a GPU (including the older RTX 8000s) or CPU only, in one Slurm job from the shared container. TRIGGER when a model is only available as GGUF, using llama.cpp or llama-server, choosing a quantization (Q4_K_M, Q8_0), running an LLM without a GPU, or asked to use Ollama on the cluster.
related:
  - using-som-llm-api
  - running-ai-llm-models
  - serving-llms-with-vllm
  - storing-ai-llm-models
updated: 2027-01-01
---
# Running GGUF models with llama.cpp

Try [api.som.chat](../using-som-llm-api/SKILL.md) first. Use llama.cpp for GGUF models, CPU jobs and older RTX 8000 GPUs. GGUF can hold full-precision or quantized weights in one file or several shards. For a laptop model you tried in Ollama, use the same GGUF weights with this recipe on the cluster.

## Good citizenship

- Server and client run in one job; the job ends when your client does.
- Consider CPU first for small models and light use: CPU nodes are plentiful and GPUs are not.
- One GPU at most; `--time` close to what you need; never `--exclusive`.
- Download only the quantization you need, not the whole repo (see [storing-ai-llm-models](../storing-ai-llm-models/SKILL.md)).

## One job: server, client, exit

Copy [`llama-server-job.sbatch`](llama-server-job.sbatch) and [`smoke.py`](../running-ai-llm-models/smoke.py), install the client on CPU (`uv venv && uv pip install openai`), then:

```bash
mkdir -p logs
G=/gpfs/project2/models/by-name/Qwen/Qwen3-4B-GGUF/Qwen3-4B-Q4_K_M.gguf
MODEL=$G sbatch llama-server-job.sbatch                                   # one RTX 8000
MODEL=$G sbatch --partition=cpunormal,default_queue --gres=none --cpus-per-task=16 \
  llama-server-job.sbatch                                                 # CPU only
MODEL=$G sbatch llama-server-job.sbatch .venv/bin/python my_client.py     # your client
```

The first two commands run the smoke test on different hardware. Choose one. The third runs your own client on GPU instead. Copy the `LLM_SOCKET` transport from `smoke.py` for the private Unix socket. Both modes use your Slurm CPU allocation for `--threads`.

## Settings that matter

- **Quantization.** Start with `Q4_K_M`. Compare a larger quantization on the same examples if quality suffers.
- **`-c`:** context length in tokens, shared by concurrent requests. Set it to what you need.
- **`-ngl`:** layers on the GPU. The recipe puts all of them there; lower it only if the model does not fit.
- **`--threads`**: the recipe uses your `--cpus-per-task`.
- **`--jinja`** uses the model's own chat template; keep it.
- **Split files** (`...-00001-of-00003.gguf`): point `MODEL` at the first one.

## Gotchas

- CPU generation is slow for long outputs: measure 20 requests before planning a large run.
- Use the CUDA 12 image. The CUDA 13 llama.cpp image fails on this cluster's driver (`PTX was compiled with an unsupported toolchain`).
- Vision models need a separate projector file (`--mmproj`).

## Using your own weights

Set `MODEL` to the absolute model path and export `MODEL_ROOT` as the directory containing the entire cache, including linked blobs. See [storing models](../storing-ai-llm-models/SKILL.md#models-you-download-yourself). Prepare everything on CPU before submitting.

## Further reading

- [llama-server README](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md).
