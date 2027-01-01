"""Generate from JSONL rows with unique IDs. Only complete answers are saved."""

import fcntl
import hashlib
import json
import os
from pathlib import Path

MODEL, INPUT, OUTPUT = os.environ["MODEL"], os.environ["INPUT"], os.environ["OUTPUT"]
BATCH = int(os.environ.get("BATCH", "16"))
MAX_NEW = int(os.environ.get("MAX_NEW_TOKENS", "512"))

if min(BATCH, MAX_NEW) < 1:
    raise SystemExit("BATCH and MAX_NEW_TOKENS must be positive")

# Use immutable model snapshots and versioned images. A changed budget can
# rescue missing rows without invalidating answers that reached EOS earlier.
run = hashlib.sha256(Path(__file__).read_bytes())
run.update(json.dumps([os.path.realpath(MODEL), os.environ.get("IMAGE_PATH")]).encode())
rows = []
ids = set()
with open(INPUT, "rb") as f:
    for line in f:
        run.update(line)
        if not line.strip():
            continue
        row = json.loads(line)
        if type(row["id"]) not in (int, str) or row["id"] in ids:
            raise SystemExit("Expected unique string or integer IDs")
        ids.add(row["id"])
        rows.append(row)
run_id = run.hexdigest()

# Lock for the entire job. A missing final newline means the last write
# was interrupted. Truncate only that tail, never rewrite prior results.
out_f = open(OUTPUT, "a+b")
fcntl.flock(out_f, fcntl.LOCK_EX | fcntl.LOCK_NB)
out_f.seek(0)
done = set()
while True:
    offset = out_f.tell()
    line = out_f.readline()
    if not line:
        break
    if not line.endswith(b"\n"):
        try:
            json.loads(line)
        except (ValueError, UnicodeError):
            out_f.truncate(offset)
            break
        raise SystemExit("Missing final newline in OUTPUT. Inspect it before resuming.")
    item = json.loads(line)
    if item.get("run_id") != run_id:
        raise SystemExit("Output belongs to a different run. Choose a new OUTPUT.")
    if item["id"] not in ids or item["id"] in done or not item["output"].strip():
        raise SystemExit("Invalid or duplicate output row")
    done.add(item["id"])
todo = [r for r in rows if r["id"] not in done]
if not todo:
    print("All rows complete")
    raise SystemExit(0)

import torch
from transformers import AutoModelForCausalLM, AutoTokenizer

tok = AutoTokenizer.from_pretrained(MODEL, padding_side="left")  # left-pad so generation continues from the prompt
if tok.pad_token is None:
    tok.pad_token = tok.eos_token
model = AutoModelForCausalLM.from_pretrained(MODEL, dtype=torch.bfloat16, device_map="cuda").eval()

# Qwen3-style templates accept enable_thinking; passing it to a template that ignores it is harmless.
template_args = {"enable_thinking": False} if "enable_thinking" in (tok.chat_template or "") else {}


def render(prompt):
    messages = [{"role": "user", "content": prompt}]
    return tok.apply_chat_template(messages, tokenize=False, add_generation_prompt=True, **template_args)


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
        if stopped and text.strip():
            results.append({"id": r["id"], "output": text, "run_id": run_id,
                            "max_new_tokens": MAX_NEW})
    return results


missing = 0
with out_f:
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
            out_f.write((json.dumps(res) + "\n").encode())
        missing += len(batch) - len(results)
        out_f.flush()
        i += len(batch)
        print(f"{i}/{len(todo)}", flush=True)

if missing:
    raise SystemExit(f"{missing} empty or truncated answers omitted. Check inputs and retry missing rows with a larger MAX_NEW_TOKENS.")
