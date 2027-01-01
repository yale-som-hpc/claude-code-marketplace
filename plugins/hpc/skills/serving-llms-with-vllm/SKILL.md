---
name: serving-llms-with-vllm
description: Run your own vLLM server for one Slurm job on the Yale SOM HPC cluster from the shared container and model library, run your client against it, and stop. TRIGGER when writing sbatch scripts for vllm serve, choosing vLLM settings (max-model-len, gpu-memory-utilization, max-num-seqs, tensor parallel), or debugging vLLM startup, out-of-memory or first-request failures on the cluster.
related:
  - running-ai-llm-models
  - serving-llms-with-sglang
  - storing-ai-llm-models
  - using-gpus
updated: 2026-12-31
---
# Serving LLMs with vLLM

vLLM is the default engine when you need your own model: it supports the most model families (text, vision/OCR, embeddings), serves the OpenAI API, and does structured output and LoRA. Try [api.som.chat](../running-ai-llm-models/SKILL.md) first; compare [SGLang](../serving-llms-with-sglang/SKILL.md) if throughput matters.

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
MODEL=... CLIENT=".venv/bin/python my_client.py" sbatch vllm-job.sbatch
```

It starts vLLM from the shared container on one A100, listening on a Unix socket in a private per-job directory with a random API key, waits for `/health`, runs your client, and stops the server when the client ends (about 2 minutes to ready for a 4B model). Your client connects through `LLM_SOCKET`; [`smoke.py`](../running-ai-llm-models/smoke.py) shows the three lines it takes. Why:

- **One GPU.** If the model fits on one GPU, one server per GPU is best. Ask for two only if the weights do not fit (`--tensor-parallel-size 2`), and start that server from the batch script itself: on this cluster a later `srun --overlap` step was observed to see only one GPU.
- **Private socket, key passed by environment.** Nodes are shared: other jobs can reach `127.0.0.1`, some vLLM routes skip the key, and vLLM logs its command-line arguments. vLLM's internal worker sockets are also pinned to loopback (`VLLM_HOST_IP`, `NCCL_SOCKET_IFNAME`, `GLOO_SOCKET_IFNAME`); without that they listen on the cluster network.
- **Per-job `/local` for caches and temp**, removed at the end. Node `/tmp` is small and ages out.
- **Client in the same job.** No GPU time spent waiting for a person. `--time` is the backstop.

Need a different vLLM version? Build it once on a CPU node (see [storing-ai-llm-models](../storing-ai-llm-models/SKILL.md#containers)), pass `SIF=`, and never resolve `:latest` or `:nightly` at job time.

## Settings that matter

- **`--max-model-len`:** prompt plus output for your longest request, not the model's maximum. Longer context uses more GPU memory per request.
- **`--gpu-memory-utilization`:** 0.85–0.9. Higher left no headroom and crashed with CUDA out-of-memory in our runs.
- **`--max-num-seqs`:** how many requests run at once. Raise it while throughput rises.
- **`--enable-prefix-caching`:** helps when prompts share a long prefix (put fixed instructions first).
- **Reasoning and tool-call parsers** must match the model family; copy them from the model card's vLLM command.
- **FP8 checkpoints** are made for H100s (`--partition=h100 --gres=gpu:h100:1`). On an A100, prefer a BF16 model.
- **Large `max_tokens`** in requests reserves room the server could use for other requests. Ask for what you need; retry longer only on `"length"`.
- Flags change between versions: check `vllm serve --help` inside the pinned container.

## Gotchas

- vLLM needs an A100 or H100 (compute capability 8.0+). On the RTX 8000 nodes (c001–c008) it starts, then fails on the first request with a FlashInfer `invalid argument` error. That is why the recipe asks for `gpu:a100:1`. A100s can be busy, so expect some queueing.
- First start of a new version compiles GPU kernels; allow up to ~30 minutes before calling it hung.
- Old `pip install --user` packages in `~/.local` can override a container's libraries. `--cleanenv` plus `PYTHONNOUSERSITE=1` (both in the recipe) prevent it.
- Never pass the shared library as `--download-dir`: vLLM takes a lock there even to read.

## Checklist

- [ ] api.som.chat tried first, or a reason not to.
- [ ] Shared container; model path from `models.txt`.
- [ ] One A100 (H100 for FP8), bounded `--time`, no `--exclusive`.
- [ ] `smoke.py` passes, then your client runs in the same job.
- [ ] vLLM version, model revision and GPU type recorded with results.

## Further reading

- [vLLM `serve` arguments](https://docs.vllm.ai/en/stable/cli/serve/) and [structured outputs](https://docs.vllm.ai/en/stable/features/structured_outputs/).
- [Apptainer GPU support](https://apptainer.org/docs/user/latest/gpu.html).
