---
name: running-ai-llm-models
description: Run LLMs over research datasets at Yale SOM. Try api.som.chat first, then choose and size a Slurm job if you need your own model. TRIGGER when calling the SOM LLM API, choosing between vLLM, SGLang, Transformers, llama.cpp and Ollama, or writing a client for concurrent inference, retries and resumable batch work.
related:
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

**Try [api.som.chat](#apisomchat) first.** Run your own model when the research calls for a particular model, settings the API doesn't offer, or more throughput than it can give you.

## Good citizenship

GPUs here are shared by everyone at SOM. Waste takes them from someone else.

- **API first.** The model is already loaded. You can classify, summarize or extract data without waiting for a GPU job to start. You can also call it from an agent or mix it with other APIs. For example, have a frontier model improve your prompt on a few public examples, then see how well the SOM model does on held-out rows. Use only data approved for each service.
- **Send freely to the API, but honor `429`.** Send as many concurrent requests as you need. The API shares capacity among users. When you get a `429`, pause submissions for the time in `Retry-After`, then resume.
- **Measure before you size.** Run a few short experiments on 10–100 representative examples, including some long ones. Read the answers. Change the prompt or settings and try again. Measure usable answers per minute and, on your own GPU, memory use and utilization.
- **Don't block on each request.** If you read a PDF, send one page, wait for the answer and then render the next page, the GPU spends much of its time waiting for you. Render ahead, send pages concurrently and write results in batches.
- **Use the smallest GPU that does the job.** Try an RTX 8000 or A100 before an H100. Smaller cards can be great for audio, images and your own neural networks. Start with one GPU. Never request `--exclusive`.
- **One job does the whole thing.** Prepare your data and client first. Start the server, run the client and stop the server in the same job. Don't hold a GPU while you write code. Use `scancel` for jobs you no longer need.

## api.som.chat

Call the API from your laptop or a CPU job. Get a personal key from the [SOM API dashboard](https://api.som.chat) and make it available as `SOM_LLM_KEY`. Keep keys out of code, notebooks, shell history and logs.

Start with the [SOM LLM API examples](https://github.com/yale-som-hpc/som-llm-api-examples/tree/main/examples/python). There are working clients for classification, extraction, agents, bulk jobs and token log-probabilities.

To check your setup, copy [smoke.py](smoke.py) into your project and run this in Bash with the [OpenAI Python client](https://github.com/openai/openai-python) installed. Choose a model ID from the list. The API's model can change.

```bash
(
  set +x
  set -e
  unset LLM_SOCKET
  export OPENAI_BASE_URL=https://api.som.chat/v1
  export OPENAI_API_KEY="${SOM_LLM_KEY:?Set SOM_LLM_KEY first}"
  python -c 'from openai import OpenAI; print(*(m.id for m in OpenAI().models.list()), sep="\n")'
  read -r -p "Model ID: " MODEL_ID
  export MODEL_ID
  python smoke.py
)
```

You should get `4`. That tells you the client can reach the model and get an answer. Now try a few rows where you know the right answer.

## Running your own models on the HPC

**Prefer [vLLM](https://github.com/vllm-project/vllm) or [SGLang](https://github.com/sgl-project/sglang) for batch work.** Both keep the GPU busy by adding new requests to the batch as others finish. Start with the [vLLM recipe](../serving-llms-with-vllm/SKILL.md). For a big run, try the [SGLang recipe](../serving-llms-with-sglang/SKILL.md) on the same rows and compare usable answers per minute.

- **[Transformers](https://github.com/huggingface/transformers)** gives you [direct access to the model](../running-llms-with-transformers/SKILL.md) if you want to inspect hidden states or change a layer. Both vLLM and SGLang can already return token log-probabilities.
- **[llama.cpp](https://github.com/ggml-org/llama.cpp)** is a good fit for [GGUF models, CPU-only jobs and RTX 8000 GPUs](../running-gguf-models/SKILL.md).
- **[Ollama](https://github.com/ollama/ollama)** is handy for trying a model on your laptop. On the cluster, use llama.cpp if you want to run the same GGUF file.

## Weights and containers

- **Share what's shared.** Check `/gpfs/project2/models/models.txt` for the model and `/gpfs/project2/models/containers.txt` for the engine. Use the paths listed there. If something's missing, [prepare it on a CPU node](../storing-ai-llm-models/SKILL.md) before requesting a GPU.
- **Use the shared Apptainer images.** One of our inference environments contained nearly 90,000 files. Installing a copy for everyone slows down the shared filesystem. The same software fits in one shared image. You install only what your client needs.
- **Keep the server private.** Use the recipes' keys and connection settings. vLLM and llama.cpp use a Unix socket. SGLang listens on loopback. Other jobs can share your node. Never expose the server to the network or run it on a login node.
- **Test the connection.** Copy [smoke.py](smoke.py) alongside the server job script. The recipe supplies the address, key and model ID. If it sets `LLM_SOCKET`, use the socket transport in `smoke.py` in your own client too.

## Client practices

- **Keep requests in flight.** Use a thread pool or a fixed set of asyncio workers. Increase concurrency while throughput improves. For a million rows, feed the workers from a queue instead of creating a million tasks.
- **Put the common part first.** Start each prompt with the same instructions and examples. Put the row last so the engine can reuse the work it did on the shared prefix.
- **Spend tokens where they help.** For classification and extraction, try turning off thinking on Qwen models that support it with `extra_body={"chat_template_kwargs": {"enable_thinking": False}}`. Compare accuracy and speed on your sample.
- **Check every answer.** Set `max_tokens` and inspect `finish_reason`. A response ending in `"length"` was cut off. Discard the partial answer and retry with a larger budget if appropriate. For structured output, request a JSON schema where supported and validate the result locally. Valid JSON can still contain the wrong answer.
- **Handle retries in one place.** If your code handles retries, set `max_retries=0` on the SDK client. Honor `Retry-After`. For transient errors such as 408, 429, 503 and timeouts, back off with jitter and limit attempts. Check a bad request before resending it.
- **Save progress in batches.** Keep a stable row ID and write validated results to a few files. A million tiny files slow GPFS for everyone. Log failures separately so you can resume after a time limit or node failure.
- **Record what you ran.** Save the prompt, model ID and revision if known, date, sampling settings, schema and, for your own job, engine version and GPU type. Reuse a result only when the input, model, prompt, settings and schema match. Even at temperature zero, rerunning a batch can change answers.

## GPUs

- **RTX 8000 (48 GB)** works for llama.cpp and many Transformers jobs in float16. Use `--partition=gpunormal --gres=gpu:rtx8000:1`.
- **A100 (40 or 80 GB)** is the starting point for our vLLM and SGLang recipes. Use `--partition=gpunormal --gres=gpu:a100:1`. Check which size you got with `nvidia-smi`.
- **H100 (80 GB)** is scarce. Request it for native FP8 or when your measurements justify it. Use `--partition=h100 --gres=gpu:h100:1`.

**Estimate memory, then measure.** A 14B model in BF16 needs about 28 GB for the weights alone. Leave room for the engine and the context it keeps for each active request. Try the longest prompts at the concurrency you plan to use. See [using GPUs](../using-gpus/SKILL.md).

**Estimate wall time from your pilot.** At 50 usable rows a second, 180,000 rows take about an hour. Add server startup, time to save results and a little margin. Set `--time` accordingly.
