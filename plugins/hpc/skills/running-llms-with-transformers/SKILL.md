---
name: running-llms-with-transformers
description: Run Hugging Face transformers models directly in a Slurm job on the Yale SOM HPC cluster — offline batch generation, research access to logits and hidden states, embeddings, or models no server supports — inside the shared container, without a private GPU Python environment. TRIGGER when writing model.generate loops, AutoModelForCausalLM or pipeline code for the cluster, extracting logits, hidden states or embeddings, or deciding between transformers and a vLLM/SGLang server.
related:
  - using-som-llm-api
  - running-ai-llm-models
  - serving-llms-with-vllm
  - storing-ai-llm-models
  - using-gpus
updated: 2027-01-01
---
# Running LLMs with Transformers

Try [api.som.chat](../using-som-llm-api/SKILL.md) first. Use Transformers to inspect hidden states, modify a layer or run a model a server does not support. For bulk generation, try [vLLM](../serving-llms-with-vllm/SKILL.md) or [SGLang](../serving-llms-with-sglang/SKILL.md) first. Both can return token log-probabilities.

## Good citizenship

- Run as a batch job that ends when the work ends; do not hold an interactive GPU session while you write code. Develop on 20 rows, then submit.
- One GPU; `--time` close to what you need; never `--exclusive`.
- Run inside the shared vLLM container: it ships torch and transformers, so you need no ~90,000-file GPU Python environment of your own.
- Write results as you go, so a timed-out job continues instead of starting over.

## One job: batch generation

Copy [generate.py](generate.py) and [transformers-job.sbatch](transformers-job.sbatch) into your project. Supply JSONL with one unique string or integer ID and a prompt per row, e.g. `{"id": 1, "prompt": "What is two plus two?"}`.

```bash
mkdir -p logs
MODEL=/gpfs/project2/models/by-name/Qwen/Qwen3-4B INPUT=prompts.jsonl OUTPUT=out.jsonl \
  sbatch transformers-job.sbatch
```

[`transformers-job.sbatch`](transformers-job.sbatch) runs `generate.py` (from the directory you submit from) inside the shared vLLM container with the model library mounted read-only and Hugging Face offline. Adapt `generate.py` for logits, hidden states or a different model class; keep the load-once, batch, write-as-you-go shape.

**Resuming.** Only nonempty answers that reached an end token are appended. The job exits with an error if any are missing. Inspect the log and resubmit with the same files and a larger `MAX_NEW_TOKENS` if needed. The script records each answer's budget and skips completed IDs. Join by ID because it sorts prompts by length.

Use a new `OUTPUT` if you change the input, model, image or script. The script checks the input and script contents and resolved model and image paths. Use immutable snapshots and images. It can't detect weights replaced in place.

## Settings that matter

- **`BATCH`:** start at 16; the script halves it on out-of-memory. Long prompts need smaller batches.
- **`MAX_NEW_TOKENS`** defaults to 512. Allow room for the input and output together in the context window.
- **Precision:** the script loads in bfloat16 (A100/H100). On the RTX 8000s use `float16`.
- **Thinking:** when the chat template exposes the switch, the script requests thinking off (`enable_thinking=False`) so short budgets go to the answer.
- **Embeddings:** follow the model card for pooling, normalization and input prefixes. For retrieval with multilingual E5, prefix queries with `query: ` and documents with `passage: `.

## Gotchas

- transformers 5 tries to download optimized GPU kernels from the Hugging Face Hub when loading some models; offline that fails with `... is not available in the local cache and Hugging Face Hub is in offline mode`. The job script sets `USE_HUB_KERNELS=0`.
- Left padding is required for batched generation of decoder models; the script sets it.
- `device_map="auto"` across several GPUs is slow for generation; prefer a model that fits one GPU, or a server with tensor parallelism.
- Do not run on login nodes; an unbounded local batch once froze a laptop.

## Using your own weights

Set `MODEL` to the absolute model path and export `MODEL_ROOT` as the directory containing the entire cache, including linked blobs. See [storing models](../storing-ai-llm-models/SKILL.md#models-you-download-yourself). Prepare everything on CPU before submitting.

## Further reading

- [transformers text generation](https://huggingface.co/docs/transformers/main/en/llm_tutorial) and [generation strategies](https://huggingface.co/docs/transformers/main/en/generation_strategies).
