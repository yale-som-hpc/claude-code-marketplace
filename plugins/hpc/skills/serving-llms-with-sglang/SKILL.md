---
name: serving-llms-with-sglang
description: Run your own SGLang server for one Slurm job on the Yale SOM HPC cluster from the shared container and model library, run your client against it, and stop. TRIGGER when choosing SGLang over vLLM, writing sbatch scripts for sglang.launch_server, choosing SGLang settings (context-length, mem-fraction-static, max-running-requests), or debugging SGLang startup, port or out-of-memory problems on the cluster.
related:
  - using-som-llm-api
  - running-ai-llm-models
  - serving-llms-with-vllm
  - storing-ai-llm-models
  - using-gpus
updated: 2027-01-01
---
# Serving LLMs with SGLang

Try [api.som.chat](../using-som-llm-api/SKILL.md) first. Use SGLang for bulk inference, especially when many prompts share instructions or examples. Compare [vLLM](../serving-llms-with-vllm/SKILL.md) on your own data. Measure usable answers per minute, including startup for short jobs.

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

Run the smoke test first. The second command replaces it with your own client. Use `OpenAI()` to pick up the connection settings supplied by the script.

The server listens on loopback, which other users on the node can reach. Keep the random key in the private config file. The script checks that unauthenticated model listing fails and authenticated listing succeeds. It requests file-based rendezvous for the single GPU. Verify listeners before using a new image.

## Settings that matter

- **`--context-length`:** prompt plus output for your longest request, not the model's maximum.
- **`--mem-fraction-static`:** share of GPU memory for weights and the KV cache (the per-request memory). 0.85 is a safe start; lower it if you see out-of-memory during startup.
- **`max_tokens`** can affect how many requests the scheduler admits. Try a realistic budget and check for truncation before increasing it.
- **`--max-running-requests`:** cap on concurrent requests. Leave the default until you measure.
- **`--reasoning-parser qwen3`** (Qwen3 hybrid models) separates reasoning from the answer. Copy parsers from the model card.
- **Prefix caching is on by default** (RadixAttention). Put fixed instructions first in every prompt.
- **FP8 models.** Prefer an H100 for native FP8. Check that the model and its KV cache fit.

## Gotchas

- First start of a new version compiles kernels; allow up to ~30 minutes before calling it hung. Keep `SGLANG_JIT_CACHE_DIR` under per-job `/local`. Without it, this image tried to write under the hidden home directory.
- If you pick ports yourself, avoid the range just above `--port`: some SGLang modes use offsets from it.
- Readiness: the recipe waits on `/health_generate`, which answers only once the server can generate a token.
- Data-parallel (`--dp-size`) and multi-GPU (`--tp-size`) runs open more ports and need more checking; start with one GPU.

## Using your own weights

Set `MODEL` to the absolute model path and export `MODEL_ROOT` as the directory containing the entire cache, including linked blobs. See [storing models](../storing-ai-llm-models/SKILL.md#models-you-download-yourself). Prepare everything on CPU before submitting.

## Further reading

- [SGLang server arguments](https://docs.sglang.ai/advanced_features/server_arguments.html) and [structured outputs](https://docs.sglang.ai/advanced_features/structured_outputs.html).
