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

## Running your own models on the HPC

**Prefer [vLLM](https://github.com/vllm-project/vllm) or [SGLang](https://github.com/sgl-project/sglang) for batch work.** Each is optimized for bulk research work and uses GPUs efficiently. See the [vLLM recipe](../serving-llms-with-vllm/SKILL.md) and [SGLang recipe](../serving-llms-with-sglang/SKILL.md).

- **[Transformers](https://github.com/huggingface/transformers)** gives you [direct access to the model](../running-llms-with-transformers/SKILL.md) if you want to inspect hidden states or change a layer. Both vLLM and SGLang can already return token log-probabilities.
- **[llama.cpp](https://github.com/ggml-org/llama.cpp)** is a good fit for [GGUF models, CPU-only jobs and RTX 8000 GPUs](../running-gguf-models/SKILL.md).
- **[Ollama](https://github.com/ollama/ollama)** is handy for trying a model on your laptop. On the cluster, use llama.cpp if you want to run the same GGUF file.

## Weights and containers

- **Check before downloading new model weights.** See `/gpfs/project2/models/models.txt` for shared weights. You can request new models.
- **Use the shared Apptainer images.** SGLang and vLLM can pull in tens of thousands of files. Save time and disk space reusing our pre-packaged images. Find images in `/gpfs/project2/models/containers/` and check `/gpfs/project2/models/containers.txt` for versions.
- **Prepare before requesting a GPU.** Follow [storing models and containers](../storing-ai-llm-models/SKILL.md) if you need to add an image or download weights.

## GPUs

- **RTX 8000 (48 GB)** works for llama.cpp and many Transformers jobs in float16. Use `--partition=gpunormal --gres=gpu:rtx8000:1`.
- **A100 (40 or 80 GB)** is the starting point for our vLLM and SGLang recipes. Use `--partition=gpunormal --gres=gpu:a100:1`. Check which size you got with `nvidia-smi`.
- **H100 (80 GB)** is scarce. Request it for native FP8 or when your measurements justify it. Use `--partition=h100 --gres=gpu:h100:1`.


## Good citizenship

GPUs here are shared by everyone at SOM. Waste takes them from someone else.

- **API first.** The model is already loaded. You can classify, summarize or extract data without waiting for a GPU job to start. You can also call it from an agent or mix it with other APIs. For example, have a frontier model improve your prompt on a few public examples, then see how well the SOM model does on held-out rows. Use only data approved for each service.
- **Measure before you size.** Run a few short experiments on 10–100 representative examples, including some long ones. Read the answers. Change the prompt or settings and try again. Measure usable answers per minute and, on your own GPU, memory use and utilization.
- **Use the smallest GPU that does the job.** Try an RTX 8000 or A100 before an H100. Smaller cards can be great for audio, images and your own neural networks. Start with one GPU. Never request `--exclusive`.
- **One job does the whole thing.** Prepare your data and client first. Start the server, run the client and stop the server in the same job. Don't hold a GPU while you write code. Use `scancel` for jobs you no longer need.

## Getting good answers

- **Try many different prompts.** SOM-hosted models are nearly free on the margin. Prefer extensive upfront experimentation before bulk runs. See [DSPy](https://dspy.ai) and other prompt optimization strategies ([github](https://github.com/topics/prompt-optimization), [arxiv](https://arxiv.org/search/?searchtype=all&query=%22prompt+optimization%22&abstracts=show&size=50&order=), web search left DIY).
- **Use frontier models as teachers.** Frontier models can _teach_ weaker models. In particular, use expensive frontier models to write training examples/labels. Keep these under version control or similar. In unverifiable domains, consider consensus by ensembles of frontier models for training examples/labels, but beware of costs.
- **Experiment with inference knobs.** Reasoning, max tokens, temperature, structured outputs, etc. 
- **Consider specialized models** such as "system-1" decision models; fine-tuned models; or traditional ML such [LightGBM](https://lightgbm.readthedocs.io), which can substitute or complement for traditional LLMs.
- **Consider agentic workflows** using [PydanticAI](https://github.com/pydantic/pydantic-ai), [LangChain](https://github.com/langchain-ai/langchain) or similar with [agent coordination patterns](https://claude.com/resources/articles/multi-agent-coordination-patterns) and [tool calling](https://pydantic.dev/docs/ai/tools-toolsets/tools/).
- **Give agents search tools.** Ripgrep, SQLite with FTS5, DuckDB FTS, or Xapian. For vector search, consider SQLite vec1, LanceDB, FAISS, and DuckDB VSS. For large, persistent indexes, consider Meilisearch *not on the HPC*!
- **For search, retrieve, then rank.** Use traditional search, fuzzy matching or embeddings to generate candidates. Have an LLM adjudicate.
- **Ask for and front-load evidence in responses.** Asking for evidence/support _before_ label/conclusion improves responses. Can be used in plaintext and structured responses. 
- **Prefer selection to generation.** Number paragraphs, records, etc. Have the model return IDs instead of reproducing text. Validity easily enforced and fewer errors.
- **Allow abstention.** Give models an explicit way to report uncertainty or insufficient evidence.
- **Escalate difficult cases.** Route ambiguous cases and disagreements to stronger models or workflows.
- **Audit successes and failures with frontier models.** Randomly inspect results. Systematic errors can pass every automated check.

## Getting answers efficiently

- **Saturate the GPU.** Avoid blocking CPU and I/O work: do those ahead of time in batches. 
- **Keep active I/O on node-local storage.** Particularly important if results are highly concurrent. Avoid the networked filesystem particularly for temp files.
- **Use concurrency/workers to feed the GPU/api.** Keep it saturated and respond to backpressure.
- **Write prompts that are KV-cache friendly.** For repetitive prompts, put the common/shared part first and the changing/dynamic part last.
- **Size the output budget.** Allow room for reasoning as well as the answer. Don't increase global limit for the occasional request that hits the limit, instead retry just those ones.
- **Watch for catastrophic/persistent errors** and stop your job. Don't just keep hammering server. For transient errors use exponential backoff with reasonable max wait. Use jitter.
- **Cache intermediate work.** Changing a prompt shouldn't require repeating OCR, parsing or embedding.
- **Save progress in batches.** Give each item a stable ID (ideally natural primary key). Track success and failure. If a job dies on page 780, only run the missing pages.
- **Record what you ran.** Save the provider, model and revision if known, date, prompt, reasoning and sampling settings, output budget and schema. For your own job, record the engine version and GPU type too. Reuse results only when the inputs and run settings match. Even at temperature zero, answers can change between runs.

