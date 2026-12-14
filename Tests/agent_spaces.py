#!/usr/bin/env python3
"""A coding agent's tabs when you go to another space, in a hidden probe.

Build first (`./build.sh`), then `python3 Tests/agent_spaces.py`. Started
hidden in a world of its own with Spaces, "Let coding agents use Search"
and "Let agents in without asking" on; the agent's side is ./search-mcp.

Going to another space parks the row on screen, the agent's tabs with it.
Checked: they stay the agent's — listed as its own, read and driven by the
handles it had, closed when it asks — rather than going stale and, at the
agent's next list_tabs, being handed to you.
"""

import json
import os
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv  # noqa: E402

sv.use("agent-spaces")
ROOT = Path(__file__).resolve().parents[1]
AGENT_SOCK = f"{sv.SUPPORT}/Agent/agent.sock"


class Client:
    """./search-mcp, as an agent runs it."""

    def __init__(self, name):
        self.p = subprocess.Popen([str(ROOT / "search-mcp"), "--world", sv.W], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, start_new_session=True)
        self.n = 0
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": name}})

    def rpc(self, method, params=None):
        self.n += 1
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params or {}}) + "\n")
        self.p.stdin.flush()
        out = json.loads(self.p.stdout.readline())
        assert out["id"] == self.n, out
        return out["result"]

    def tool(self, which, /, **args):
        out = self.rpc("tools/call", {"name": which, "arguments": args})
        return json.loads(out["content"][0]["text"]), bool(out.get("isError"))

    def close(self):
        try:
            self.p.stdin.close()
            self.p.wait(5)
        except Exception:
            self.p.kill()
        try:
            os.killpg(self.p.pid, 9)
        except OSError:
            pass


def until(check, within=10):
    end = time.time() + within
    while time.time() < end:
        if check():
            return True
        time.sleep(0.1)
    return False


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        data = f"<!doctype html><title>{self.path}</title><p>{self.path}</p><a href='/next'>Next</a>".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *a):
        pass


srv = ThreadingHTTPServer(("127.0.0.1", 0), Page)
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{srv.server_port}"
t = sv.T()


def main():
    clients = []
    try:
        sv.setup(**{"agents": True, "agents.unasked": True, "spaces": True})
        sv.launch()
        t.ok("the socket is there", until(lambda: Path(AGENT_SOCK).exists()))
        sv.cmd({"do": "space", "action": "new", "name": "Second"})
        sv.cmd({"do": "space", "action": "go", "index": 1})
        time.sleep(1)

        agent = Client("claude-code"); clients.append(agent)
        opened, err = agent.tool("open_tab", url=f"{BASE}/first")
        page = opened.get("page")
        t.ok("its tab opens", not err and page, opened)

        sv.cmd({"do": "space", "action": "go", "index": 2})
        time.sleep(1)
        listed, err = agent.tool("list_tabs")
        mine = [p for p in listed.get("tabs", []) if p.get("mine")]
        t.ok("in another space: still listed as its own", [p["page"] for p in mine] == [page], listed)
        read, err = agent.tool("read_page", page=page)
        t.ok("read by the handle it had", not err and read.get("title") == "/first", read)
        link = next((n for n in read.get("nodes", []) if n.get("role") == "link"), {})
        clicked, err = agent.tool("click", element=link.get("element", ""))
        t.ok("and driven", not err and clicked.get("url", "").endswith("/next"), clicked)

        sv.cmd({"do": "space", "action": "go", "index": 1})
        time.sleep(1)
        listed, err = agent.tool("list_tabs")
        t.ok("back in its space, its own still, never handed to you",
             [p["page"] for p in listed.get("tabs", []) if p.get("mine")] == [page], listed)

        sv.cmd({"do": "space", "action": "go", "index": 2})
        time.sleep(1)
        closed, err = agent.tool("close_tab", page=page)
        t.ok("closed from another space", not err, closed)
        sv.cmd({"do": "space", "action": "go", "index": 1})
        time.sleep(1)
        gone = [x for x in sv.cmd({"do": "tabs"})["tabs"] if x["url"].endswith("/next")]
        t.ok("and gone from its row", not gone, gone)
    finally:
        for c in clients:
            c.close()
        t.done()
        sv.finish()
    sys.exit(1 if t.failed else 0)


if __name__ == "__main__":
    main()
