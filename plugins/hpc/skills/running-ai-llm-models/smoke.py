"""One authenticated request against an OpenAI-compatible server; fails loudly if the answer is incomplete.

Reads OPENAI_BASE_URL, OPENAI_API_KEY and MODEL_ID from the environment, so the same file checks
api.som.chat and your own server job. If LLM_SOCKET is set (the job recipes set it), requests go
through that private Unix socket instead of the network.
"""

import importlib
import os

import openai
from openai import OpenAI

# openai 3.x uses its own httpx fork (httpx2); 1.x and 2.x use httpx.
httpx = importlib.import_module("httpx2" if int(openai.__version__.split(".")[0]) >= 3 else "httpx")

socket_path = os.environ.get("LLM_SOCKET")
http_client = (
    httpx.Client(transport=httpx.HTTPTransport(uds=socket_path), trust_env=False) if socket_path else None
)
client = OpenAI(
    base_url=os.environ["OPENAI_BASE_URL"],
    api_key=os.environ["OPENAI_API_KEY"],
    http_client=http_client,
    timeout=60,
    max_retries=0,
)
response = client.chat.completions.create(
    model=os.environ["MODEL_ID"],
    messages=[{"role": "user", "content": "What is two plus two? Answer with one number."}],
    max_tokens=512,
    # Qwen-family templates: answer directly instead of spending the budget on reasoning. Other templates ignore it.
    extra_body={"chat_template_kwargs": {"enable_thinking": False}},
)
choice = response.choices[0]
if choice.finish_reason != "stop" or not (choice.message.content or "").strip():
    raise SystemExit(f"Incomplete generation (finish_reason={choice.finish_reason})")
print(choice.message.content.strip())
