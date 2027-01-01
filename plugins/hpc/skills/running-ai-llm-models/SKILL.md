---
name: running-ai-llm-models
description: Choose how to run LLMs and other AI models on the Yale SOM HPC cluster — the shared api.som.chat API first, then vLLM, SGLang, transformers or llama.cpp in your own Slurm job — and write clients that retry, validate and cache well without wasting shared GPUs. TRIGGER when calling api.som.chat, deciding between inference engines (vLLM, SGLang, transformers, llama.cpp, Ollama), planning LLM batch work over a dataset, or writing an LLM client for the cluster.
related:
  - serving-llms-with-vllm
  - serving-llms-with-sglang
  - running-llms-with-transformers
  - running-gguf-models
  - storing-ai-llm-models
  - using-gpus
  - managing-jobs
updated: 2026-12-31
---
# Running AI/LLM models

Rule: use the shared API if its model is good enough. Run your own model only when you need a different model, settings the API does not offer, or volume it cannot give you. Then start the server, run your requests and stop, all in one job.

## Good citizenship

GPUs here are shared by everyone at SOM. Waste takes them from someone else.

- **API first.** api.som.chat already has a model loaded. Calling it needs no marginal GPU job and has zero start-up time because it's always running. It's often a good choice for classification, summarization, extraction, etc. You can use it agentically, mix it with other APIs (like OpenRouter, OpenAI), etc. A fronteir model can optimize prompts to help the API model excel. Use GPUs on the HPC only after trying the API. 
- **Measure before you size** when running your own model on the HPC GPUs. Run a brief experiments (10–100 examples, a few settings) and check the output. Iterate. Then size the full run from what you measured: GPU utilization (memory and processing), submission rate, time, etc.
- **Smallest GPU that fits**: RTX 8000 or A100 before H100; one GPU unless the model does not fit; `--time` a little above the measured time, not the partition maximum. Never `--exclusive`. Smaller cards can be great for audio, images, and DIY neural networks.
- **One job does the whole thing**: start the inference server, run the client, exit. The engine recipes stop the server when your client finishes. No server kept running "in case", no interactive GPU session while you write code. `scancel` jobs you no longer want.
- **Don't block on each request.** Blocking work will leave a GPU unutilized. Do CPU or I/O work in advance so GPU work can be batched. Use concurrency to saturate the GPU when you have it.
- **Send freely to the API, but honor `429`.** api.som.chat shares capacity between users and answers `429` with `Retry-After` backpressure to regulate QoS. 
- **Share what's shared**: models and images from `/gpfs/project2/models`, not private copies ([storing-ai-llm-models](../storing-ai-llm-models/SKILL.md)).
- **Use the recipes as written.** They keep the server private: a socket only your job can reach, plus a key. Don't open a port, and don't run models on login nodes.

## Running your own models on the HPC

Prefer [vLLM](https://github.com/vllm-project/vllm) or [SGLang](https://github.com/sgl-project/sglang), which are optmized for high-throughput research tasks. See ... Other options:

- **[Transformers](https://github.com/huggingface/transformers)** for low-level access to underlying models (hidden states, specific layers). (Log-probabilities are available in vLLM and SGLang.)
- **[llama.cpp](https://github.com/ggml-org/llama.cpp)** is a good fit for [GGUF models, CPU-only jobs and RTX 8000 GPUs](../running-gguf-models/SKILL.md).
- **[Ollama](https://github.com/ollama/ollama)** is convenient for trying a model on your laptop. On the cluster, use llama.cpp for the same GGUF model but prefer vLLM or SGLang.

## Weights and containers

- **Models:** check `/gpfs/project2/models/models.txt` first, and use the snapshot path it lists. Never download inside a GPU job. See [storing-ai-llm-models](../storing-ai-llm-models/SKILL.md).
- **Engines:** use the shared, pinned Apptainer images in `/gpfs/project2/models/containers/` (vLLM, SGLang, llama.cpp). Each one is a single file; you install nothing. Your own environment holds only your client (`openai`, `pydantic`, your code), about 4,000 files and 30 MB.
- **Why containers:** a GPU Python environment (torch, CUDA libraries, the engine) is about 90,000 files (the one behind api.som.chat). One per person per engine slows the shared filesystem for everyone and goes stale. A container image is one file, read-only, the same for everyone, and pinned to a version.

## The smoke test

[`smoke.py`](smoke.py) sends one authenticated request and fails unless the answer is complete. It reads `OPENAI_BASE_URL`, `OPENAI_API_KEY` and `MODEL_ID`, so it checks the API and every OpenAI-compatible server (vLLM, SGLang, llama.cpp). Run it before processing real data.

## api.som.chat

OpenAI-compatible, self-hosted on the cluster's GPUs. You need a personal API key, a Python environment with `openai`, and data that is approved for this service.

```bash
export OPENAI_BASE_URL=https://api.som.chat/v1
export OPENAI_API_KEY=$(cat ~/.config/som-api-key)    # wherever you saved it, mode 0600; never in code, notebooks, or logs
curl -fsS -H "Authorization: Bearer $OPENAI_API_KEY" "$OPENAI_BASE_URL/models"   # list model ids
export MODEL_ID=<one id from that list>               # choose explicitly; record it with the run date
.venv/bin/python smoke.py
```

- It is shared and enforces fairness itself: send as many concurrent requests as you need. When you are over your share it answers **429 with `Retry-After`**; wait that long, then continue.
- Call it from a CPU job or your laptop. Do not request a GPU to call an API.

## Client practices (API and your own server)

- **Set `max_tokens`** and check `finish_reason`. `"length"` means the answer was cut off: do not use or cache it.
- **Reasoning models** (Qwen3/Qwen4 and similar): for extraction and classification, turn thinking off with `extra_body={"chat_template_kwargs": {"enable_thinking": False}}`. Otherwise short budgets get spent on reasoning.
- **Structured output:** on servers that support it, pass `response_format={"type": "json_schema", "json_schema": {"name": ..., "schema": ...}}`, check the completion finished, and still validate locally (pydantic).
- **Sampling:** start from the model card's recommended settings and read a sample of outputs before a large run. (A Qwen3.6 run with `repetition_penalty=1.5` and thinking on produced unusable output for most of 32,000 requests.)
- **Retries:** retry only 408, 429, 5xx and timeouts; honor `Retry-After`; capped exponential backoff with jitter; a maximum number of attempts. Set `max_retries=0` on the SDK client so you do not retry twice.
- **Concurrency:** a pool of workers (threads or an asyncio semaphore), not a blocking loop and not one task per row. Raise the pool size while throughput rises; on the API, 429s tell you when to back off.
- **Cache validated results** keyed by model, model revision if known, prompt version, input, settings and schema. Reruns become free and identical. Store them in one SQLite or Parquet file, not one file per request (a million small files slows GPFS for everyone).
- **Fixed instructions first, varying input last** in every prompt, so the server's prefix cache helps.
- **Reproducibility:** outputs can differ slightly across batch sizes, server versions and GPU types even at temperature 0 (we measured 1–3% of lines). Record model, revision, engine and version, GPU type and sampling settings with results.

## GPUs

- **H100 80 GB** (`--partition=h100 --gres=gpu:h100:1`): FP8 models and the largest models.
- **A100 40 or 80 GB** (`--partition=gpunormal --gres=gpu:a100:1`): vLLM and SGLang; BF16 models up to about 14B (40 GB) or 30B (80 GB) on one GPU.
- **RTX 8000 48 GB, older** (`--partition=gpunormal --gres=gpu:rtx8000:1`, nodes c001–c008): llama.cpp, and transformers in float16. Not vLLM, which fails on the first request. No bfloat16.

Weights need roughly 2 GB per billion parameters in BF16, 1 GB in FP8, 0.5–0.6 GB at 4-bit, plus room for the KV cache (the per-request memory a server keeps).

## Gotchas

- Nothing restarts a job that dies (there is no `scrontab` here). Make clients resumable from their result cache.
- Do not run real inference on login nodes or laptops; an unbounded local batch once froze a laptop.
- If one node keeps failing to start GPU jobs, `--exclude` it and tell HPC support.

## Checklist

- [ ] Tried api.som.chat first, or have a reason not to.
- [ ] Software chosen from the table; the shared container and a library model used where possible.
- [ ] Short experiments run first; GPU, memory and `--time` sized from what they measured.
- [ ] One job: server, client, exit. Smallest GPU that fits; no `--exclusive`.
- [ ] `smoke.py` passes before real data.
- [ ] Client sets `max_tokens`, checks `finish_reason`, retries 429/5xx with `Retry-After`, sends requests concurrently, validated packed cache.
- [ ] Model, revision, engine version, GPU type and sampling recorded with results.

## Further reading

- [OpenAI Python client](https://github.com/openai/openai-python) — works with the API and every server here.
