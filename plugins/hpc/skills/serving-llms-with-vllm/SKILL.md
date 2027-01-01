---
name: serving-llms-with-vllm
description: Run your own vLLM server for one Slurm job on the Yale SOM HPC cluster from the shared container and model library, run your client against it, and stop. TRIGGER when writing sbatch scripts for vllm serve, choosing vLLM settings (max-model-len, gpu-memory-utilization, max-num-seqs, tensor parallel), or debugging vLLM startup, out-of-memory or first-request failures on the cluster.
related:
  - using-som-llm-api
  - running-ai-llm-models
  - serving-llms-with-sglang
  - storing-ai-llm-models
  - using-gpus
updated: 2027-01-01
---
# Serving LLMs with vLLM

Try [api.som.chat](../using-som-llm-api/SKILL.md) first. Use vLLM to run your own model over a dataset. This recipe starts a chat server for one GPU job. For a large run, compare [SGLang](../serving-llms-with-sglang/SKILL.md) on the same rows.

## Good citizenship

- The recipe runs server and client in one job and stops when the client ends. Keep it that way: no idle servers, no interactive GPU sessions while you write code.
- One GPU unless the weights do not fit. `--time` close to what you need. Never `--exclusive`.
- Use the shared container and a library model. Download nothing in the GPU job.
- Test on 100 inputs before the full run, and size `--time` from that.

## One job: server, client, exit

Submit [`vllm-job.sbatch`](vllm-job.sbatch) with a snapshot path from `/gpfs/project2/models/models.txt`. Copy [`smoke.py`](../running-ai-llm-models/smoke.py) next to it, and have a small environment with `openai` (`uv venv && uv pip install openai`).

```bash
mkdir -p logs
MODEL=/gpfs/project2/models/by-name/Qwen/Qwen3-4B sbatch vllm-job.sbatch
# once smoke.py passes, run your own client:
MODEL=/gpfs/project2/models/by-name/Qwen/Qwen3-4B sbatch vllm-job.sbatch .venv/bin/python my_client.py
```

The script starts one A100 server and runs **either** the smoke test or the command after the script name. Copy the socket transport from [smoke.py](../running-ai-llm-models/smoke.py) into your client. The SDK needs it to use `LLM_SOCKET`. Keep the socket private because some vLLM routes skip key checks.

Need a different vLLM version? Build it once on a CPU node (see [storing-ai-llm-models](../storing-ai-llm-models/SKILL.md#containers)), pass `SIF=`, and never resolve `:latest` or `:nightly` at job time.

## Settings that matter

- **`--max-model-len`:** prompt plus output for your longest request, not the model's maximum. Longer context uses more GPU memory per request.
- **`--gpu-memory-utilization`:** the recipe starts at 0.88. Lower it if startup runs out of memory.
- **`--max-num-seqs`:** maximum sequences per scheduling step. Increase it only if you have enough requests in flight and throughput improves.
- **`--enable-prefix-caching`:** helps when prompts share a long prefix (put fixed instructions first).
- **Reasoning and tool-call parsers** must match the model family; copy them from the model card's vLLM command.
- **FP8 checkpoints.** For native FP8 on this cluster use H100s (`--partition=h100 --gres=gpu:h100:1`). On an A100, prefer a BF16 model.
- **Output budget.** Check for truncated responses. Increase `max_tokens` selectively and allow room in the context window.
- Flags change between versions: check `vllm serve --help` inside the pinned container.

## Gotchas

- Use A100 or H100 for this recipe. On an RTX 8000 we saw a FlashInfer failure on the first request. Try [llama.cpp](../running-gguf-models/SKILL.md) there.
- First start of a new version compiles GPU kernels; allow up to ~30 minutes before calling it hung.
- Old `pip install --user` packages in `~/.local` can override a container's libraries. `--cleanenv` plus `PYTHONNOUSERSITE=1` (both in the recipe) prevent it.
- Never pass the shared library as `--download-dir`: vLLM takes a lock there even to read.

## Using your own weights

Set `MODEL` to the absolute model path and export `MODEL_ROOT` as the directory containing the entire cache, including linked blobs. See [storing models](../storing-ai-llm-models/SKILL.md#models-you-download-yourself). Prepare everything on CPU before submitting.

## Further reading

- [vLLM `serve` arguments](https://docs.vllm.ai/en/stable/cli/serve/) and [structured outputs](https://docs.vllm.ai/en/stable/features/structured_outputs/).
- [Apptainer GPU support](https://apptainer.org/docs/user/latest/gpu.html).
