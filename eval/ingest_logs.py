"""Normalize DSH, Codex rollout and canonical logs; Python 3, optional zstandard.

Timestamps are relative to the first timestamped source event (not first assistant).
Canonical seq values are preserved. Codex response_item records take precedence
over duplicated event_msg reasoning/message records, separately for each kind.
"""
import argparse
import datetime
import json
import math
from pathlib import Path


FIELDS = {"seq", "t_sec", "event_type", "reasoning", "text", "tool_calls", "tool_output"}


def demojibake(text):
    """Conservative UTF-8-as-GBK repair, using harvest2/decode.py's score."""
    if not text:
        return text
    try:
        raw = text.encode("gbk")
    except UnicodeError:
        raw = text.encode("gbk", errors="replace")
    fixed = raw.decode("utf-8", errors="replace")
    def score(value):
        return value.count("的") * 3 + value.count("是") - value.count("\ufffd") * 5
    return fixed if score(fixed) > score(text) else text


def decode_bytes(raw):
    if raw.startswith((b"\xff\xfe", b"\xfe\xff")):
        return demojibake(raw.decode("utf-16"))
    # BOM-less UTF-16LE is identifiable by its NUL-filled ASCII code units.
    if len(raw) > 4 and raw[1::2].count(0) > len(raw) // 5:
        return demojibake(raw.decode("utf-16le"))
    for encoding in ("utf-8-sig", "gbk"):
        try:
            return demojibake(raw.decode(encoding))
        except UnicodeError:
            pass
    return demojibake(raw.decode("utf-8", errors="replace"))


def decompress_multi(path):
    try:
        import zstandard
    except ImportError as exc:
        raise RuntimeError("Reading .zstd requires optional package zstandard") from exc
    remaining = Path(path).read_bytes()
    parts = []
    while remaining:
        obj = zstandard.ZstdDecompressor().decompressobj()
        parts.append(obj.decompress(remaining))
        if not obj.eof:
            raise ValueError("Truncated zstd frame")
        tail = obj.unused_data
        if len(tail) >= len(remaining):
            raise ValueError("zstd decompressor made no progress")
        remaining = tail
    return b"".join(parts)


def as_text(value):
    if value is None:
        return ""
    if isinstance(value, str):
        return demojibake(value)
    if isinstance(value, list):
        return "\n".join(as_text(v.get("text", v)) if isinstance(v, dict)
                         else as_text(v) for v in value)
    return json.dumps(value, ensure_ascii=False)


def validate_event(event):
    if not FIELDS.issubset(event):
        raise ValueError("Canonical event missing fields: " + ", ".join(sorted(FIELDS - event.keys())))
    if type(event["seq"]) is not int or event["seq"] < 0:
        raise ValueError("seq must be a nonnegative integer")
    if type(event["t_sec"]) not in (int, float) or not math.isfinite(event["t_sec"]):
        raise ValueError("t_sec must be finite")
    if event["event_type"] not in ("assistant", "tool_result", "meta"):
        raise ValueError("Invalid event_type")
    for key in ("reasoning", "text", "tool_output"):
        if not isinstance(event[key], str):
            raise ValueError(key + " must be a string")
    if not isinstance(event["tool_calls"], list):
        raise ValueError("tool_calls must be a list")
    for call in event["tool_calls"]:
        if not isinstance(call, dict) or not all(isinstance(call.get(k), str) for k in ("name", "arguments")):
            raise ValueError("Tool calls require string name and arguments")
    return event


def _timestamp(row, dsh=False):
    value = row.get("time") if dsh else row.get("timestamp", row.get("time"))
    if isinstance(value, (int, float)):
        return value / 1000.0 if dsh or abs(value) > 1e11 else float(value)
    if isinstance(value, str):
        try:
            dt = datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=datetime.timezone.utc)
            return dt.timestamp()
        except ValueError:
            return None
    return None


def normalize_records(rows):
    rows = list(rows)
    if not rows:
        return []
    if any("event_type" in r for r in rows):
        result = [dict(validate_event(r)) for r in rows]
        seqs = [r["seq"] for r in result]
        if any(b <= a for a, b in zip(seqs, seqs[1:])):
            raise ValueError("Canonical seq must strictly increase")
        return result
    dsh = any(r.get("type") in ("assistant/message", "tool/result", "request/header") for r in rows)
    times = [_timestamp(r, dsh) for r in rows]
    # DSH session headers lack seq; decode.py anchors on first seq/time pair.
    t0 = next((t for r, t in zip(rows, times) if t is not None and (not dsh or type(r.get("seq")) is int)), 0)
    response_kinds = {r.get("payload", {}).get("type") for r in rows if r.get("type") == "response_item"}
    result = []
    last_t = 0.0
    for index, (row, timestamp) in enumerate(zip(rows, times)):
        rel = round(timestamp - t0, 6) if timestamp is not None else last_t
        last_t = rel
        event = dict(seq=row.get("seq", index), t_sec=rel, event_type="meta",
                     reasoning="", text="", tool_calls=[], tool_output="")
        if dsh:
            kind = row.get("type", "")
            data = row.get("data") or {}
            message = data.get("message") or data
            content = message.get("content") or []
            if kind == "assistant/message":
                event["event_type"] = "assistant"
            elif kind == "tool/result":
                event["event_type"] = "tool_result"
            else:
                # tool/call mirrors the calls already embedded in assistant/message.
                continue
            for item in content:
                if not isinstance(item, dict):
                    continue
                typ = item.get("type")
                if typ in ("reasoning", "thinking"):
                    event["reasoning"] += as_text(item.get("text") or item.get("reasoning")) + "\n"
                elif typ in ("tool-call", "tool_call"):
                    event["tool_calls"].append(dict(name=as_text(item.get("name")), arguments=as_text(item.get("arguments"))))
                elif typ in ("tool-result", "tool_result") or (typ == "text" and kind == "tool/result"):
                    event["tool_output"] += as_text(item.get("text") or item.get("output")) + "\n"
                elif typ == "text":
                    event["text"] += as_text(item.get("text")) + "\n"
            if kind == "tool/result" and not event["tool_output"]:
                event["tool_output"] = as_text(data.get("output") or data.get("text"))
        else:
            payload = row.get("payload") or row
            kind = payload.get("type", "")
            if row.get("type") == "event_msg":
                if kind == "agent_reasoning" and "reasoning" not in response_kinds:
                    event.update(event_type="assistant", reasoning=as_text(payload.get("text")))
                elif kind == "agent_message" and "message" not in response_kinds:
                    event.update(event_type="assistant", text=as_text(payload.get("message") or payload.get("text")))
                else:
                    continue
            elif kind in ("reasoning", "thinking"):
                event.update(event_type="assistant", reasoning=as_text(payload.get("summary") or payload.get("content") or payload.get("text")))
            elif kind in ("message", "text"):
                if payload.get("role", "assistant") != "assistant":
                    continue
                event.update(event_type="assistant", text=as_text(payload.get("content") or payload.get("text")))
            elif kind in ("function_call", "tool_call", "custom_tool_call"):
                fn = payload.get("function") or payload
                event.update(event_type="assistant", tool_calls=[dict(name=as_text(fn.get("name")), arguments=as_text(fn.get("arguments", fn.get("input"))))])
            elif kind in ("function_call_output", "tool_result", "custom_tool_call_output"):
                event.update(event_type="tool_result", tool_output=as_text(payload.get("output", payload.get("content"))))
            else:
                continue
        for key in ("reasoning", "text", "tool_output"):
            event[key] = event[key].rstrip("\n")
        result.append(validate_event(event))
    return result


def load_events(path, stdout_file=None):
    path = Path(path)
    raw = decompress_multi(path) if path.suffix in (".zstd", ".zst") else path.read_bytes()
    rows = []
    for number, line in enumerate(decode_bytes(raw).splitlines(), 1):
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError as exc:
            raise ValueError("Invalid JSON on line %d: %s" % (number, exc)) from exc
        if not isinstance(row, dict):
            raise ValueError("Expected object on line %d" % number)
        rows.append(row)
    events = normalize_records(rows)
    # Prefer event-stream final text. Stdout is an explicitly requested fallback.
    if stdout_file and not any(e["event_type"] == "assistant" and e["text"].strip() for e in events):
        events.append(dict(seq=max((e["seq"] for e in events), default=-1) + 1,
                           t_sec=max((e["t_sec"] for e in events), default=0.0),
                           event_type="assistant", reasoning="", text=decode_bytes(Path(stdout_file).read_bytes()).strip(),
                           tool_calls=[], tool_output=""))
    return events


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input_path")
    parser.add_argument("-o", "--output", required=True)
    parser.add_argument("--stdout-file")
    args = parser.parse_args()
    if Path(args.input_path).resolve() == Path(args.output).resolve():
        parser.error("Input and output must differ")
    events = load_events(args.input_path, args.stdout_file)
    with open(args.output, "w", encoding="utf-8", newline="\n") as stream:
        for event in events:
            stream.write(json.dumps(event, ensure_ascii=False) + "\n")
    print("Normalized %d events -> %s" % (len(events), args.output))


if __name__ == "__main__":
    main()
