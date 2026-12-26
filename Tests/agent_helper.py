#!/usr/bin/env python3
"""./search-mcp on its own, against a Search made up here: a socket in a
world folder of its own that answers as AgentControl does. No app, no
window. `python3 Tests/agent_helper.py`.

Checked: calls made together are answered as each is ready, not in turn; a
connection let go after a quiet while is made again, its calls asked
again, and the token Search gave handed back; a server started again by
the same client finds that token; Stop reaches every call in flight; a call
the client cancels is never answered; disconnect forgets the token; the
tools that only read say so.
"""

import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WORLD = f"agent-helper-{os.getpid()}"
FOLDER = f"{os.path.expanduser('~')}/Library/Application Support/Search ({WORLD})"
SOCK = f"{FOLDER}/Agent/agent.sock"
failed = 0


def ok(what, cond, detail=""):
    global failed
    print(("  ok  " if cond else "  FAIL ") + what + ("" if cond else f"  {detail}"))
    if not cond:
        failed += 1


class FakeSearch:
    """Answers hello with a token, wait_for after its timeout, anything else
    at once; can let a connection go as idle, or close it as Stop does."""

    def __init__(self):
        os.makedirs(os.path.dirname(SOCK), mode=0o700, exist_ok=True)
        os.chmod(os.path.dirname(SOCK), 0o700)
        if os.path.exists(SOCK):
            os.unlink(SOCK)
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(SOCK)
        os.chmod(SOCK, 0o600)
        self.server.listen(8)
        self.hellos, self.requests, self.conns = [], [], []
        self.idled = False
        self.lock = threading.Lock()
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            try:
                conn, _ = self.server.accept()
            except OSError:
                return
            self.conns.append(conn)
            threading.Thread(target=self.serve, args=(conn,), daemon=True).start()

    def send(self, conn, message):
        with self.lock:
            try:
                conn.sendall((json.dumps(message) + "\n").encode())
            except OSError:
                pass

    def serve(self, conn):
        reader = conn.makefile("rb")
        for line in reader:
            request = json.loads(line)
            self.requests.append(request)
            n, verb = request.get("n"), request.get("do")
            if verb == "hello":
                self.hellos.append(request)
                self.send(conn, {"allowed": True, "resume": "token-A", "n": n})
            elif verb == "wait_for":
                delay = float(request.get("timeout", 0))
                threading.Timer(delay, self.send, [conn, {"met": True, "page": request.get("page"), "n": n}]).start()
            elif verb == "read" and request.get("page") == "idle-now" and not self.idled:
                # Let go just as the request comes: it was never taken.
                self.idled = True
                self.send(conn, {"error": {"code": "idle", "message": "Let go"}})
                conn.shutdown(socket.SHUT_RDWR)
                conn.close()
                return
            elif verb == "read" and request.get("page") == "stop-now":
                conn.shutdown(socket.SHUT_RDWR)
                conn.close()
                return
            elif verb == "bye":
                self.send(conn, {"bye": True, "n": n})
                conn.close()
                return
            else:
                self.send(conn, {"ok": verb, "page": request.get("page"), "n": n})

    def close(self):
        self.server.close()


class Helper:
    def __init__(self, name="opencode"):
        self.p = subprocess.Popen([str(ROOT / "search-mcp"), "--world", WORLD], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, text=True, bufsize=1)
        self.lines, self.n = [], 100
        threading.Thread(target=self.read, daemon=True).start()
        self.send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"clientInfo": {"name": name}}})
        self.wait(1)

    def read(self):
        for line in self.p.stdout:
            self.lines.append(json.loads(line))

    def send(self, message):
        self.p.stdin.write(json.dumps(message) + "\n")
        self.p.stdin.flush()

    def call(self, tool, **args):
        self.n += 1
        self.send({"jsonrpc": "2.0", "id": self.n, "method": "tools/call", "params": {"name": tool, "arguments": args}})
        return self.n

    def wait(self, id, within=10):
        end = time.time() + within
        while time.time() < end:
            for message in self.lines:
                if message.get("id") == id:
                    return message
            time.sleep(0.02)
        return None

    def said(self, id, within=10):
        message = self.wait(id, within)
        if not message:
            return None
        return json.loads(message["result"]["content"][0]["text"])

    def order(self):
        return [m.get("id") for m in self.lines]

    def close(self):
        self.p.stdin.close()
        self.p.wait(5)


def token_path(name):
    return os.path.join(tempfile.gettempdir(), "search-mcp", f"{os.getpid()}-{WORLD}-{name}.token")


def main():
    fake = FakeSearch()
    helpers = []
    try:
        h = Helper("opencode"); helpers.append(h)

        # Clients ask the person before a tool that doesn't say it only reads.
        h.send({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        says = {x["name"]: x.get("annotations", {}).get("readOnlyHint") for x in h.wait(2)["result"]["tools"]}
        ok("the tools that only read say so", {n for n, reads in says.items() if reads} == {
            "list_tabs", "read_page", "wait_for", "screenshot", "network_requests", "network_request"}, says)
        ok("and every other says it doesn't", None not in says.values(), says)

        slow = h.call("wait_for", page="pS", timeout=1.5)
        quick = h.call("read_page", page="pQ")
        ok("a quick call isn't held behind a slow one", h.said(quick, 5) == {"ok": "read", "page": "pQ"})
        ok("and the slow one comes in its time", (h.said(slow, 5) or {}).get("met") is True)
        ok("answered as each was ready", h.order().index(quick) < h.order().index(slow), h.order())
        ok("one hello for both", len(fake.hellos) == 1 and "resume" not in fake.hellos[0], fake.hellos)
        ok("the token is kept for the client", open(token_path("opencode")).read() == "token-A")
        mode = os.stat(token_path("opencode")).st_mode & 0o777
        ok("in a file only this user reads", mode == 0o600, oct(mode))

        # Let go as idle with a call on its way: asked again, token handed back.
        # The fake lets go only once for that page: the second time it answers.
        again = h.call("read_page", page="idle-now")
        fake_answer = h.said(again, 5)
        ok("the call is answered, not failed", fake_answer == {"ok": "read", "page": "idle-now"}, fake_answer)
        ok("let go quietly: connected again by itself", len(fake.hellos) >= 2, fake.hellos)
        ok("handing back its token", fake.hellos[-1].get("resume") == "token-A", fake.hellos[-1:])
        ok("and the call asked again on the new connection",
           sum(1 for r in fake.requests if r.get("page") == "idle-now") >= 2, fake_answer)

        # Stop: every call in flight hears it.
        slow = h.call("wait_for", page="pS2", timeout=3)
        stop = h.call("read_page", page="stop-now")
        a, b = h.said(stop, 5), h.said(slow, 5)
        ok("Stop reaches the call that met it", (a or {}).get("error", {}).get("code") == "stopped", a)
        ok("and the one waiting beside it", (b or {}).get("error", {}).get("code") == "stopped", b)

        # A call the client gave up on is never answered.
        hellos = len(fake.hellos)
        gone = h.call("wait_for", page="pC", timeout=1)
        h.send({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": gone}})
        after = h.call("list_tabs")
        ok("the next call connects again after Stop", h.said(after, 5) is not None and len(fake.hellos) == hellos + 1)
        time.sleep(1.5)
        ok("a cancelled call gets no answer", h.wait(gone, 0.1) is None, h.order())

        # Stop while nothing is asked: the next call hears it, and doesn't
        # ask again; the one after does.
        for conn in list(fake.conns):
            try:
                conn.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        time.sleep(0.3)
        hellos = len(fake.hellos)
        x = h.said(h.call("list_tabs"), 5)
        ok("Stop while quiet: the next call hears it", (x or {}).get("error", {}).get("code") == "stopped"
           and len(fake.hellos) == hellos, x)
        y = h.said(h.call("list_tabs"), 5)
        ok("and the one after connects again", y == {"ok": "tabs", "page": None} and len(fake.hellos) == hellos + 1, y)

        # The same client starting a new server: it finds the token.
        h2 = Helper("opencode"); helpers.append(h2)
        h2.said(h2.call("list_tabs"), 5)
        ok("a server started again hands the token back", fake.hellos[-1].get("resume") == "token-A", fake.hellos[-1])
        # Another client's name doesn't.
        h3 = Helper("claude-code"); helpers.append(h3)
        h3.said(h3.call("list_tabs"), 5)
        ok("another client's server has a token of its own", "resume" not in fake.hellos[-1], fake.hellos[-1])

        out = h2.said(h2.call("disconnect"), 5)
        ok("disconnect says so", out == {"disconnected": True}, out)
        ok("and forgets the token", not os.path.exists(token_path("opencode")))
        bye = [r for r in fake.requests if r.get("do") == "bye"]
        ok("having said goodbye to Search", bye and "close_tabs" not in bye[-1], bye)
        h3.said(h3.call("disconnect", close_tabs=True), 5)
        bye = [r for r in fake.requests if r.get("do") == "bye"]
        ok("close_tabs goes with it", bye[-1].get("close_tabs") is True, bye[-1])
    finally:
        for h in helpers:
            try:
                h.close()
            except Exception:
                h.p.kill()
        fake.close()
        shutil.rmtree(FOLDER, ignore_errors=True)
        for name in ("opencode", "claude-code"):
            try:
                os.unlink(token_path(name))
            except OSError:
                pass
    print("failed" if failed else "all passed", failed)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
