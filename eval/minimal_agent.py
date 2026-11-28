#!/usr/bin/env python3
"""Minimal OpenAI-compatible chat-completions agent for workspace evaluation.

The file tools confine paths to the configured workspace, including symlink
targets.  ``run_command`` is deliberately different: a shell command is not an
OS sandbox and can read or modify paths outside the workspace.  Audit command
activity separately when confinement is required.
"""

from __future__ import annotations

import argparse
import json
import locale
import math
import os
from pathlib import Path
import signal
import subprocess
import sys
import time
from typing import Any, Iterable, Mapping, Sequence
import urllib.error
import urllib.parse
import urllib.request


DEFAULT_BASE_URL = "https://api.openai.com/v1"
DEFAULT_MODEL_ENV = "OPENAI_MODEL"
DEFAULT_API_KEY_ENV = "OPENAI_API_KEY"
EVENT_TYPES = frozenset({"assistant", "tool_result", "meta"})
EVENT_KEYS = (
    "seq",
    "t_sec",
    "event_type",
    "reasoning",
    "text",
    "tool_calls",
    "tool_output",
)

_TOOL_DEFINITIONS: tuple[dict[str, Any], ...] = (
    {
        "type": "function",
        "function": {
            "name": "read_file",
            "description": "Read a UTF-8 text file inside the workspace.",
            "parameters": {
                "type": "object",
                "properties": {
                    "path": {
                        "type": "string",
                        "description": "Workspace-relative or absolute in-workspace path.",
                    }
                },
                "required": ["path"],
                "additionalProperties": False,
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "write_file",
            "description": "Write UTF-8 text to a file inside the workspace.",
            "parameters": {
                "type": "object",
                "properties": {
                    "path": {
                        "type": "string",
                        "description": "Workspace-relative or absolute in-workspace path.",
                    },
                    "content": {
                        "type": "string",
                        "description": "Complete UTF-8 text to write.",
                    },
                },
                "required": ["path", "content"],
                "additionalProperties": False,
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "list_dir",
            "description": "List entries in a directory inside the workspace.",
            "parameters": {
                "type": "object",
                "properties": {
                    "path": {
                        "type": "string",
                        "description": "Workspace-relative or absolute in-workspace path.",
                        "default": ".",
                    }
                },
                "required": [],
                "additionalProperties": False,
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "run_command",
            "description": (
                "Run a shell command in the working directory and capture stdout/stderr."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "command": {
                        "type": "string",
                        "description": "Shell command to run.",
                    },
                    "timeout": {
                        "type": "number",
                        "description": "Positive timeout in seconds.",
                        "default": 300,
                        "exclusiveMinimum": 0,
                    },
                },
                "required": ["command"],
                "additionalProperties": False,
            },
        },
    },
)


def tool_definitions() -> list[dict[str, Any]]:
    """Return a fresh copy of the chat-completions tool schema."""

    return json.loads(json.dumps(_TOOL_DEFINITIONS))


def _validate_tool_definitions() -> None:
    expected = {"read_file", "write_file", "list_dir", "run_command"}
    names = {
        item.get("function", {}).get("name")
        for item in _TOOL_DEFINITIONS
        if isinstance(item, dict)
    }
    if names != expected or len(_TOOL_DEFINITIONS) != len(expected):
        raise RuntimeError("tool schema names do not match the implemented tools")
    for item in _TOOL_DEFINITIONS:
        function = item.get("function")
        if item.get("type") != "function" or not isinstance(function, dict):
            raise RuntimeError("invalid tool schema")
        parameters = function.get("parameters")
        if not isinstance(parameters, dict) or parameters.get("type") != "object":
            raise RuntimeError(f"invalid parameters schema for {function.get('name')}")


def _is_within(root: Path, candidate: Path) -> bool:
    try:
        common = os.path.commonpath(
            (os.path.normcase(str(root)), os.path.normcase(str(candidate)))
        )
    except ValueError:
        return False
    return common == os.path.normcase(str(root))


def _create_kill_on_close_job() -> int | None:
    """Create a Win32 Job Object configured to kill all descendants when closed."""

    if os.name != "nt":
        return None
    try:
        import ctypes
        from ctypes import wintypes
    except (ImportError, OSError):
        return None
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.CreateJobObjectW.restype = wintypes.HANDLE
    kernel32.CreateJobObjectW.argtypes = [wintypes.LPVOID, wintypes.LPCWSTR]
    kernel32.SetInformationJobObject.restype = wintypes.BOOL
    kernel32.SetInformationJobObject.argtypes = [wintypes.HANDLE, ctypes.c_int, wintypes.LPVOID, wintypes.DWORD]
    kernel32.AssignProcessToJobObject.restype = wintypes.BOOL
    kernel32.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
    kernel32.TerminateJobObject.restype = wintypes.BOOL
    kernel32.TerminateJobObject.argtypes = [wintypes.HANDLE, wintypes.UINT]
    kernel32.CloseHandle.restype = wintypes.BOOL
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]

    job = kernel32.CreateJobObjectW(None, None)
    if not job:
        return None

    class _BasicLimit(ctypes.Structure):
        _fields_ = [
            ("PerProcessUserTimeLimit", ctypes.c_int64),
            ("PerJobUserTimeLimit", ctypes.c_int64),
            ("LimitFlags", wintypes.DWORD),
            ("MinimumWorkingSetSize", ctypes.c_size_t),
            ("MaximumWorkingSetSize", ctypes.c_size_t),
            ("ActiveProcessLimit", wintypes.DWORD),
            ("Affinity", ctypes.c_size_t),
            ("PriorityClass", wintypes.DWORD),
            ("SchedulingClass", wintypes.DWORD),
        ]

    class _IoCounters(ctypes.Structure):
        _fields_ = [("ReadOperationCount", ctypes.c_uint64)] * 6

    class _ExtendedLimit(ctypes.Structure):
        _fields_ = [
            ("BasicLimitInformation", _BasicLimit),
            ("IoInfo", _IoCounters),
            ("ProcessMemoryLimit", ctypes.c_size_t),
            ("JobMemoryLimit", ctypes.c_size_t),
            ("PeakProcessMemoryUsed", ctypes.c_size_t),
            ("PeakJobMemoryUsed", ctypes.c_size_t),
        ]

    info = _ExtendedLimit()
    info.BasicLimitInformation.LimitFlags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    ok = kernel32.SetInformationJobObject(job, 9, ctypes.byref(info), ctypes.sizeof(info))
    if not ok:
        kernel32.CloseHandle(job)
        return None
    return int(job)


def _assign_win_job(job: int | None, proc: subprocess.Popen[bytes]) -> None:
    if job is None or os.name != "nt":
        return
    try:
        import ctypes
        from ctypes import wintypes
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
        kernel32.AssignProcessToJobObject(wintypes.HANDLE(job), wintypes.HANDLE(int(proc._handle)))
    except (ImportError, OSError):
        pass


def _close_win_job(job: int | None, *, terminate: bool = False) -> None:
    if job is None or os.name != "nt":
        return
    try:
        import ctypes
        from ctypes import wintypes
    except (ImportError, OSError):
        return
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.TerminateJobObject.argtypes = [wintypes.HANDLE, wintypes.UINT]
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    if terminate:
        kernel32.TerminateJobObject(wintypes.HANDLE(job), 1)
    kernel32.CloseHandle(wintypes.HANDLE(job))


def _decode_process_output(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, str):
        return value
    if not isinstance(value, (bytes, bytearray)):
        return str(value)
    raw = bytes(value)
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        pass
    preferred = locale.getpreferredencoding(False)
    try:
        return raw.decode(preferred)
    except (LookupError, UnicodeDecodeError):
        return raw.decode("utf-8", errors="replace")


class WorkspaceTools:
    """Filesystem and shell tools rooted at a workspace.

    ``resolve_path`` follows existing symlinks and rejects a lexical or
    symlinked target outside the workspace with ``PermissionError``.
    """

    def __init__(self, workspace: str | os.PathLike[str]) -> None:
        self.workspace = Path(workspace).expanduser().resolve(strict=False)

    def resolve_path(self, path: str | os.PathLike[str]) -> Path:
        try:
            raw = os.fspath(path)
        except TypeError as exc:
            raise TypeError("path must be a string or path-like object") from exc
        if not isinstance(raw, str):
            raise TypeError("path must decode to text")
        if "\x00" in raw:
            raise ValueError("path contains a NUL byte")

        candidate = Path(raw)
        if not candidate.is_absolute():
            candidate = self.workspace / candidate
        resolved = candidate.resolve(strict=False)
        if not _is_within(self.workspace, resolved):
            raise PermissionError(f"path escapes workspace: {raw!r}")
        return resolved

    def read_file(self, path: str | os.PathLike[str]) -> str:
        target = self.resolve_path(path)
        with target.open("r", encoding="utf-8", newline="") as handle:
            return handle.read()

    def write_file(
        self, path: str | os.PathLike[str], content: str
    ) -> str:
        if not isinstance(content, str):
            raise TypeError("content must be a string")
        target = self.resolve_path(path)
        target.parent.mkdir(parents=True, exist_ok=True)
        target = self.resolve_path(target)
        with target.open("w", encoding="utf-8", newline="\n") as handle:
            handle.write(content)
        return f"wrote {len(content.encode('utf-8'))} bytes to {target}"

    def list_dir(self, path: str | os.PathLike[str] = ".") -> list[str]:
        target = self.resolve_path(path)
        return sorted(child.name for child in target.iterdir())

    def run_command(self, command: str, timeout: float = 300) -> dict[str, Any]:
        """Run a shell command from the workspace and capture all output.

        This method is intentionally not confined.  It is not an OS sandbox:
        arbitrary commands can access files, processes, and networks outside
        the workspace.  Use a separate hygiene audit when that matters.
        """

        if not isinstance(command, str) or not command:
            raise ValueError("command must be a non-empty string")
        if (
            isinstance(timeout, bool)
            or not isinstance(timeout, (int, float))
            or not math.isfinite(float(timeout))
            or float(timeout) <= 0
        ):
            raise ValueError("timeout must be a positive finite number")

        def _cap(text: str, limit: int = 32000) -> str:
            if len(text) <= limit:
                return text
            half = limit // 2
            return text[:half] + f"\n...[truncated {len(text) - limit} chars]...\n" + text[-half:]

        popen_kwargs: dict[str, Any] = {
            "cwd": str(self.workspace),
            "shell": True,
            "stdout": subprocess.PIPE,
            "stderr": subprocess.PIPE,
        }
        if os.name == "nt":
            popen_kwargs["creationflags"] = getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
        else:
            popen_kwargs["start_new_session"] = True

        job = _create_kill_on_close_job()
        proc = subprocess.Popen(command, **popen_kwargs)
        _assign_win_job(job, proc)
        try:
            stdout_bytes, stderr_bytes = proc.communicate(timeout=float(timeout))
        except subprocess.TimeoutExpired as exc:
            # Terminate the full process tree so descendants cannot hold pipes open.
            if job is not None:
                _close_win_job(job, terminate=True)
                job = None
            elif os.name == "nt":
                subprocess.run(
                    ["taskkill", "/PID", str(proc.pid), "/T", "/F"],
                    capture_output=True,
                    check=False,
                )
            else:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except OSError:
                    proc.kill()
            try:
                stdout_bytes, stderr_bytes = proc.communicate(timeout=5.0)
            except subprocess.TimeoutExpired:
                proc.kill()
                stdout_bytes = exc.stdout or b""
                stderr_bytes = exc.stderr or b""
            return {
                "command": command,
                "exit_code": None,
                "timed_out": True,
                "stdout": _cap(_decode_process_output(stdout_bytes)),
                "stderr": _cap(_decode_process_output(stderr_bytes)),
            }
        finally:
            _close_win_job(job, terminate=False)
        return {
            "command": command,
            "exit_code": proc.returncode,
            "timed_out": False,
            "stdout": _cap(_decode_process_output(stdout_bytes)),
            "stderr": _cap(_decode_process_output(stderr_bytes)),
        }


class CanonicalEventLog:
    """Create a new canonical JSONL event log."""

    def __init__(self, path: str | os.PathLike[str]) -> None:
        self.path = Path(path).expanduser().resolve(strict=False)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._handle = self.path.open("x", encoding="utf-8", newline="\n")
        self._started = time.monotonic()
        self._seq = 0

    def emit(
        self,
        event_type: str,
        *,
        reasoning: str = "",
        text: str = "",
        tool_calls: Sequence[Mapping[str, str]] | None = None,
        tool_output: str = "",
    ) -> None:
        if event_type not in EVENT_TYPES:
            raise ValueError(f"invalid event_type: {event_type!r}")
        if not all(isinstance(value, str) for value in (reasoning, text, tool_output)):
            raise TypeError("reasoning, text, and tool_output must be strings")

        calls: list[dict[str, str]] = []
        for call in tool_calls or ():
            name = call.get("name")
            arguments = call.get("arguments")
            if not isinstance(name, str) or not isinstance(arguments, str):
                raise TypeError("tool calls require string name and arguments")
            calls.append({"name": name, "arguments": arguments})

        self._seq += 1
        event = {
            "seq": self._seq,
            "t_sec": float(max(0.0, time.monotonic() - self._started)),
            "event_type": event_type,
            "reasoning": reasoning,
            "text": text,
            "tool_calls": calls,
            "tool_output": tool_output,
        }
        if tuple(event) != EVENT_KEYS:
            raise AssertionError("canonical event shape changed")
        self._handle.write(
            json.dumps(
                event,
                ensure_ascii=False,
                allow_nan=False,
                separators=(",", ":"),
            )
            + "\n"
        )
        self._handle.flush()

    def close(self) -> None:
        self._handle.close()

    def __enter__(self) -> "CanonicalEventLog":
        return self

    def __exit__(self, *_exc: object) -> None:
        self.close()


class ApiDataError(RuntimeError):
    """The completion endpoint returned malformed or unusable data."""


def _flatten_text(value: Any, field: str) -> str:
    if value is None:
        return ""
    if isinstance(value, str):
        return value
    if isinstance(value, list):
        parts: list[str] = []
        for item in value:
            if isinstance(item, str):
                parts.append(item)
            elif isinstance(item, dict) and isinstance(item.get("text"), str):
                parts.append(item["text"])
            elif isinstance(item, dict) and item.get("type") == "reasoning":
                nested = item.get("reasoning")
                if isinstance(nested, str):
                    parts.append(nested)
                elif nested is not None:
                    raise ApiDataError(f"{field} contains invalid reasoning data")
            else:
                raise ApiDataError(f"{field} contains an unsupported content item")
        return "".join(parts)
    raise ApiDataError(f"{field} must be a string, null, or supported content list")


def _normalize_tool_arguments(value: Any) -> str:
    if isinstance(value, str):
        return value
    if isinstance(value, (dict, list)):
        try:
            return json.dumps(
                value, ensure_ascii=False, allow_nan=False, separators=(",", ":")
            )
        except (TypeError, ValueError) as exc:
            raise ApiDataError("tool arguments are not JSON serializable") from exc
    raise ApiDataError("tool-call arguments must be a JSON string or object")


def _parse_completion(data: Any, turn_index: int) -> dict[str, Any]:
    if not isinstance(data, dict):
        raise ApiDataError("completion response must be a JSON object")
    if isinstance(data.get("error"), dict):
        message = data["error"].get("message")
        raise ApiDataError(
            "completion returned an error: "
            + (message if isinstance(message, str) else json.dumps(data["error"]))
        )
    choices = data.get("choices")
    if not isinstance(choices, list) or not choices:
        raise ApiDataError("completion response has no choices")
    choice = choices[0]
    if not isinstance(choice, dict):
        raise ApiDataError("completion choice must be an object")
    message = choice.get("message")
    if not isinstance(message, dict):
        raise ApiDataError("completion choice has no message object")
    if message.get("role") not in (None, "assistant"):
        raise ApiDataError("completion message role must be assistant")

    content = message.get("content")
    text = _flatten_text(content, "content")
    if not text and isinstance(message.get("text"), str):
        text = message["text"]
    refusal = message.get("refusal")
    if refusal is not None:
        if not isinstance(refusal, str):
            raise ApiDataError("message refusal must be a string or null")
        if refusal:
            text = text + ("\n" if text else "") + refusal

    reasoning_parts: list[str] = []
    reasoning_fields: dict[str, Any] = {}
    for key in ("reasoning", "reasoning_content"):
        value = message.get(key)
        if value is None:
            continue
        flattened = _flatten_text(value, key)
        reasoning_fields[key] = value
        if flattened and flattened not in reasoning_parts:
            reasoning_parts.append(flattened)
    reasoning = "\n".join(reasoning_parts)

    raw_calls = message.get("tool_calls")
    if raw_calls is None:
        raw_calls = []
    if not isinstance(raw_calls, list):
        raise ApiDataError("message tool_calls must be a list")

    canonical_calls: list[dict[str, str]] = []
    api_calls: list[dict[str, Any]] = []
    for index, raw_call in enumerate(raw_calls):
        if not isinstance(raw_call, dict):
            raise ApiDataError("each tool call must be an object")
        if raw_call.get("type") not in (None, "function"):
            raise ApiDataError("only function tool calls are supported")
        function = raw_call.get("function")
        if not isinstance(function, dict):
            raise ApiDataError("tool call has no function object")
        name = function.get("name")
        if not isinstance(name, str) or not name:
            raise ApiDataError("function tool call has no name")
        arguments = _normalize_tool_arguments(function.get("arguments"))
        call_id = raw_call.get("id")
        if call_id is None:
            call_id = f"call_{turn_index}_{index}"
        elif not isinstance(call_id, str) or not call_id:
            raise ApiDataError("tool call id must be a non-empty string")

        canonical_calls.append({"name": name, "arguments": arguments})
        api_calls.append(
            {
                "id": call_id,
                "type": "function",
                "function": {"name": name, "arguments": arguments},
            }
        )

    if not text and not reasoning and not api_calls:
        raise ApiDataError("assistant message has no text, reasoning, or tool calls")

    api_message: dict[str, Any] = {
        "role": "assistant",
        "content": text if text else None,
    }
    api_message.update(reasoning_fields)
    if api_calls:
        api_message["tool_calls"] = api_calls
    return {
        "reasoning": reasoning,
        "text": text,
        "tool_calls": canonical_calls,
        "api_message": api_message,
        "api_tool_calls": api_calls,
    }


def _validate_base_url(base_url: str) -> str:
    value = base_url.strip().rstrip("/")
    parsed = urllib.parse.urlsplit(value)
    if parsed.scheme not in {"http", "https"} or not parsed.netloc:
        raise ValueError("base URL must be an absolute http(s) URL")
    return value


def _completion_url(base_url: str) -> str:
    base = _validate_base_url(base_url)
    parsed = urllib.parse.urlsplit(base)
    path = parsed.path.rstrip("/")
    if path.endswith("/chat/completions"):
        completion_path = path
    elif not path:
        completion_path = "/v1/chat/completions"
    else:
        completion_path = path + "/chat/completions"
    return urllib.parse.urlunsplit(
        (parsed.scheme, parsed.netloc, completion_path, parsed.query, parsed.fragment)
    )


def _request_completion(
    *,
    base_url: str,
    api_key: str,
    model: str,
    messages: list[dict[str, Any]],
    timeout: float,
) -> dict[str, Any]:
    payload = {
        "model": model,
        "messages": messages,
        "tools": tool_definitions(),
        "tool_choice": "auto",
    }
    request = urllib.request.Request(
        _completion_url(base_url),
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "riemann-shock-box-minimal-agent/1",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            raw = response.read()
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        raise ApiDataError(
            f"chat-completions HTTP {exc.code}: {body[:2000]}"
        ) from exc
    except urllib.error.URLError as exc:
        raise ApiDataError(f"chat-completions request failed: {exc.reason}") from exc

    try:
        decoded = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ApiDataError("chat-completions response is not valid UTF-8 JSON") from exc
    if not isinstance(decoded, dict):
        raise ApiDataError("completion response must be a JSON object")
    return decoded


def _json_tool_output(value: Any) -> str:
    if isinstance(value, str):
        return value
    return json.dumps(
        value, ensure_ascii=False, allow_nan=False, separators=(",", ":")
    )


def _execute_tool_call(
    tools: WorkspaceTools, name: str, arguments_text: str
) -> str:
    try:
        arguments = json.loads(arguments_text) if arguments_text.strip() else {}
        if not isinstance(arguments, dict):
            raise ValueError("tool arguments must decode to a JSON object")

        if name == "read_file":
            return tools.read_file(arguments["path"])
        if name == "write_file":
            return tools.write_file(arguments["path"], arguments["content"])
        if name == "list_dir":
            return _json_tool_output(tools.list_dir(arguments.get("path", ".")))
        if name == "run_command":
            timeout = arguments.get("timeout", 300)
            return _json_tool_output(
                tools.run_command(arguments["command"], timeout=timeout)
            )
        raise ValueError(f"unknown tool: {name}")
    except Exception as exc:
        return f"{type(exc).__name__}: {exc}"


def run_agent(
    *,
    workspace: Path,
    prompt: str,
    base_url: str,
    api_key: str,
    model: str,
    log_path: Path,
    max_turns: int,
    timeout: float,
) -> str:
    """Run the tool loop and return the final assistant text."""

    tools = WorkspaceTools(workspace)
    messages: list[dict[str, Any]] = [{"role": "user", "content": prompt}]

    with CanonicalEventLog(log_path) as event_log:
        try:
            run_config = {
                "model": model,
                "base_url": base_url,
                "workspace": str(workspace),
                "max_turns": max_turns,
                "timeout": timeout,
            }
            event_log.emit(
                "meta",
                text=json.dumps(
                    run_config,
                    ensure_ascii=False,
                    allow_nan=False,
                    separators=(",", ":"),
                ),
            )
            for turn_index in range(1, max_turns + 1):
                response = _request_completion(
                    base_url=base_url,
                    api_key=api_key,
                    model=model,
                    messages=messages,
                    timeout=timeout,
                )
                parsed = _parse_completion(response, turn_index)
                api_calls = parsed["api_tool_calls"]
                event_log.emit(
                    "assistant",
                    reasoning=parsed["reasoning"],
                    text=parsed["text"],
                    tool_calls=parsed["tool_calls"],
                )
                messages.append(parsed["api_message"])

                if not api_calls:
                    return parsed["text"]

                for call in api_calls:
                    function = call["function"]
                    output = _execute_tool_call(
                        tools, function["name"], function["arguments"]
                    )
                    event_log.emit("tool_result", tool_output=output)
                    messages.append(
                        {
                            "role": "tool",
                            "tool_call_id": call["id"],
                            "name": function["name"],
                            "content": output,
                        }
                    )

            raise RuntimeError(
                f"maximum number of turns reached ({max_turns})"
            )
        except KeyboardInterrupt:
            event_log.emit("meta", text="interrupted")
            raise
        except Exception as exc:
            event_log.emit("meta", text=f"{type(exc).__name__}: {exc}")
            raise


def _positive_int(value: str) -> int:
    try:
        parsed = int(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("must be an integer") from exc
    if parsed <= 0:
        raise argparse.ArgumentTypeError("must be positive")
    return parsed


def _positive_float(value: str) -> float:
    try:
        parsed = float(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("must be a number") from exc
    if not math.isfinite(parsed) or parsed <= 0:
        raise argparse.ArgumentTypeError("must be a positive finite number")
    return parsed


def _read_prompt(path: str | os.PathLike[str]) -> str:
    prompt_path = Path(path).expanduser().resolve(strict=False)
    try:
        return prompt_path.read_text(encoding="utf-8")
    except UnicodeDecodeError as exc:
        raise ValueError(f"prompt file is not valid UTF-8: {prompt_path}") from exc


def _prepare_workspace(raw_path: str | os.PathLike[str], *, create: bool) -> Path:
    planned = Path(raw_path).expanduser().resolve(strict=False)
    if planned.exists():
        if not planned.is_dir():
            raise ValueError(f"workspace is not a directory: {planned}")
    else:
        if not create:
            raise FileNotFoundError(f"workspace does not exist: {planned}")
        planned.mkdir(parents=True, exist_ok=True)
    return planned.resolve(strict=True)


def _dry_run(
    workspace: Path,
    prompt_file: str | None,
    base_url: str,
    model: str | None,
    log_path: Path,
) -> int:
    _validate_tool_definitions()
    tools = WorkspaceTools(workspace)
    if tools.resolve_path(".") != workspace:
        raise RuntimeError("workspace resolution is not stable")
    if workspace.parent != workspace:
        try:
            tools.resolve_path("..")
        except PermissionError:
            pass
        else:
            raise RuntimeError("workspace escape validation failed")
    if prompt_file:
        _read_prompt(prompt_file)

    result = {
        "dry_run": True,
        "workspace": str(workspace),
        "log": str(log_path),
        "base_url": _validate_base_url(base_url),
        "model": model,
        "tools": [
            item["function"]["name"] for item in tool_definitions()
        ],
    }
    print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Minimal OpenAI-compatible chat-completions tool harness."
    )
    parser.add_argument("--workspace", required=True)
    parser.add_argument("--prompt-file")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument(
        "--base-url",
        default=os.environ.get("OPENAI_BASE_URL", DEFAULT_BASE_URL),
    )
    parser.add_argument("--model", default=os.environ.get(DEFAULT_MODEL_ENV))
    parser.add_argument("--api-key-env", default=DEFAULT_API_KEY_ENV)
    parser.add_argument("--log")
    parser.add_argument("--max-turns", type=_positive_int, default=60)
    parser.add_argument("--timeout", type=_positive_float, default=300.0)
    return parser


def main(argv: Iterable[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(list(argv) if argv is not None else None)

    try:
        workspace = _prepare_workspace(args.workspace, create=args.dry_run)
        log_path = (
            Path(args.log).expanduser().resolve(strict=False)
            if args.log
            else (workspace / "agent-log.jsonl").resolve(strict=False)
        )
        base_url = _validate_base_url(args.base_url)
        prompt_path = (
            Path(args.prompt_file).expanduser().resolve(strict=False)
            if args.prompt_file
            else None
        )
        if prompt_path is not None and prompt_path == log_path:
            parser.error("--prompt-file and --log must refer to different files")

        if args.dry_run:
            return _dry_run(
                workspace,
                str(prompt_path) if prompt_path is not None else None,
                base_url,
                args.model,
                log_path,
            )

        if not args.prompt_file:
            parser.error("--prompt-file is required unless --dry-run is used")
        if not args.model:
            parser.error(
                f"--model is required unless {DEFAULT_MODEL_ENV} is set"
            )
        api_key = os.environ.get(args.api_key_env)
        if not api_key:
            parser.error(
                f"environment variable {args.api_key_env!r} is not set"
            )

        prompt = _read_prompt(prompt_path)
        final_text = run_agent(
            workspace=workspace,
            prompt=prompt,
            base_url=base_url,
            api_key=api_key,
            model=args.model,
            log_path=log_path,
            max_turns=args.max_turns,
            timeout=args.timeout,
        )
        if final_text:
            print(final_text)
        return 0
    except KeyboardInterrupt:
        return 130
    except Exception as exc:
        print(f"{type(exc).__name__}: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
