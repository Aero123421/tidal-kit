#!/usr/bin/env python3
"""Stream three independent completions from 127.0.0.1 to a new Momus log."""
import argparse
import concurrent.futures
import contextlib
import http.client
import json
import math
import os
import socket
import sys
import threading


ROLES = {
    "Planner": "Outline a practical, ordered plan and the main tradeoffs.",
    "Builder": "Propose a concrete solution or example implementation.",
    "Reviewer": "Identify assumptions and edge cases. Propose acceptance tests.",
}
PATH = "/v1/chat/completions"
LOOPBACK = "127.0.0.1"
MAX_PAYLOAD = 128 * 1024
MAX_BODY = 4 * 1024 * 1024
MAX_TEXT = 60 * 1024       # Leave room for a final error in Momus's 64 KiB view.
MAX_EVENTS = 8192
MAX_CHARS = 2048           # At most 12 KiB even with JSON escapes.


class Problem(Exception):
    """Only locally generated status text may be reported to the terminal."""


class Log:
    def __init__(self, path):
        self.lock = threading.Lock()
        flags = os.O_CREAT | os.O_WRONLY | os.O_EXCL | getattr(os, "O_BINARY", 0)
        self.fd = os.open(path, flags, 0o600)

    def close(self):
        os.close(self.fd)

    def emit(self, agent, **fields):
        packet = json.dumps({"agent": agent, **fields}, ensure_ascii=False,
                            allow_nan=False, separators=(",", ":"))
        view = memoryview((packet + "\n").encode("utf-8"))
        with self.lock:
            while view:
                n = os.write(self.fd, view)
                if not n:
                    raise OSError("short JSONL write")
                view = view[n:]


class Session:
    """A deadline interrupts blocking header/body reads, including slow trickles."""
    def __init__(self):
        self.lock = threading.Lock()
        self.active = set()
        self.reason = None

    def cancel(self, reason):
        with self.lock:
            self.reason = reason
            for sock in self.active:
                with contextlib.suppress(OSError):
                    sock.shutdown(socket.SHUT_RDWR)

    def check(self):
        if self.reason:
            raise Problem(self.reason)

    @contextlib.contextmanager
    def watch(self, sock):
        with self.lock:
            self.check()
            self.active.add(sock)
        try:
            yield
        finally:
            with self.lock:
                self.active.discard(sock)


def events(response, session):
    """Read LF/CRLF SSE records, including data split across multiple lines."""
    pending = bytearray()
    total = count = 0
    while True:
        session.check()
        line = response.readline(MAX_PAYLOAD + 1)
        session.check()
        if len(line) > MAX_PAYLOAD:
            raise Problem("SSE line too long")
        if not total:
            line = line.removeprefix(b"\xef\xbb\xbf")
        total += len(line)
        if total > MAX_BODY:
            raise Problem("response exceeds byte limit")
        part = line.rstrip(b"\r\n")
        if part.startswith(b"data:"):
            pending.extend(part[5:].removeprefix(b" "))
            pending.append(10)
            if len(pending) > MAX_PAYLOAD:
                raise Problem("SSE event too long")
        elif not part and pending:
            count += 1
            if count > MAX_EVENTS:
                raise Problem("too many SSE events")
            data = pending.decode("utf-8").strip()
            pending.clear()
            if data:
                yield data
        if not line:
            return


def metrics(obj):
    """Only publish explicit cumulative usage. Missing measurements stay absent."""
    usage = obj.get("usage") or {}
    if not isinstance(usage, dict):
        return {}
    result = {}
    tokens = usage.get("total_tokens")
    if tokens is None:
        a, b = usage.get("prompt_tokens"), usage.get("completion_tokens")
        if type(a) is int and type(b) is int and min(a, b) >= 0:
            tokens = a + b
    if type(tokens) is int and 0 <= tokens < 2**64:
        result["tokens"] = tokens
    usd = usage.get("cost_usd", obj.get("cost_usd"))
    if type(usd) in (int, float) and 0 <= usd <= 1e12 and math.isfinite(usd):
        result["cost_usd"] = usd
    return result


def stream(response, session):
    if response.status != 200:
        raise Problem(f"HTTP {response.status}")
    if response.headers.get_content_type() != "text/event-stream":
        raise Problem("server did not return an SSE stream")
    if response.getheader("Content-Encoding", "identity").lower() != "identity":
        raise Problem("unsupported response encoding")
    finished = False
    total = 0
    for payload in events(response, session):
        if payload == "[DONE]":
            finished = True
            break
        obj = json.loads(payload)
        if not isinstance(obj, dict) or "error" in obj:
            raise Problem("invalid response or server error")
        counts = metrics(obj)
        choices = obj.get("choices", [])
        if not isinstance(choices, list):
            raise Problem("invalid choices")
        if choices:
            choice = choices[0]
            if not isinstance(choice, dict):
                raise Problem("invalid choice")
            delta = choice.get("delta") or {}
            if not isinstance(delta, dict):
                raise Problem("invalid delta")
            content = delta.get("content")
            if content is not None and not isinstance(content, str):
                raise Problem("expected text content")
            if content:
                total += len(content.encode("utf-8"))
                if total > MAX_TEXT:
                    raise Problem("text exceeds 60 KiB")
                for start in range(0, len(content), MAX_CHARS):
                    yield {"text": content[start:start+MAX_CHARS]}
            if choice.get("finish_reason"):
                finished = True
        if counts:
            yield counts
    if not finished:
        raise Problem("stream ended before completion")
    if not total:
        raise Problem("no text received")


def completion(agent, options, session):
    system = (f"You are the {agent}. {ROLES[agent]} Respond in the user's language "
              "with concise Markdown. You cannot access any files or other agents. "
              "Do not claim to have run tools or tests.")
    body = {"model": options.model, "stream": True, "max_tokens": options.max_tokens,
            "messages": [{"role": "system", "content": system},
                         {"role": "user", "content": options.task}]}
    if not options.no_usage:
        body["stream_options"] = {"include_usage": True}
    session.check()
    conn = http.client.HTTPConnection(LOOPBACK, options.port, timeout=min(5, options.timeout))
    try:
        conn.connect()
        conn.sock.settimeout(options.timeout)
        with session.watch(conn.sock):
            conn.request("POST", PATH, json.dumps(body, ensure_ascii=False).encode("utf-8"),
                         {"Content-Type": "application/json", "Accept": "text/event-stream",
                          "Connection": "close"})
            with conn.getresponse() as response:
                yield from stream(response, session)
    except (TimeoutError, socket.timeout):
        raise Problem("request timed out") from None
    except (OSError, http.client.HTTPException):
        raise Problem(session.reason or "local connection failed") from None
    except (ValueError, RecursionError):
        raise Problem("invalid UTF-8 or JSON response") from None
    finally:
        conn.close()


def worker(agent, options, session, log):
    log.emit(agent, state="running")
    try:
        with contextlib.closing(completion(agent, options, session)) as chunks:
            for fields in chunks:
                log.emit(agent, **fields)
        session.check()
    except Problem as error:
        log.emit(agent, state="error", text=f"\n\n> {error}\n")
        return str(error)
    log.emit(agent, state="done")
    return None


def run(options, log):
    session = Session()
    timer = threading.Timer(options.timeout, session.cancel, args=("deadline exceeded",))
    timer.daemon = True
    for agent in ROLES:
        log.emit(agent, state="waiting")
    failed = False
    timer.start()
    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=len(ROLES)) as pool:
            try:
                tasks = {pool.submit(worker, a, options, session, log): a for a in ROLES}
                for task in concurrent.futures.as_completed(tasks):
                    problem = task.result()
                    print(f"{tasks[task]}: {problem or 'done'}", file=sys.stderr)
                    failed |= problem is not None
            except BaseException:
                session.cancel("session cancelled")
                raise
    finally:
        timer.cancel()
        timer.join()
    return int(failed)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--model", required=True, help="model identifier served locally")
    parser.add_argument("--port", type=int, default=1234, help="loopback port (default 1234)")
    parser.add_argument("--out", required=True, help="new JSONL file, never overwritten")
    parser.add_argument("--timeout", type=int, default=120, help="overall deadline in seconds (1..600)")
    parser.add_argument("--max-tokens", type=int, default=2048, help="per role (1..8192)")
    parser.add_argument("--no-usage", action="store_true", help="omit stream_options for older servers")
    parser.add_argument("task")
    opt = parser.parse_args(argv)
    for flag, value, limit in [("--port", opt.port, 65535), ("--timeout", opt.timeout, 600),
                               ("--max-tokens", opt.max_tokens, 8192)]:
        if not 1 <= value <= limit:
            parser.error(f"{flag} must be in 1..{limit}")
    for name, text, limit in [("model", opt.model, 256), ("task", opt.task, 32 * 1024)]:
        try:
            length = len(text.encode("utf-8"))
        except UnicodeError:
            parser.error(f"{name} must be valid Unicode")
        if not text.strip() or length > limit:
            parser.error(f"{name} must be nonempty and at most {limit} UTF-8 bytes")
    try:
        with contextlib.closing(Log(opt.out)) as log:
            return run(opt, log)
    except FileExistsError:
        print("Output already exists. Choose a new --out path.", file=sys.stderr)
        return 2
    except OSError:
        print("Could not create or write the JSONL file.", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
