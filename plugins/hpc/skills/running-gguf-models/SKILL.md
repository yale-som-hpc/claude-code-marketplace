---
name: running-gguf-models
description: Run quantized GGUF models with llama.cpp's llama-server on the Yale SOM HPC cluster, on a GPU (including the older RTX 8000s) or CPU only, in one Slurm job from the shared container. TRIGGER when a model is only available as GGUF, using llama.cpp or llama-server, choosing a quantization (Q4_K_M, Q8_0), running an LLM without a GPU, or asked to use Ollama on the cluster.
related:
  - running-ai-llm-models
  - serving-llms-with-vllm
  - storing-ai-llm-models
updated: 2026-12-31
---
# Running GGUF models with llama.cpp

GGUF is a single-file format for quantized models (weights stored in 4–8 bits instead of 16), mostly used with llama.cpp. Choose this route when the model you want is only published as GGUF, when you have no A100/H100 (llama.cpp also runs on the RTX 8000s and on CPU), or for a small footprint. For full-precision models on an A100 or H100, [vLLM](../serving-llms-with-vllm/SKILL.md) or [SGLang](../serving-llms-with-sglang/SKILL.md) is much faster. Try [api.som.chat](../running-ai-llm-models/SKILL.md) first.

Ollama wraps llama.cpp and is fine on a laptop. Do not use it on the cluster: its server has no API key (anyone on the node can use it), it copies every model into its own store, and it runs a background daemon. Use this recipe with the same GGUF file.

## Good citizenship

- Server and client run in one job; the job ends when your client does.
- Consider CPU first for small models and light use: CPU nodes are plentiful and GPUs are not.
- One GPU at most; `--time` close to what you need; never `--exclusive`.
- Download only the quantization you need, not the whole repo (see [storing-ai-llm-models](../storing-ai-llm-models/SKILL.md)).

## One job: server, client, exit

Copy [`llama-server-job.sbatch`](llama-server-job.sbatch) and [`smoke.py`](../running-ai-llm-models/smoke.py), have a small environment with `openai`, then:

```bash
mkdir -p logs
G=/gpfs/project2/models/by-name/Qwen/Qwen3-4B-GGUF/Qwen3-4B-Q4_K_M.gguf
MODEL=$G sbatch llama-server-job.sbatch                                   # one RTX 8000
MODEL=$G sbatch --partition=cpunormal,default_queue --gres=none --cpus-per-task=16 \
  llama-server-job.sbatch                                                 # CPU only
MODEL=$G sbatch llama-server-job.sbatch .venv/bin/python my_client.py     # your client
```

The script asks for an RTX 8000 by default: these older GPUs suit llama.cpp and leave A100s and H100s for vLLM and SGLang. It uses the GPU container when the job has a GPU and the CPU container otherwise. A 4B Q4_K_M model answered within 2 minutes of submission on an RTX 8000 and within seconds on 16 CPU cores. The server listens on a Unix socket in a private per-job directory, not a network port, and needs a random API key; your client reaches it through `LLM_SOCKET` (see `smoke.py`).

## Settings that matter

- **Quantization:** `Q4_K_M` is the usual balance of size and quality; `Q8_0` is close to full quality at twice the size. Lower than 4 bits loses noticeable quality.
- **`-c`:** context length in tokens, shared by concurrent requests. Set it to what you need.
- **`-ngl`:** layers on the GPU. The recipe puts all of them there; lower it only if the model does not fit.
- **`--threads`** on CPU: the recipe uses your `--cpus-per-task`.
- **`--jinja`** uses the model's own chat template; keep it.
- **Split files** (`...-00001-of-00003.gguf`): point `MODEL` at the first one.

## Gotchas

- CPU generation is slow for long outputs: measure 20 requests before planning a large run.
- Use the CUDA 12 image. The CUDA 13 llama.cpp image fails on this cluster's driver (`PTX was compiled with an unsupported toolchain`).
- Vision models need a separate projector file (`--mmproj`).

## Checklist

- [ ] api.som.chat tried first; vLLM/SGLang considered if the model exists in full precision and you have an A100/H100.
- [ ] One quantization downloaded, or a library file used.
- [ ] CPU job if the model is small enough.
- [ ] `smoke.py` passes, then your client runs in the same job.

## Further reading

- [llama-server README](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md).
