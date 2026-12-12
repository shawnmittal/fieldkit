#!/usr/bin/env python3
"""A stand-in for the model server, for one test: does the terminal agent offer the knowledge
tools to the model, run them without asking, and hand the result back?

It speaks just enough of the OpenAI chat API for OpenCode. Asked something with a knowledge
search tool on offer, it calls that tool with the user's question; given the tool's result, it
answers "FINAL: " and the start of that result. Run with the bundle's Python (standard
library only):

    python3 fake-llm.py PORT_FILE LOG_FILE      then: FIELDKIT_SERVER_URL=http://127.0.0.1:$(cat PORT_FILE) fieldkit ask "..."
"""
import json
import re
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT_FILE, LOG_FILE = sys.argv[1], sys.argv[2]


def text_of(content):
    if isinstance(content, list):
        return " ".join(p.get("text", "") for p in content if isinstance(p, dict))
    return str(content or "")


def reply_for(body):
    """('tool', name, arguments) or ('text', text)"""
    messages = body.get("messages") or []
    names = [t.get("function", {}).get("name", "") for t in body.get("tools") or []]
    search = next((n for n in names if re.search(r"knowledge.*search", n)), None)
    results = [text_of(m.get("content")) for m in messages if m.get("role") == "tool"]
    with open(LOG_FILE, "a") as log:
        log.write(json.dumps({"tools": names, "roles": [m.get("role") for m in messages]}) + "\n")
    if results:
        return "text", "FINAL: " + results[-1][:1500]
    if search:
        question = next((text_of(m.get("content")) for m in reversed(messages) if m.get("role") == "user"), "")
        return "tool", search, json.dumps({"query": question.strip()[:300]})
    return "text", "No knowledge tool was offered."


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send(self, data, kind="application/json"):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.startswith("/props"):
            self.send(json.dumps({"default_generation_settings": {"n_ctx": 32768}, "n_ctx": 32768}).encode())
        elif self.path.startswith("/health"):
            self.send(b'{"status":"ok"}')
        else:
            self.send(json.dumps({"object": "list", "data": [{"id": "model", "object": "model"}]}).encode())

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
        kind, *rest = reply_for(body)
        if kind == "tool":
            delta = {"role": "assistant", "tool_calls": [{"index": 0, "id": "call_1", "type": "function",
                                                         "function": {"name": rest[0], "arguments": rest[1]}}]}
            message, finish = {"role": "assistant", "content": None, "tool_calls": delta["tool_calls"]}, "tool_calls"
        else:
            delta = {"role": "assistant", "content": rest[0]}
            message, finish = delta, "stop"
        base = {"id": "chatcmpl-test", "created": 0, "model": "model"}
        usage = {"prompt_tokens": 10, "completion_tokens": 10, "total_tokens": 20}
        if not body.get("stream"):
            self.send(json.dumps({**base, "object": "chat.completion", "usage": usage,
                                  "choices": [{"index": 0, "message": message, "finish_reason": finish}]}).encode())
            return
        chunks = [{**base, "object": "chat.completion.chunk", "choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
                  {**base, "object": "chat.completion.chunk", "choices": [{"index": 0, "delta": {}, "finish_reason": finish}]},
                  {**base, "object": "chat.completion.chunk", "choices": [], "usage": usage}]
        data = "".join(f"data: {json.dumps(c)}\n\n" for c in chunks) + "data: [DONE]\n\n"
        self.send(data.encode(), "text/event-stream")


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(PORT_FILE, "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
