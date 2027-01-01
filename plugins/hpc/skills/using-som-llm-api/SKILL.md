---
name: using-som-llm-api
description: Call the Yale SOM LLM API from a laptop or CPU job. TRIGGER when using api.som.chat, configuring SOM_LLM_KEY, discovering models, controlling reasoning, extracting structured data or handling 429 and Retry-After on the SOM API.
related:
  - running-ai-llm-models
  - running-python
updated: 2027-01-01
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

## Tricks worth trying

- **Reason first, format second.** Turn thinking on and ask for a short assessment with supporting evidence. Pass that answer to a second call with thinking off to fill in your JSON schema.
- **Spend money on the hard cases.** Ask SOM for a single-token label (`A` or `B`) with thinking off and `logprobs=True, top_logprobs=5`. Use hand-labeled rows to learn when to trust the scores. Send close calls or missing scores to a human or an approved stronger model.
- **Resolve OCR disagreements.** When two OCR engines disagree, send just the disputed line as an inline image crop alongside both readings. Ask the model to pick one or flag neither as correct.
- **Let the model look things up.** Give an agent two local tools, `search(query)` over a SQLite FTS5 index and `read(page_id)`. Ask for a page ID and a quotation. Check in code that the quote occurs on that page.

## Bulk work

- **Keep requests in flight.** Feed independent rows to a pool of workers. As soon as one finishes, give it another row. Don't wait for the slowest request in each batch.
- **Find the saturation point.** On representative rows, double concurrency while usable answers per minute improve. If extra workers only increase wait times or errors, step back. Available capacity changes throughout the day.
- **Respect backpressure.** On `429`, pause new requests across your workers for at least `Retry-After`. Stagger the restart. If throttling persists, reduce concurrency and ramp up again later.
- **Retry in one place.** If you handle retries, set `max_retries=0` on the SDK client. When there's no server delay, use exponential backoff with jitter for transient errors. Limit attempts and save failed row IDs.

See [bulk jobs](https://github.com/yale-som-hpc/som-llm-api-examples/blob/main/examples/python/08_bulk_jobs.py), [auditing outputs](https://github.com/yale-som-hpc/som-llm-api-examples/blob/main/examples/python/09_audit_outputs.py) and [running AI/LLM models](../running-ai-llm-models/SKILL.md).
