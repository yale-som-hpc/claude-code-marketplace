---
name: using-som-llm-api
description: Call the Yale SOM LLM API from a laptop or CPU job. TRIGGER when using api.som.chat, configuring SOM_LLM_KEY, discovering models, controlling reasoning, extracting structured data, handling 429 and Retry-After, or checking usage, load and prompt-cache reuse on the SOM API.
related:
  - running-ai-llm-models
  - running-python
updated: 2027-01-02
---
# Using api.som.chat

Call [api.som.chat](https://api.som.chat) from your laptop or a CPU job. The model is already running. You don't need to request a GPU.

## Try it

- **Get a personal key** from the SOM API dashboard. Make it available to your client as `SOM_LLM_KEY`. Keep keys out of code, notebooks, shell history and logs. Use only data approved for this service.
- **Check which model is available.** With the [OpenAI Python client](https://github.com/openai/openai-python) installed, run this example. It lists the advertised IDs and sends a test request if there's a single choice. If there are several, set `SOM_LLM_MODEL` to one of the listed IDs and rerun.

```python
import os
from openai import OpenAI

client = OpenAI(base_url="https://api.som.chat/v1", api_key=os.environ["SOM_LLM_KEY"])
ids = [m.id for m in client.models.list()]
print("Available models", ids)
if not ids:
    raise SystemExit("No models advertised. Try again later.")
model = os.getenv("SOM_LLM_MODEL") or (ids[0] if len(ids) == 1 else None)
if model not in ids:
    raise SystemExit("Set SOM_LLM_MODEL to one of the listed IDs.")

reply = client.chat.completions.create(
    model=model,
    messages=[{"role": "user", "content": "What is two plus two? Answer with one number."}],
    max_tokens=512,
)
choice = reply.choices[0]
if choice.finish_reason != "stop" or not (choice.message.content or "").strip():
    raise SystemExit(f"Incomplete answer ({choice.finish_reason})")
print(choice.message.content.strip())
```

Expect `4`. Now try a few rows where you know the answer. Record the date and model ID with your results. The hosted model can change.

## Choose a client

The [SOM LLM API examples](https://github.com/yale-som-hpc/som-llm-api-examples) use the same key. Start with the example closest to your task.

- **Classification.** Try [single labels](https://github.com/yale-som-hpc/som-llm-api-examples/blob/main/examples/python/03_classify.py) or [token log-probabilities](https://github.com/yale-som-hpc/som-llm-api-examples/blob/main/examples/python/10_logprobs.py).
- **Extraction.** See [JSON extraction and validation](https://github.com/yale-som-hpc/som-llm-api-examples/blob/main/examples/python/05_extract_json.py). Check `finish_reason` before parsing. A value of `"length"` means the response was cut off.
- **Reasoning.** On Qwen models whose chat template supports it, add `extra_body={"chat_template_kwargs": {"enable_thinking": False}}` to the completion call to turn thinking off. Try [thinking on](https://github.com/yale-som-hpc/som-llm-api-examples/blob/main/examples/python/06_thinking.py) on the same rows. Reasoning can use up `max_tokens` before you get a final answer.
- **Agents.** See [an agent that calls local tools](https://github.com/yale-som-hpc/som-llm-api-examples/blob/main/examples/python/07_pydanticai_agents.py).

## Check usage and cache reuse

- **Read your key's usage.** `GET /som/v1/usage?window=1h` (also `24h`, the default, or `7d`) covers only the key you present. The summary is recorded asynchronously and cached for about 30 seconds, so it can lag and includes all work on that key.

```python
import os
import httpx

usage = httpx.get(
    "https://api.som.chat/som/v1/usage",
    params={"window": "1h"},
    headers={"Authorization": f"Bearer {os.environ['SOM_LLM_KEY']}"},
).raise_for_status().json()
print(usage["as_of"], usage["requests"], usage["cache"]["reuse_ratio"])
```

- **Read one request's cache use** from `usage.prompt_tokens_details.cached_tokens`. With `stream=True`, ask for the final usage chunk (`stream_options={"include_usage": True}`). `0` means measured and nothing reused. `null` or a missing field means unknown. Don't treat them alike.
- **Lay out prompts for reuse** (see [reuse guidance](https://api.som.chat/docs#reuse)). For many documents, put the stable instructions first. For many questions about one document, put the document before each question. Identical initial tokens are what can be reused. There is no guaranteed cache lifetime, and neither a cold nor a warm request is guaranteed.
- **Try it.** [Example 16](https://github.com/yale-som-hpc/som-llm-api-examples/blob/main/examples/python/16_usage_and_reuse.py) compares per-request counts with the window summary. Field details are at [api.som.chat/docs#telemetry](https://api.som.chat/docs#telemetry).

## Tips

- **Break up complex tasks.** Try separate calls to extract evidence, reason about it and format the answer. Tune thinking and `max_tokens` for each stage. In bulk, group requests that share a long, identical prefix so the server can reuse its KV cache.
- **Triage hard cases.** Ask SOM for a single-token label (`A` or `B`) with thinking off and `logprobs=True, top_logprobs=5`. Use hand-labeled rows to learn when to trust the scores. If the scores are close or either label is missing from the top five, try a stronger model or a different workflow.
- **Keep requests in flight.** Feed independent rows to a pool of workers. As soon as one finishes, give it another row. Don't wait for the slowest request in each batch.
- **Find the saturation point.** On representative rows, double concurrency while usable answers per minute improve. If extra workers only increase wait times or errors, step back. Available capacity changes throughout the day.
- **Respect backpressure.** On `429`, pause new requests across your workers for at least `Retry-After`. Share the pause across workers and add jitter to the restart. If throttling persists, reduce concurrency and ramp up again later.
- **Poll sparingly.** Call `/som/v1/usage` at most once per 30 seconds per key and window. `GET /som/v1/load` is advisory and works with any valid key. Call it at most once per 5 seconds per application, never once per worker. It never replaces honoring `429` and `Retry-After`.
- **Retry in one place.** If you handle retries, set `max_retries=0` on the SDK client. When there's no server delay, use exponential backoff with jitter for transient errors. Limit attempts and save failed row IDs.

See [bulk jobs](https://github.com/yale-som-hpc/som-llm-api-examples/blob/main/examples/python/08_bulk_jobs.py), [auditing outputs](https://github.com/yale-som-hpc/som-llm-api-examples/blob/main/examples/python/09_audit_outputs.py) and [running AI/LLM models](../running-ai-llm-models/SKILL.md).
