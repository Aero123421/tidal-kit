"""Standard-library integration tests. No installed model or external server."""
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import unittest

CLIENT = Path(__file__).resolve().parent.parent / "examples" / "local_agents.py"
TASK = "日本語で計画を立てて"
NAMES = ("Planner", "Builder", "Reviewer")


def sse(data):
    return b"data: " + json.dumps(data, ensure_ascii=False).encode("utf-8") + b"\r\n\r\n"


def text(content):
    return sse({"choices": [{"delta": {"content": content}}]})


@contextmanager
def server(respond):
    requests = []
    lock = threading.Lock()

    class Mock(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *args):
            pass

        def do_POST(self):
            doc = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            with lock:
                requests.append((self.path, self.headers, doc))
            actor = doc["messages"][0]["content"].split(".")[0].split()[-1]
            try:
                respond(self, actor)
            except (BrokenPipeError, ConnectionResetError):
                pass

        def start(self, status=200, **headers):
            self.send_response(status)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Connection", "close")
            for name, value in headers.items():
                self.send_header(name, value)
            self.end_headers()

    with ThreadingHTTPServer(("127.0.0.1", 0), Mock) as httpd:
        thread = threading.Thread(target=httpd.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        try:
            yield httpd.server_port, requests
        finally:
            httpd.shutdown()
            thread.join()


class LocalAgents(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "agents.jsonl"

    def client(self, port, *opts):
        cmd = [sys.executable, str(CLIENT), "--model", "test-model", "--port", str(port),
               "--out", str(self.path), *opts, TASK]
        return subprocess.run(cmd, capture_output=True, timeout=8, cwd=self.path.parent)

    def records(self):
        rows = self.path.read_bytes().split(b"\n")
        self.assertEqual(rows.pop(), b"")
        self.assertTrue(all(len(row) <= 32768 for row in rows))
        records = [json.loads(row) for row in rows]
        self.assertEqual([event["agent"] for event in records[:3]], list(NAMES))
        return {a: [e for e in records if e["agent"] == a] for a in NAMES}

    def test_parallel_utf8_chunked_sse_and_exclusive_log(self):
        concurrent = threading.Barrier(3, timeout=3)
        expected = "# 海\n\n🌊 " + "潮" * 6000 + "\r\n</example>"

        def reply(req, name):
            concurrent.wait()
            req.start(**{"Transfer-Encoding": "chunked"})
            prefix = b': ping\r\n\r\ndata: {"choices":\r\ndata: [{"delta": {"role":"assistant"}}]}\r\n\r\n'
            usage = sse({"choices": [], "usage": {"total_tokens": 611, "cost_usd": 0.012}})
            payload = prefix + text(expected[:6]) + text(expected[6:]) + usage + b"data: [DONE]\n\n"
            for i in range(0, len(payload), 127):
                block = payload[i:i + 127]
                req.wfile.write(f"{len(block):x}\r\n".encode() + block + b"\r\n")
            req.wfile.write(b"0\r\n\r\n")

        with server(reply) as (port, requests):
            r = self.client(port, "--timeout", "6")
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(r.stdout, b"")
            saved = self.path.read_bytes()
            self.assertEqual(self.client(port).returncode, 2)
            self.assertEqual(self.path.read_bytes(), saved)
            if os.name == "posix":
                self.assertEqual(self.path.stat().st_mode & 0o077, 0)
            self.assertEqual(len(requests), 3)
            for path, headers, doc in requests:
                self.assertEqual(path, "/v1/chat/completions")
                self.assertEqual(headers["Host"], f"127.0.0.1:{port}")
                self.assertNotIn("Authorization", headers)
                self.assertTrue(doc["stream"])
                self.assertTrue(doc["stream_options"]["include_usage"])
                self.assertEqual(doc["messages"][1], {"role": "user", "content": TASK})
                self.assertEqual(doc["model"], "test-model")
                self.assertNotIn("tools", doc)
            for records in self.records().values():
                self.assertEqual([e["state"] for e in records if "state" in e],
                                 ["waiting", "running", "done"])
                self.assertEqual("".join(e.get("text", "") for e in records), expected)
                self.assertEqual([e["tokens"] for e in records if "tokens" in e], [611])
                self.assertEqual([e["cost_usd"] for e in records if "cost_usd" in e], [0.012])

    def test_independent_state_no_redirect_no_usage_and_truncated_stream(self):
        def reply(req, name):
            if name == "Reviewer":
                req.start(307, Location="/forbidden")
            else:
                req.start()
                req.wfile.write(text(name))
                if name == "Builder":
                    req.wfile.write(sse({"choices": [{"finish_reason": "stop", "delta": {}}]}))
        with server(reply) as (port, requests):
            r = self.client(port, "--no-usage")
            self.assertEqual(r.returncode, 1, r.stderr)
            entries = self.records()
            self.assertEqual(entries["Builder"][-1]["state"], "done")
            self.assertEqual(entries["Planner"][-1]["state"], "error")
            self.assertIn("307", entries["Reviewer"][-1]["text"])
            self.assertEqual(len(requests), 3)
            self.assertTrue(all("stream_options" not in d for _, _, d in requests))
            self.assertTrue(all("tokens" not in e and "cost_usd" not in e
                                for rec in entries.values() for e in rec))

    def test_invalid_and_oversized_data_are_bounded(self):
        def reply(req, name):
            req.start()
            if name == "Planner":
                req.wfile.write(b"data: \xff\n\n")
            elif name == "Builder":
                req.wfile.write(text("z" * 65000))
            else:
                req.wfile.write(b"data: " + b"x" * (128 * 1024) + b"\n\n")
        with server(reply) as (port, _):
            r = self.client(port)
            self.assertEqual(r.returncode, 1)
            self.assertNotIn(b"Traceback", r.stderr)
            self.assertLess(self.path.stat().st_size, 2048)
            for rec in self.records().values():
                self.assertEqual(rec[-1]["state"], "error")

    def test_deadline_interrupts_slow_trickle(self):
        def reply(req, name):
            req.start()
            for _ in range(50):
                req.wfile.write(b": keepalive\n\n")
                time.sleep(0.1)

        with server(reply) as (port, _):
            then = time.monotonic()
            r = self.client(port, "--timeout", "1")
            self.assertLess(time.monotonic() - then, 4)
            self.assertEqual(r.returncode, 1, r.stderr)
            for rec in self.records().values():
                self.assertEqual(rec[-1]["state"], "error")

    def test_invalid_options_do_not_create_a_log(self):
        self.assertEqual(self.client(0).returncode, 2)
        self.assertEqual(self.client(1, "--timeout", "0").returncode, 2)
        self.assertEqual(self.client(1, "--max-tokens", "99999").returncode, 2)
        self.assertFalse(self.path.exists())


if __name__ == "__main__":
    unittest.main()
