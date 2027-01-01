---
name: running-ai-llm-models
description: Plan and run LLM research over datasets at Yale SOM. TRIGGER when choosing an API or inference engine, testing prompts and reasoning, evaluating results, sizing GPU jobs or designing concurrent, resumable batch work.
related:
  - using-som-llm-api
  - serving-llms-with-vllm
  - serving-llms-with-sglang
  - running-llms-with-transformers
  - running-gguf-models
  - storing-ai-llm-models
  - using-gpus
  - managing-jobs
updated: 2027-01-01
---
# Running AI/LLM models

**Try [api.som.chat](../using-som-llm-api/SKILL.md) first.** Run your own model when the research calls for a particular model, settings the API doesn't offer, or more throughput than it can give you.

## Good citizenship

GPUs here are shared by everyone at SOM. Waste takes them from someone else.

- **API first.** The model is already loaded. You can classify, summarize or extract data without waiting for a GPU job to start. You can also call it from an agent or mix it with other APIs. For example, have a frontier model improve your prompt on a few public examples, then see how well the SOM model does on held-out rows. Use only data approved for each service.
- **Measure before you size.** Run a few short experiments on 10–100 representative examples, including some long ones. Read the answers. Change the prompt or settings and try again. Measure usable answers per minute and, on your own GPU, memory use and utilization.
- **Use the smallest GPU that does the job.** Try an RTX 8000 or A100 before an H100. Smaller cards can be great for audio, images and your own neural networks. Start with one GPU. Never request `--exclusive`.
- **One job does the whole thing.** Prepare your data and client first. Start the server, run the client and stop the server in the same job. Don't hold a GPU while you write code. Use `scancel` for jobs you no longer need.

## Getting good answers

- **Experiment with prompts and models.** Try a few ways of asking the same question. Read the mistakes. If two categories are easy to confuse, give the model an example of each. Save some hand-coded rows for testing that you never use to tune the prompt.
- **Experiment with reasoning.** Try the same rows with reasoning on and off, where supported. Compare accuracy, time and cost per usable answer. You may want it off to extract dates and on to decide whether two records describe the same person.
- **Constrain the output.** If you want one of five labels, give the model the five choices. For several fields, ask for a structured response. Decide what the model should return when the source doesn't say.
- **Check the answers.** Reject empty or truncated responses. Check the structure and the values. A perfectly formatted date can still be the wrong date. Measure accuracy on your held-out rows before scaling up.

## Getting answers efficiently

- **Don't block on each request.** One PDF can give you hundreds of independent requests. Render pages ahead, send several at once and use page numbers to put the answers back in order. Keep the GPU busy while you do CPU work and I/O.
- **Keep requests in flight.** Feed a pool of workers from a queue. Increase concurrency while throughput improves. Count requests in flight, since one document might generate many calls.
- **Write prompts that are KV-cache friendly.** For repetitive prompts, put the common/shared part first and the changing/dynamic part last.
- **Size the output budget.** Allow room for reasoning as well as the answer. Look at the rows that hit the limit before raising it for every request.
- **Handle retries in one place.** Honor the server's instructions to slow down. For transient errors, wait progressively longer between attempts, add some randomness and limit retries. Fix invalid requests before resending them.
- **Save progress in batches.** Give each item a stable ID. Write validated results to a few files and track failures separately. If a job dies on page 780, you should only have to run the missing pages.
- **Record what you ran.** Save the provider, model and revision if known, date, prompt, reasoning and sampling settings, output budget and schema. For your own job, record the engine version and GPU type too. Reuse results only when the inputs and run settings match. Even at temperature zero, answers can change between runs.

## Running your own models on the HPC

**Prefer [vLLM](https://github.com/vllm-project/vllm) or [SGLang](https://github.com/sgl-project/sglang) for batch work.** Each is optimized for bulk research work and uses GPUs efficiently. See the [vLLM recipe](../serving-llms-with-vllm/SKILL.md) and [SGLang recipe](../serving-llms-with-sglang/SKILL.md).

- **[Transformers](https://github.com/huggingface/transformers)** gives you [direct access to the model](../running-llms-with-transformers/SKILL.md) if you want to inspect hidden states or change a layer. Both vLLM and SGLang can already return token log-probabilities.
- **[llama.cpp](https://github.com/ggml-org/llama.cpp)** is a good fit for [GGUF models, CPU-only jobs and RTX 8000 GPUs](../running-gguf-models/SKILL.md).
- **[Ollama](https://github.com/ollama/ollama)** is handy for trying a model on your laptop. On the cluster, use llama.cpp if you want to run the same GGUF file.

## Weights and containers

- **Check before downloading new model weights.** See `/gpfs/project2/models/models.txt` for shared weights. You can request new models.
- **Use the shared Apptainer images.** SGLang and vLLM can pull in tens of thousands of files. Save time and disk space reusing our pre-packaged images.
- **Prepare before requesting a GPU.** Follow [storing models and containers](../storing-ai-llm-models/SKILL.md) if you need to add an image or download weights.
- **Keep the server private.** Other jobs can share your node. Use the recipe's connection settings and test with a small request before sending real data. Never run inference on a login node.

## GPUs

- **RTX 8000 (48 GB)** works for llama.cpp and many Transformers jobs in float16. Use `--partition=gpunormal --gres=gpu:rtx8000:1`.
- **A100 (40 or 80 GB)** is the starting point for our vLLM and SGLang recipes. Use `--partition=gpunormal --gres=gpu:a100:1`. Check which size you got with `nvidia-smi`.
- **H100 (80 GB)** is scarce. Request it for native FP8 or when your measurements justify it. Use `--partition=h100 --gres=gpu:h100:1`.

**Estimate memory, then measure.** A 14B model in BF16 needs about 28 GB for the weights alone. Leave room for the engine and the context it keeps for each active request. Try the longest prompts at the concurrency you plan to use. See [using GPUs](../using-gpus/SKILL.md).

**Estimate wall time from your pilot.** At 50 usable rows a second, 180,000 rows take about an hour. Add server startup, time to save results and a little margin. Set `--time` accordingly.
