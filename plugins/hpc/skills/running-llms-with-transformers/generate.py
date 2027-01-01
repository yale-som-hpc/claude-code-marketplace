"""Offline batch generation with Hugging Face transformers: JSONL in, JSONL out, resumable.

Input rows: {"id": ..., "prompt": "..."}. Output rows: id, output, hit_cap (True = no end-of-sequence
token before max_new_tokens, so the text is truncated). Rows already in the output file are skipped,
so a re-run after a timeout continues where it stopped.
Environment: MODEL (snapshot directory), INPUT, OUTPUT, BATCH (default 16), MAX_NEW_TOKENS (default 512).
"""

import json
import os

import torch
from transformers import AutoModelForCausalLM, AutoTokenizer

MODEL, INPUT, OUTPUT = os.environ["MODEL"], os.environ["INPUT"], os.environ["OUTPUT"]
BATCH = int(os.environ.get("BATCH", "16"))
MAX_NEW = int(os.environ.get("MAX_NEW_TOKENS", "512"))

tok = AutoTokenizer.from_pretrained(MODEL, padding_side="left")  # left-pad so generation continues from the prompt
if tok.pad_token is None:
    tok.pad_token = tok.eos_token
model = AutoModelForCausalLM.from_pretrained(MODEL, dtype=torch.bfloat16, device_map="cuda").eval()

# Qwen3-style templates accept enable_thinking; passing it to a template that ignores it is harmless.
template_args = {"enable_thinking": False} if "enable_thinking" in (tok.chat_template or "") else {}


def render(prompt):
    messages = [{"role": "user", "content": prompt}]
    return tok.apply_chat_template(messages, tokenize=False, add_generation_prompt=True, **template_args)


done = set()
if os.path.exists(OUTPUT):
    with open(OUTPUT) as f:
        lines = [line for line in f if line.strip()]
    for n, line in enumerate(lines):
        try:
            done.add(json.loads(line)["id"])
        except json.JSONDecodeError:
            if n < len(lines) - 1:
                raise  # damage in the middle of the file: stop rather than guess
            print("dropping a partly written last line; that row will be redone", flush=True)
            with open(OUTPUT, "w") as f:
                f.writelines(lines[:-1])
with open(INPUT) as f:
    rows = [json.loads(line) for line in f if line.strip()]
todo = [r for r in rows if r["id"] not in done]
for r in todo:
    r["text"] = render(r["prompt"])
    r["n_tokens"] = len(tok(r["text"], add_special_tokens=False).input_ids)
todo.sort(key=lambda r: r["n_tokens"])  # similar lengths per batch means less padding
print(f"{len(rows)} rows, {len(done)} already done, {len(todo)} to do", flush=True)


def generate(batch):
    enc = tok([r["text"] for r in batch], return_tensors="pt", padding=True, add_special_tokens=False).to("cuda")
    with torch.no_grad():
        out = model.generate(**enc, max_new_tokens=MAX_NEW, do_sample=False, pad_token_id=tok.pad_token_id)
    new = out[:, enc.input_ids.shape[1]:]
    eos_ids = model.generation_config.eos_token_id
    eos_ids = set(eos_ids if isinstance(eos_ids, list) else [eos_ids])
    results = []
    for r, ids in zip(batch, new.tolist()):
        stopped = any(i in eos_ids for i in ids)
        text = tok.decode(ids, skip_special_tokens=True)
        results.append({"id": r["id"], "output": text, "hit_cap": not stopped})
    return results


with open(OUTPUT, "a") as out_f:
    i, size = 0, BATCH
    while i < len(todo):
        batch = todo[i : i + size]
        try:
            results = generate(batch)
        except torch.cuda.OutOfMemoryError:
            torch.cuda.empty_cache()
            if size == 1:
                raise
            size = max(1, size // 2)
            print(f"CUDA OOM; batch size now {size}", flush=True)
            continue
        for res in results:
            out_f.write(json.dumps(res) + "\n")
        out_f.flush()
        i += len(batch)
        print(f"{i}/{len(todo)}", flush=True)
