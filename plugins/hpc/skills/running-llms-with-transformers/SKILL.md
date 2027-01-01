---
name: running-llms-with-transformers
description: Run Hugging Face transformers models directly in a Slurm job on the Yale SOM HPC cluster — offline batch generation, research access to logits and hidden states, embeddings, or models no server supports — inside the shared container, without a private GPU Python environment. TRIGGER when writing model.generate loops, AutoModelForCausalLM or pipeline code for the cluster, extracting logits, hidden states or embeddings, or deciding between transformers and a vLLM/SGLang server.
related:
  - running-ai-llm-models
  - serving-llms-with-vllm
  - storing-ai-llm-models
  - using-gpus
updated: 2026-12-31
---
# Running LLMs with transformers

Use transformers directly when you need what a server hides (logits, hidden states, attention, custom decoding), a model no server supports, or a small job. For thousands of generations, a [vLLM](../serving-llms-with-vllm/SKILL.md) server in the same job is usually much faster, because it batches requests continuously. Try [api.som.chat](../running-ai-llm-models/SKILL.md) first.

## Good citizenship

- Run as a batch job that ends when the work ends; do not hold an interactive GPU session while you write code. Develop on 20 rows, then submit.
- One GPU; `--time` close to what you need; never `--exclusive`.
- Run inside the shared vLLM container: it ships torch and transformers, so you need no ~90,000-file GPU Python environment of your own.
- Write results as you go, so a timed-out job continues instead of starting over.

## One job: batch generation

[`generate.py`](generate.py) reads JSONL (`{"id": ..., "prompt": "..."}` per line) and appends one result per line to the output, recording `hit_cap` when the answer was cut off at `MAX_NEW_TOKENS`. Rows already in the output are skipped, so resubmitting continues where it stopped. It sorts prompts by length, batches them, and halves the batch on GPU out-of-memory.

```bash
mkdir -p logs
MODEL=/gpfs/project2/models/by-name/Qwen/Qwen3-4B INPUT=prompts.jsonl OUTPUT=out.jsonl \
  sbatch transformers-job.sbatch
```

[`transformers-job.sbatch`](transformers-job.sbatch) runs `generate.py` (from the directory you submit from) inside the shared vLLM container with the model library mounted read-only and Hugging Face offline. Adapt `generate.py` for logits, hidden states or a different model class; keep the load-once, batch, write-as-you-go shape.

If your model needs a different transformers version than the container's, make a `uv` project with pinned `torch` and `transformers` (see [installing-software](../installing-software/SKILL.md)) and delete its `.venv` when the project ends.

## Settings that matter

- **`BATCH`:** start at 16; the script halves it on out-of-memory. Long prompts need smaller batches.
- **`MAX_NEW_TOKENS`:** what your longest answer needs. Rows with `hit_cap: true` are truncated: do not use them as answers.
- **Precision:** the script loads in bfloat16 (A100/H100). On the RTX 8000s use `float16`.
- **Thinking:** for Qwen-family models the script turns reasoning off (`enable_thinking=False`) so short budgets go to the answer.
- **Embeddings:** load with `AutoModel`, mean-pool the last hidden state over non-padding tokens, and follow the model card's input prefixes (e5 models: `query: ` / `passage: `).

## Gotchas

- transformers 5 tries to download optimized GPU kernels from the Hugging Face Hub when loading some models; offline that fails with `... is not available in the local cache and Hugging Face Hub is in offline mode`. The job script sets `USE_HUB_KERNELS=0`.
- Left padding is required for batched generation of decoder models; the script sets it.
- `device_map="auto"` across several GPUs is slow for generation; prefer a model that fits one GPU, or a server with tensor parallelism.
- Do not run on login nodes; an unbounded local batch once froze a laptop.

## Checklist

- [ ] Reason to use transformers rather than the API or a vLLM server.
- [ ] Shared container; model from `models.txt`; offline.
- [ ] Tested on 20 rows; `--time` sized from that.
- [ ] Results written as you go; `hit_cap` rows handled.

## Further reading

- [transformers text generation](https://huggingface.co/docs/transformers/main/en/llm_tutorial) and [generation strategies](https://huggingface.co/docs/transformers/main/en/generation_strategies).
