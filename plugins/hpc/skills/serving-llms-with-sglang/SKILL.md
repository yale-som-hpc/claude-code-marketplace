---
name: serving-llms-with-sglang
description: Run your own SGLang server for one Slurm job on the Yale SOM HPC cluster from the shared container and model library, run your client against it, and stop. TRIGGER when choosing SGLang over vLLM, writing sbatch scripts for sglang.launch_server, choosing SGLang settings (context-length, mem-fraction-static, max-running-requests), running FP8 models on A100s, or debugging SGLang startup, port or out-of-memory problems on the cluster.
related:
  - running-ai-llm-models
  - serving-llms-with-vllm
  - storing-ai-llm-models
  - using-gpus
updated: 2026-12-31
---
# Serving LLMs with SGLang

SGLang does the same job as [vLLM](../serving-llms-with-vllm/SKILL.md): an OpenAI-compatible server for your own model. Choose it when throughput matters, especially for many prompts sharing a long prefix (a fixed instruction block, few-shot examples), structured output, or agent loops. A SOM project measured it 2–3× faster than vLLM on the same GPUs; api.som.chat runs on it. Choose vLLM instead for a model family SGLang does not support yet. Both start in about 2 minutes for a 4B model on an A100 (measured with the recipes here); large models take longer (~6 minutes for a 35B model). Try [api.som.chat](../running-ai-llm-models/SKILL.md) first.

## Good citizenship

- Server and client run in one job; the job ends when your client does. No idle servers.
- One GPU unless the weights do not fit. `--time` close to what you need. Never `--exclusive`.
- Each start costs minutes of GPU time, so put your work in one job instead of many small ones.
- Use the shared container and a library model; download nothing in the GPU job.

## One job: server, client, exit

Copy [`sglang-job.sbatch`](sglang-job.sbatch) and [`smoke.py`](../running-ai-llm-models/smoke.py), have a small environment with `openai` (`uv venv && uv pip install openai`), then:

```bash
mkdir -p logs
MODEL=/gpfs/project2/models/by-name/Qwen/Qwen3-4B sbatch sglang-job.sbatch                        # smoke test
MODEL=/gpfs/project2/models/by-name/Qwen/Qwen3-4B sbatch sglang-job.sbatch .venv/bin/python my_client.py
```

The recipe starts SGLang from the shared container on one A100, bound to `127.0.0.1` with a random API key read from a private file (never on the command line, where other users can see it with `ps`), waits until it can generate, runs your client, and stops. It also picks SGLang's second port (`--nccl-port`) explicitly, so two jobs on one node do not collide.

## Settings that matter

- **`--context-length`:** prompt plus output for your longest request, not the model's maximum.
- **`--mem-fraction-static`:** share of GPU memory for weights and the KV cache (the per-request memory). 0.85 is a safe start; lower it if you see out-of-memory during startup.
- **`max_tokens` in requests:** SGLang reserves room for every request's full `max_tokens`, not what it actually generates. A large fixed cap shrinks how many requests run at once and caused 502/503 errors in one SOM project. Ask for what you need; retry longer only on `"length"`.
- **`--max-running-requests`:** cap on concurrent requests. Leave the default until you measure.
- **`--reasoning-parser qwen3`** (Qwen3 hybrid models) separates reasoning from the answer. Copy parsers from the model card.
- **Prefix caching is on by default** (RadixAttention). Put fixed instructions first in every prompt.
- **FP8 models on an A100** (no native FP8): the recipe has a commented block (`SGLANG_FORCE_FP8_MARLIN=1`, `--attention-backend triton --kv-cache-dtype bfloat16`). An H100 runs them natively: `--partition=h100 --gres=gpu:h100:1`.

## Gotchas

- First start of a new version compiles kernels; allow up to ~30 minutes before calling it hung. The recipe keeps those caches in per-job `/local`.
- If you pick ports yourself, avoid the range just above `--port`: some SGLang modes use offsets from it.
- Readiness: the recipe waits on `/health_generate`, which answers only once the server can generate a token.
- Data-parallel (`--dp-size`) and multi-GPU (`--tp-size`) runs open more ports and need more checking; start with one GPU.

## Checklist

- [ ] api.som.chat tried first; vLLM considered for short jobs.
- [ ] Shared container; model path from `models.txt`.
- [ ] One A100 (H100 for FP8), bounded `--time`, no `--exclusive`.
- [ ] Requests set a modest `max_tokens`.
- [ ] `smoke.py` passes, then your client runs in the same job.

## Further reading

- [SGLang server arguments](https://docs.sglang.io/docs/advanced_features/server_arguments) and [structured outputs](https://docs.sglang.io/docs/advanced_features/structured_outputs).
