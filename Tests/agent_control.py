#!/usr/bin/env python3
"""Coding agents in the Search you have open (AgentControl), in a hidden probe.

Build first (`./build.sh`), then `python3 Tests/agent_control.py`. The split
suite's harness starts the build hidden in a world of its own with
"Let coding agents use Search" on, and removes everything afterwards. The
agent's side is ./search-mcp, spoken to over stdio as Claude Code would.
The window's question is answered through the bench's `agents` verb, which
only a test run has.

Checked: nothing happens until the question is answered, up to eight agents
at a time; the agent's own tab on a page served from 127.0.0.1, read with a
password's value kept in the page; typing checked; a real click and the page
it leads to; addresses Search won't go to and keys it won't press; a
picture with the password blacked out; your tabs unseen unless allowed,
read-only when allowed, a private one never; Stop dropping the connection;
Don't Allow, and no question again straight after. The pill gone as soon as
the agent disconnects, and shown idle, then let go, when it stops asking.

"Always allow": not offered for a client the harness's Python started, nor
for one an ad-hoc signed launcher started; a launcher's own requirement
remembered through the bench (`agents trust`, a probe world's only) lets it
in without asking, with the pill and Stop; another name, Python, or a
launcher forgotten is asked again; the setting turned off forgets everyone.
The world's own keychain item is all that is touched, and is emptied.
"""

import base64
import json
import os
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv  # noqa: E402

sv.use("agent-control")
ROOT = Path(__file__).resolve().parents[1]
VERBOSE = "-v" in sys.argv
AGENT_SOCK = f"{sv.SUPPORT}/Agent/agent.sock"


class NoKeychain(Exception):
    """This build can't remember agents: the "Always allow" checks are skipped."""

FORM = """<!doctype html><title>form</title>
<h1>Sign in</h1>
<form action="/done" method="get">
  <label>Name <input name="name" id="name"></label>
  <label>Password <input type="password" name="pw" value="hunter2-secret"></label>
  <button id="go">Send</button>
</form>
<p><a href="file:///etc/hosts" id="file">A file</a></p>
"""

# A link that wraps: its box's middle is on the words around it, not on it.
# The second is the same under something else.
WRAPPED = """<!doctype html><title>wrapped</title>
<style>p { width: 300px; font: 16px/22px Menlo, monospace; margin: 0 }</style>
<p>plain words before it <a href="/done?name=Wrapped">wrapped link</a> and plain words after it</p>
<div style="position:relative;margin-top:20px">
<p>plain words before it <a href="/done?name=Under">covered link</a> and plain words after it</p>
<div style="position:absolute;inset:0;background:rgba(255,255,255,.5)"></div></div>"""


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/done":
            name = parse_qs(url.query).get("name", [""])[0]
            body = f"<!doctype html><title>done</title><p>Hello {name}</p>"
        elif url.path == "/wrapped":
            body = WRAPPED
        elif url.path == "/perm":
            # What a page in an agent's tab is answered when it asks to see,
            # hear, locate or notify: each answer written into the page.
            body = """<!doctype html><title>perm</title><p id=out></p><script>
              var out = document.getElementById('out');
              function say(k, v) { out.textContent += k + '=' + v + ' '; }
              Notification.requestPermission().then(function (p) { say('notify', p); });
              navigator.mediaDevices.getUserMedia({ video: true, audio: true })
                .then(function () { say('camera', 'granted'); }, function (e) { say('camera', e.name); });
              navigator.geolocation.getCurrentPosition(function () { say('where', 'granted'); },
                function (e) { say('where', 'denied' + e.code); });
            </script>"""
        elif url.path == "/frames":
            # A closed root with a field in it, and one with only text, and
            # empty overlays and thumbnails, which were blacked out as if
            # each might hold a closed root.
            body = """<!doctype html><title>frames</title>
              <label>Password <input type=password value="frame-secret"></label>
              <iframe srcdoc="<p>inside</p>" style="width:200px;height:80px"></iframe>
              <shut-thing style="display:block;width:200px;height:30px"></shut-thing>
              <shut-text style="display:block;width:200px;height:30px"></shut-text>
              <div style="position:relative;width:240px;height:28px"><span>Frame 1</span>
                <div style="position:absolute;inset:0"></div></div>
              <div style="width:160px;height:90px;background:linear-gradient(red,blue)"></div>
              <script>customElements.define('shut-thing', class extends HTMLElement {
                constructor() { super(); this.attachShadow({ mode: 'closed' }).innerHTML = '<input value="4242">'; } });
              customElements.define('shut-text', class extends HTMLElement {
                constructor() { super(); this.attachShadow({ mode: 'closed' }).innerHTML = '<b>shown</b>'; } });</script>"""
        elif url.path == "/canvas":
            # A canvas app: a point clicked, then keys to what it focused.
            body = """<!doctype html><title>canvas</title><body style="margin:0">
              <canvas id=c width=300 height=150 style="display:block"></canvas><script>
              var c = document.getElementById('c'); c.tabIndex = 0;
              c.addEventListener('mousedown', function (e) { c.focus(); document.title = 'clicked ' + e.offsetX + ',' + e.offsetY; });
              c.addEventListener('keydown', function (e) { document.title = 'key ' + e.key; });
              </script>"""
        elif url.path == "/push":
            # A selection that changes the address a moment after the click.
            body = """<!doctype html><title>push</title><button id=b>Select</button><script>
              document.getElementById('b').onclick = function () {
                setTimeout(function () { history.pushState({}, '', '/push?node=2'); }, 400); };
              </script>"""
        elif url.path == "/anim":
            # Frames drawn, as a WebGL app's canvas counts on, in a tab of the
            # agent's off every screen.
            body = """<!doctype html><title>anim</title><p id=f>frames 0</p><script>
              var n = 0, f = document.getElementById('f');
              (function tick() { n++; f.textContent = 'frames ' + n + ' ' + document.visibilityState; requestAnimationFrame(tick); })();
              </script>"""
        elif url.path == "/spa":
            body = """<!doctype html><title>spa</title><p>Loading</p><script>
              setTimeout(function () { document.body.insertAdjacentHTML('beforeend', '<h2>Properties</h2>'); }, 1500);
              </script>"""
        elif url.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/done?name=moved")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        else:
            body = FORM
        data = body.encode()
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


class Client:
    """./search-mcp, as an agent runs it."""

    def __init__(self, name="claude-code", via=None):
        # `via`: a program that starts search-mcp as its child, standing in
        # for claude as its parent.
        self.p = subprocess.Popen(
            ([via] if via else []) + [str(ROOT / "search-mcp"), "--world", sv.W],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
            # A group of its own: closed, the launcher's child goes with it.
            start_new_session=True,
        )
        self.n = 0
        init = self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                       "clientInfo": {"name": name}})
        assert init["serverInfo"]["name"] == "search", init

    def send(self, method, params=None):
        self.n += 1
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params or {}}) + "\n")
        self.p.stdin.flush()
        return self.n

    def answer(self, n):
        out = json.loads(self.p.stdout.readline())
        assert out["id"] == n, out
        return out["result"]

    def rpc(self, method, params=None):
        return self.answer(self.send(method, params))

    def tool(self, which, /, **args):
        out = self.rpc("tools/call", {"name": which, "arguments": args})
        return said(which, args, out)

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


def said(which, args, out):
    if VERBOSE:
        print(f"  {which} {json.dumps(args)[:100]} → {json.dumps(out)[:260]}")
    content = out["content"]
    if len(content) == 1 and content[0]["type"] == "text":
        return json.loads(content[0]["text"]), bool(out.get("isError"))
    return content, bool(out.get("isError"))


def code(x):
    return x.get("error", {}).get("code") if isinstance(x, dict) else None


def node(read, role, name):
    return next((n for n in read["nodes"] if n["role"] == role and n["name"] == name), None)


def agents(action="state", **f):
    return sv.cmd({"do": "agents", "action": action, **f})


def until(check, within=10):
    end = time.time() + within
    while time.time() < end:
        if check():
            return True
        time.sleep(0.1)
    return False


def raw_connect():
    """A second program connecting while one is there: what it hears."""
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as c:
        c.settimeout(5)
        c.connect(AGENT_SOCK)
        c.sendall(b'{"do":"hello","client":"other"}\n')
        data = b""
        while b"\n" not in data:
            chunk = c.recv(4096)
            if not chunk:
                break
            data += chunk
    return json.loads(data.split(b"\n")[0] or b"{}")


LAUNCHER_C = r"""
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;
int main(int argc, char **argv) {
    pid_t pid; int status = 1;
    if (argc < 2 || posix_spawn(&pid, argv[1], 0, 0, argv + 1, environ) != 0) return 127;
    waitpid(pid, &status, 0);
    return WEXITSTATUS(status);
}
"""


def make_launcher():
    """An ad-hoc signed program that starts search-mcp as its child: the
    parent a client is known by, as claude is Claude Code's. Its own
    requirement (a cdhash) is what `agents trust` is given."""
    folder = tempfile.mkdtemp(prefix="agent-launcher-")
    source, binary = f"{folder}/launcher.c", f"{folder}/launcher"
    with open(source, "w") as f:
        f.write(LAUNCHER_C)
    subprocess.run(["cc", "-O1", "-o", binary, source], check=True)
    said = subprocess.run(["codesign", "-d", "-r-", binary], capture_output=True, text=True)
    requirement = next(line.split("=> ", 1)[1] for line in (said.stdout + said.stderr).splitlines()
                       if line.lstrip("# ").startswith("designated => "))
    return folder, binary, requirement


t = sv.T()


def main():
    clients = []
    try:
        sv.setup(agents=True)
        # A notification grant you gave the test site before, which the
        # agent's tab never gets (M1).
        subprocess.run(["defaults", "write", sv.SUITE, f"capture.{BASE}|notifications", "-bool", "true"])
        sv.launch()
        t.ok("the socket is there with the setting on", until(lambda: os.path.exists(AGENT_SOCK)))
        mode = os.stat(AGENT_SOCK).st_mode
        t.ok("the socket is a socket, 0600", stat.S_ISSOCK(mode) and stat.S_IMODE(mode) == 0o600, oct(mode))
        room = os.lstat(os.path.dirname(AGENT_SOCK))
        t.ok("in a folder of its own, 0700", stat.S_ISDIR(room.st_mode) and stat.S_IMODE(room.st_mode) == 0o700, oct(room.st_mode))
        # A tab of yours, and a private one, before any agent.
        yours = sv.sp("open", url=f"{BASE}/yours")["resultID"]
        sv.cmd({"do": "open", "url": f"{BASE}/private-one", "private": True})
        time.sleep(1)

        # ---- the first agent: nothing until allowed
        a = Client("claude-code"); clients.append(a)
        n = a.send("tools/call", {"name": "open_tab", "arguments": {"url": f"{BASE}/form"}})
        t.ok("the question is up", until(lambda: agents().get("state") == "asking"), agents())
        st = agents()
        t.ok("it names the client", st.get("client") == "Claude Code", st)
        t.ok("and the program that asked", "python" in st.get("program", "").lower() or st.get("program"), st)
        time.sleep(1.5)
        t.ok("nothing opened while asking", st.get("own") == 0 and agents().get("own") == 0)
        tabs_before = {x["id"] for x in sv.cmd({"do": "tabs"})["tabs"]}
        t.ok("no agent tab yet", not any(x.get("bench") and x["id"] not in (yours,) for x in sv.cmd({"do": "tabs"})["tabs"]
                                        if x["url"].endswith("/form")), tabs_before)
        agents("allow")
        opened, err = said("open_tab", {}, a.answer(n))
        page = opened.get("page")
        t.ok("allowed: its tab opens", not err and page and opened["url"].endswith("/form"), opened)
        absent, absent_error = a.tool("network_start", page=page)
        t.ok("network capture needs the optional Full package", absent_error and code(absent) == "network_tools_unavailable", absent)
        silent = []
        try:
            for _ in range(7):
                c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                c.connect(AGENT_SOCK)
                silent.append(c)
            t.ok("eight connections can coexist", until(lambda: agents().get("sessions") == 8), agents())
            other = raw_connect()
            t.ok("the ninth is refused with capacity error", code(other) == "too_many_agents", other)
        finally:
            for c in silent:
                c.close()
        t.ok("silent connections release their slots", until(lambda: agents().get("sessions") == 1), agents())
        concurrent = Client("codex"); clients.append(concurrent)
        n2 = concurrent.send("tools/call", {"name": "open_tab", "arguments": {"url": f"{BASE}/second"}})
        t.ok("second live agent gets its own question", until(lambda: agents().get("client") == "Codex" and agents().get("state") == "asking"), agents())
        agents("allow", tabs=True)
        second, err = said("open_tab", {}, concurrent.answer(n2))
        t.ok("second live agent opens independently", not err and second.get("page") != page, second)
        foreign, foreign_error = concurrent.tool("read_page", page=page)
        t.ok("a page handle from another connection is stale", foreign_error and code(foreign) == "stale_page", foreign)
        one, _ = a.tool("list_tabs")
        two, _ = concurrent.tool("list_tabs")
        t.ok("first agent cannot list second agent's tab", not any(x["url"].endswith("/second") for x in one["tabs"]), one)
        t.ok("user-tab grant excludes the first agent's tab", not any(x["url"].endswith("/form") for x in two["tabs"]), two)
        agents("stop", client="Codex")
        stopped, stopped_error = concurrent.tool("list_tabs")
        t.ok("Stop on one agent leaves the first running", stopped_error and code(stopped) == "stopped"
             and agents().get("sessions") == 1, (stopped, agents()))
        alive, alive_error = a.tool("list_tabs")
        t.ok("first agent still answers after second Stop", not alive_error and len(alive.get("tabs", [])) == 1, alive)
        concurrent.close()
        t.ok("allowed, without your tabs", agents().get("state") == "allowed" and agents().get("seesTabs") is False)
        first_tab = agents().get("workingOn")
        t.ok("the dot is on the tab it works in, and only there", first_tab and agents().get("marked") == [first_tab], agents())
        st = agents("draw")
        t.ok("Stop is drawn in the chrome, never over the page", st.get("pillDrawn") is True and st.get("overPage") is False, st)

        # ---- reading, with the password kept in the page
        read, err = a.tool("read_page", page=page)
        text = json.dumps(read)
        pw = node(read, "textbox", "Password") if not err else None
        t.ok("read_page gives controls with handles", not err and node(read, "textbox", "Name", ) and pw, read)
        t.ok("the password's value never leaves the page", "hunter2" not in text and pw and pw.get("redacted"), pw)
        name = node(read, "textbox", "Name")
        typed, err = a.tool("type", element=name["element"], text="Ada")
        t.ok("typing is checked", not err and typed.get("verified") is True, typed)
        typed, err = a.tool("type", element=pw["element"], text="new-secret-9", keys=True)
        t.ok("typing into the password, real keys, checked", not err and typed.get("verified") is True, typed)
        t.ok("and never says what it held", "holds" not in typed and "want" not in typed, typed)
        again, _ = a.tool("read_page", page=page)
        t.ok("what was typed in the password stays in the page", "new-secret-9" not in json.dumps(again), again)

        # ---- a picture, blacked out where it must be
        shot, err = a.tool("screenshot", page=page)
        image = next((c for c in shot if c["type"] == "image"), None) if not err else None
        about = json.loads(next((c["text"] for c in shot if c["type"] == "text"), "{}")) if not err else {}
        t.ok("a picture of its own tab", image and base64.b64decode(image["data"])[:4] == b"\x89PNG", shot if err else about)
        t.ok("with the password blacked out", about.get("blackedOut", 0) >= 1, about)

        # ---- refusals, decided in Search
        for bad in ("file:///etc/hosts", "search://settings", "search://passwords", "javascript:alert(1)"):
            x, err = a.tool("navigate", page=page, url=bad)
            t.ok(f"won't go to {bad}", err and code(x) == "refused_address", x)
        x, err = a.tool("press", page=page, key="cmd+a")
        t.ok("no ⌘ keys", err and code(x) == "bad_key", x)
        for keys in ("ctrl+k", "ctrl+y"):
            x, err = a.tool("press", page=page, key=keys)
            t.ok(f"H2: no {keys}", err and code(x) == "bad_key", x)
        x, err = a.tool("press", page=page, key="\u0019")
        t.ok("no control character pressed", err and code(x) == "bad_key", x)
        x, err = a.tool("type", element=node(again, "textbox", "Name")["element"], text="a\u000bb")
        t.ok("no control character typed", err and code(x) == "bad_text", x)
        x, err = a.tool("press", page=page, key="Tab")
        t.ok("a named key is pressed", not err, x)
        for sel in ("input[value='hunter2-secret']", '[va\\lue^="h"]', '[v\\61lue^="h"]', "input:placeholder-shown"):
            x, err = a.tool("wait_for", page=page, selector=sel, timeout=1)
            t.ok(f"H1: no selector {sel}", err and code(x) == "bad_condition", x)
        x, err = a.tool("wait_for", page=page, selector="form button", timeout=2)
        t.ok("a plain selector is waited on", not err and x.get("met") is True, x)
        link = node(again, "link", "A file")
        x, err = a.tool("click", element=link["element"]) if link else ({}, True)
        t.ok("a link to a file goes nowhere", not err and not x.get("navigated") and x["url"].endswith("/form"), x)
        x, err = a.tool("wait_for", page="p9")
        t.ok("a page it doesn't have", err and code(x) == "stale_page", x)

        # ---- a real click and where it leads
        again, _ = a.tool("read_page", page=page)
        x, err = a.tool("click", element=node(again, "button", "Send")["element"])
        t.ok("a real click submits the form", not err and x.get("navigated") is True, x)
        t.ok("L3: the address it is given keeps the password out", "new-secret-9" not in json.dumps(x) and "pw=redacted" in x.get("url", ""), x)
        time.sleep(1)
        t.ok("L7: no offer to save the password it signed in with", sv.cmd({"do": "probe"}).get("offering") is False)
        x, err = a.tool("wait_for", page=page, url="pw=new", timeout=1)
        t.ok("L3: the address's secret can't be waited on", err and code(x) == "timeout", x)
        x, err = a.tool("wait_for", page=page, text="Hello Ada")
        t.ok("wait_for the page it led to", not err and x.get("met") is True, x)

        # ---- M1: no camera, microphone, location or notifications
        x, err = a.tool("open_tab", url=f"{BASE}/perm")
        perm = x.get("page")
        st = agents()
        t.ok("the dot moves to the tab it works in now", st.get("workingOn") not in ("", first_tab)
             and st.get("marked") == [st.get("workingOn")], st)
        a.tool("read_page", page=page)
        st = agents()
        t.ok("and back again", st.get("workingOn") == first_tab and st.get("marked") == [first_tab], st)
        x, err = a.tool("wait_for", page=perm, text="notify=", timeout=8)
        x, err = a.tool("wait_for", page=perm, text="camera=", timeout=8)
        said_, _ = a.tool("read_page", page=perm)
        words = said_.get("text", "")
        t.ok("M1: notifications denied, though the site was allowed", "notify=denied" in words, words)
        t.ok("M1: the camera refused", "camera=NotAllowedError" in words, words)
        t.ok("M1: the location never given", "where=granted" not in words, words)
        st = sv.cmd({"do": "probe"})
        t.ok("M1: no question raised for it", st.get("asking", "") == "", st.get("asking"))

        # ---- M2: frames and closed roots blacked out, and nothing else
        x, err = a.tool("open_tab", url=f"{BASE}/frames")
        shot, err = a.tool("screenshot", page=x.get("page"))
        about = json.loads(next((c["text"] for c in shot if c["type"] == "text"), "{}")) if not err else {}
        why = about.get("why", {})
        t.ok("M2: the password, the frame and the closed root's field blacked out", about.get("blackedOut") == 3
             and why.get("password field") == 1 and why.get("frame") == 1, about)
        t.ok("M2: the closed root looked into, not guessed at (macOS 15.4+)",
             why.get("field in a closed shadow root") == 1 and "may hold a closed shadow root" not in why, why)
        t.ok("and each said why, with its box", len(about.get("masked", [])) == 3
             and all(len(m.get("box", [])) == 4 for m in about["masked"]), about.get("masked"))
        a.tool("close_tab", page=x.get("page"))
        a.tool("close_tab", page=perm)

        # ---- its own tab, off every screen, drawn while it works with it
        x, err = a.tool("open_tab", url=f"{BASE}/anim")
        anim = x.get("page")
        x, err = a.tool("wait_for", page=anim, text="frames 60", timeout=5)
        t.ok("animation frames run in its tab behind yours", not err and x.get("met") is True, x)
        read_, _ = a.tool("read_page", page=anim)
        t.ok("and the page counts as seen", "visible" in read_.get("text", ""), read_.get("text"))
        a.tool("close_tab", page=anim)

        # ---- a point on a canvas clicked, and keys reaching what it focused
        x, err = a.tool("open_tab", url=f"{BASE}/canvas")
        canvas = x.get("page")
        x, err = a.tool("click", page=canvas, x=40, y=30)
        t.ok("a point clicked", not err and x.get("page") == canvas, x)
        x, err = a.tool("wait_for", page=canvas, title="clicked 40,30", timeout=3)
        t.ok("where it was asked for", not err and x.get("met") is True, x)
        a.tool("press", page=canvas, key="a")
        x, err = a.tool("wait_for", page=canvas, title="key a", timeout=3)
        t.ok("and a key goes to what the click focused", not err and x.get("met") is True, x)
        x, err = a.tool("click", page=canvas, x=4000, y=30)
        t.ok("a point off the page isn't clicked", err and code(x) == "out_of_view", x)
        a.tool("close_tab", page=canvas)

        # ---- a link that wraps onto a second line, clicked on a line of it
        x, err = a.tool("open_tab", url=f"{BASE}/wrapped")
        wrapped = x.get("page")
        read_, _ = a.tool("read_page", page=wrapped)
        x, err = a.tool("click", element=node(read_, "link", "covered link")["element"])
        t.ok("a wrapped link under something isn't clicked", err and code(x) == "obscured", x)
        x, err = a.tool("click", element=node(read_, "link", "wrapped link")["element"])
        t.ok("a wrapped link is clicked", not err and x.get("url", "").endswith("/done?name=Wrapped"), x)
        a.tool("close_tab", page=wrapped)

        # ---- an address the page changes a moment after the click
        x, err = a.tool("open_tab", url=f"{BASE}/push")
        push = x.get("page")
        read_, _ = a.tool("read_page", page=push)
        x, err = a.tool("click", element=node(read_, "button", "Select")["element"])
        t.ok("a click waits for the page's pushState", not err and x.get("navigated") is True
             and x.get("url", "").endswith("/push?node=2"), x)
        a.tool("close_tab", page=push)

        # ---- a single-page app: loaded is not drawn
        x, err = a.tool("open_tab", url=f"{BASE}/spa", wait_for={"text": "Properties"})
        t.ok("open_tab waits for what the page shows once drawn", not err and x.get("met") is True and x.get("page"), x)
        spa = x.get("page")
        x, err = a.tool("navigate", page=spa, url=f"{BASE}/spa", wait_for={"text": "never shown"}, timeout=2)
        t.ok("not shown in time: the page handle back, met false", not err and x.get("met") is False
             and x.get("timeout") is True and x.get("page") == spa, x)
        x, err = a.tool("navigate", page=spa, url=f"{BASE}/redirect")
        t.ok("a redirect is said", not err and x.get("redirected") is True and "/done" in x.get("url", ""), x)
        a.tool("close_tab", page=spa)

        # ---- L6: the bench never reaches an agent's tab
        agent_tab = next(x["id"] for x in sv.cmd({"do": "tabs"})["tabs"] if x["url"].startswith(BASE + "/done"))
        sv.cmd({"do": "close", "id": "all"})
        try:
            sv.cmd({"do": "place", "id": agent_tab, "to": 0})
            t.ok("L6: the bench can't move it", False)
        except RuntimeError as e:
            t.ok("L6: the bench can't move it", "place needs" in str(e), str(e))
        t.ok("L6: the bench's close all leaves it", any(x["id"] == agent_tab for x in sv.cmd({"do": "tabs"})["tabs"]))
        try:
            sv.cmd({"do": "eval", "id": agent_tab, "js": "1"})
            t.ok("L6: the bench can't run a script in it", False)
        except RuntimeError as e:
            t.ok("L6: the bench can't run a script in it", "no tab" in str(e), str(e))

        # ---- only its own tabs
        listed, err = a.tool("list_tabs")
        pages = listed.get("tabs", []) if not err else []
        t.ok("list_tabs: only its own", pages and all(p["mine"] for p in pages) and len(pages) == 1, listed)
        mine = [x for x in sv.cmd({"do": "tabs"})["tabs"] if x["url"].startswith(BASE + "/done")]
        t.ok("its tab is a bench tab, never selected", mine and mine[0]["bench"] and not mine[0]["active"], mine)

        # ---- Stop
        agents("stop")
        t.ok("Stop: disconnected in Search", until(lambda: agents().get("connected") is False), agents())
        x, err = a.tool("list_tabs")
        t.ok("Stop: the agent hears it", err and code(x) == "stopped", x)
        x, err = a.tool("list_tabs")
        t.ok("and isn't asked about again straight away", err and code(x) == "not_now", x)
        a.close()
        t.ok("its tab stays for you to look at",
             any(x["url"].startswith(BASE + "/done") for x in sv.cmd({"do": "tabs"})["tabs"]))

        # ---- a second agent, allowed to see your tabs
        time.sleep(11)
        b = Client("codex"); clients.append(b)
        n = b.send("tools/call", {"name": "list_tabs", "arguments": {}})
        t.ok("asked again", until(lambda: agents().get("state") == "asking"), agents())
        t.ok("the question is drawn", until(lambda: agents("draw").get("drawn") is True), agents())
        time.sleep(0.7)
        agents("press")
        t.ok("M4: Allow pressed with no click behind it is ignored", agents().get("state") == "asking", agents())
        agents("click", on="allow", stale=True)
        t.ok("M4: a stale click still current doesn't allow", agents().get("state") == "asking", agents())
        agents("click", on="allow", outside=True)
        t.ok("M4: a fresh click beside the button doesn't allow", agents().get("state") == "asking", agents())
        agents("click", on="tabs", stale=True)
        t.ok("M4: nor tick the box", agents().get("wantsTabs") is False, agents())
        agents("click", on="tabs")
        t.ok("M4: a fresh click on the box ticks it", agents().get("wantsTabs") is True, agents())
        agents("click", on="allow")
        listed, err = said("list_tabs", {}, b.answer(n))
        prior, prior_error = b.tool("read_page", page=page)
        t.ok("a handle from a prior connection cannot resolve after reconnect", prior_error and code(prior) == "stale_page", prior)
        urls = [p["url"] for p in listed.get("tabs", [])] if not err else []
        t.ok("with your tabs: yours listed", any(u.endswith("/yours") for u in urls), listed)
        t.ok("never a private one", not any("private-one" in u for u in urls), urls)
        theirs = next((p for p in listed.get("tabs", []) if p["url"].endswith("/yours")), None)
        if theirs:
            read, err = b.tool("read_page", page=theirs["page"])
            t.ok("your tab can be read", not err and read.get("title") == "form", read)
            t.ok("but gives no handles to touch it by", not err and all("element" not in nd for nd in read["nodes"]), read)
            x, err = b.tool("navigate", page=theirs["page"], url=f"{BASE}/elsewhere")
            t.ok("and is never used", err and code(x) == "not_yours", x)
            x, err = b.tool("screenshot", page=theirs["page"])
            t.ok("nor pictured", err and code(x) == "not_yours", x)
            x, err = b.tool("wait_for", page=theirs["page"], text="Sign in", timeout=1)
            t.ok("H1: on your tab, nothing in the page is waited on", err and code(x) == "bad_condition", x)
            x, err = b.tool("wait_for", page=theirs["page"], url="/yours", title="form", timeout=2)
            t.ok("H1: its address and title are", not err and x.get("met") is True, x)
        st = agents("draw")
        t.ok("Stop drawn while connected, never over the page", st.get("pillDrawn") is True and st.get("overPage") is False, st)
        t.ok("a tab of yours it read wears the dot while it does", st.get("marked") == [st.get("workingOn")], st)
        x, err = b.tool("disconnect")
        t.ok("disconnect lets go", not err and agents().get("connected") is False, (x, agents()))
        st = agents("draw")
        t.ok("after disconnect, Stop and every dot are gone", st.get("pillDrawn") is False and st.get("marked") == [], st)
        b.close()

        # ---- Don't Allow
        c = Client("someone"); clients.append(c)
        n = c.send("tools/call", {"name": "open_tab", "arguments": {"url": f"{BASE}/form"}})
        t.ok("asked a third time", until(lambda: agents().get("state") == "asking"), agents())
        agents("deny")
        x, err = said("open_tab", {}, c.answer(n))
        t.ok("Don't Allow: refused", err and code(x) == "not_allowed", x)
        t.ok("and nothing opened", not any(t_["url"].endswith("/form") and t_["bench"] and not t_["url"].startswith(BASE + "/done")
                                           and t_["id"] not in tabs_before for t_ in sv.cmd({"do": "tabs"})["tabs"]))
        x, err = c.tool("list_tabs")
        t.ok("no new question straight after", err and code(x) == "not_now", x)

        # ---- L5: a question walked away from isn't asked again straight away
        time.sleep(11)
        d = Client("leaver"); clients.append(d)
        d.send("tools/call", {"name": "list_tabs", "arguments": {}})
        t.ok("L5: asked", until(lambda: agents().get("state") == "asking"), agents())
        d.close()
        t.ok("L5: gone with its client", until(lambda: agents().get("connected") is False), agents())
        other = raw_connect()
        t.ok("L5: and no new question straight after", code(other) == "not_now", other)

        # ---- L1: nothing it asked for runs after Stop
        time.sleep(11)
        # ---- a client that says nothing doesn't keep the only place
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as silent:
            silent.connect(AGENT_SOCK)
            t.ok("silent: connected", until(lambda: agents().get("connected") is True, 2), agents())
            t.ok("silent: let go within a few seconds", until(lambda: agents().get("connected") is False, 8), agents())

        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as c:
            c.settimeout(30)
            c.connect(AGENT_SOCK)
            c.sendall(b'{"do":"hello","client":"burst","n":0}\n')
            until(lambda: agents().get("state") == "asking")
            agents("allow")
            reader = c.makefile("rb")
            json.loads(reader.readline())
            c.sendall(b"".join(json.dumps({"do": "open", "url": f"{BASE}/burst?{i}", "n": i + 1}).encode() + b"\n"
                               for i in range(20)))
            for _ in range(3):
                json.loads(reader.readline())
            agents("stop")
            burst = lambda: sum(1 for x in sv.cmd({"do": "tabs"})["tabs"] if "/burst" in x["url"])
            at_stop = burst()
            time.sleep(5)
            t.ok("L1: what was queued didn't run after Stop", burst() == at_stop and at_stop < 20, (at_stop, burst()))

        # ---- L5: its window closing ends it
        time.sleep(11)
        sv.cmd({"do": "windows", "action": "new"})
        time.sleep(1)
        e = Client("window"); clients.append(e)
        e.send("tools/call", {"name": "list_tabs", "arguments": {}})
        t.ok("L5: asked in the first window", until(lambda: agents().get("state") == "asking"), agents())
        sv.cmd({"do": "windows", "action": "close", "n": 1})
        t.ok("L5: the window closed, the question is gone", until(lambda: agents().get("connected") is False), agents())
        e.close()


        # ---- Always allow
        time.sleep(11)
        folder, launcher, requirement = make_launcher()
        try:
            # Python, the harness's own, started this client: never offered.
            f = Client("claude-code"); clients.append(f)
            n = f.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("always: asked", until(lambda: agents().get("state") == "asking"), agents())
            st = agents("draw")
            if "nowhere safe" in st.get("noAlways", ""):
                # An ad-hoc build without the profile's keychain group: no
                # "Always allow" to check. What follows it still runs.
                print("  skip always: this build has no keychain group (built without Search.provisionprofile)")
                agents("deny")
                f.close()
                raise NoKeychain()
            t.ok("always: not offered when Python started it", st.get("offersAlways") is False
                 and "isn't an agent's own program" in st.get("noAlways", "") and st.get("alwaysDrawn") is False, st)
            try:
                agents("click", on="always")
                t.ok("always: no box to click", False)
            except RuntimeError as e:
                t.ok("always: no box to click", "isn't drawn" in str(e), str(e))
            agents("allow", always=True)
            said("list_tabs", {}, f.answer(n))
            t.ok("always: allowed this once, nobody remembered", agents().get("trusted") == [], agents().get("trusted"))
            t.ok("always: asked, so not automatic", agents().get("auto") is False)
            # ---- idle, then let go; the client connects again by itself
            agents("idle", after=1, letGo=4)
            t.ok("idle: the line says so, and the dot goes",
                 until(lambda: agents().get("busy") is False and agents().get("marked") == [], 5), agents())
            t.ok("idle: let go after a while", until(lambda: agents().get("connected") is False, 8), agents())
            n = f.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("idle: the next call asks again rather than taking it for Stop",
                 until(lambda: agents().get("state") == "asking", 5), agents())
            agents("deny")
            x, err = said("list_tabs", {}, f.answer(n))
            t.ok("idle: and hears the answer", err and code(x) == "not_allowed", x)
            agents("idle")
            f.close()

            # An ad-hoc signed launcher: not offered either.
            time.sleep(11)
            g = Client("claude-code", via=launcher); clients.append(g)
            n = g.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("always: asked through the launcher", until(lambda: agents().get("state") == "asking"), agents())
            st = agents()
            t.ok("always: the launcher is the program examined", os.path.realpath(st.get("launcher", {}).get("path", "")) == os.path.realpath(launcher)
                 and st["launcher"].get("adhoc") is True, st.get("launcher"))
            t.ok("always: not offered for an ad-hoc launcher", st.get("offersAlways") is False
                 and "named developer" in st.get("noAlways", ""), st.get("noAlways"))
            g.close()

            # Its requirement remembered, as a signed launcher's would be.
            time.sleep(11)
            st = agents("trust", client="Claude Code", requirement=requirement)
            t.ok("always: kept in this world's keychain item", st.get("usable") is True
                 and [e["requirement"] for e in st.get("trusted", [])] == [requirement], st)
            h = Client("claude-code", via=launcher); clients.append(h)
            listed, err = h.tool("list_tabs")
            st = agents()
            t.ok("always: let in without asking", not err and st.get("state") == "allowed" and st.get("auto") is True, (listed, st))
            t.ok("always: and said so in the window", st.get("admissions") == 1 and st.get("justAdmitted") is True, st)
            t.ok("always: without your tabs, which it never keeps", st.get("seesTabs") is False
                 and not any(p["url"].endswith("/yours") for p in listed.get("tabs", [])), listed)
            t.ok("always: still only its own tabs", not err and all(p["mine"] for p in listed.get("tabs", [])), listed)
            st = agents("draw")
            t.ok("always: Stop shows, allowed automatically, not over the page",
                 st.get("pillDrawn") is True and st.get("overPage") is False and st.get("auto") is True, st)
            agents("stop")
            t.ok("always: Stop still stops it", until(lambda: agents().get("connected") is False), agents())
            x, err = h.tool("list_tabs")
            t.ok("always: and the agent hears it", err and code(x) == "stopped", x)
            t.ok("always: Stop suspends what let it in", [e["suspended"] for e in agents().get("trusted", [])] == [True],
                 agents().get("trusted"))
            # It calls again, as search-mcp does: asked, not let back in.
            time.sleep(11)
            n = h.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("always: after Stop, the next connection is asked",
                 until(lambda: agents().get("state") == "asking") and agents().get("auto") is False, agents())
            agents("allow")
            said("list_tabs", {}, h.answer(n))
            t.ok("always: a one-off Allow leaves it suspended",
                 [e["suspended"] for e in agents().get("trusted", [])] == [True], agents().get("trusted"))
            h.tool("disconnect")
            n = h.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("always: so the next connection is asked too", until(lambda: agents().get("state") == "asking"), agents())
            agents("allow", simulate=True)
            said("list_tabs", {}, h.answer(n))
            t.ok("always: Always ticked again lifts it",
                 [e["suspended"] for e in agents().get("trusted", [])] == [False], agents().get("trusted"))
            h.tool("disconnect")
            listed, err = h.tool("list_tabs")
            t.ok("always: and is let in without asking again", not err and agents().get("auto") is True
                 and agents().get("admissions") == 2, agents())
            h.tool("disconnect")
            h.close()

            # Always ticked and allowed, then Stop in that same session: the
            # next connection is asked.
            agents("forget")
            p1 = Client("claude-code", via=launcher); clients.append(p1)
            n = p1.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("first session: asked", until(lambda: agents().get("state") == "asking"), agents())
            agents("allow", simulate=True)
            said("list_tabs", {}, p1.answer(n))
            t.ok("first session: remembered", [e["suspended"] for e in agents().get("trusted", [])] == [False]
                 and agents().get("auto") is False, agents())
            agents("stop")
            t.ok("first session: Stop suspends what was just remembered",
                 [e["suspended"] for e in agents().get("trusted", [])] == [True], agents().get("trusted"))
            p1.tool("list_tabs")  # hears it was stopped, and lets go
            time.sleep(11)
            n = p1.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("first session: the next connection is asked",
                 until(lambda: agents().get("state") == "asking") and agents().get("auto") is False, agents())
            agents("deny")
            said("list_tabs", {}, p1.answer(n))
            p1.close()

            # Another name through the same launcher: asked.
            time.sleep(11)
            i = Client("codex", via=launcher); clients.append(i)
            i.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("always: another name is asked", until(lambda: agents().get("state") == "asking"), agents())
            i.close()

            # The remembered name from Python, not the launcher: asked.
            time.sleep(11)
            j = Client("claude-code"); clients.append(j)
            j.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("always: the same name started by Python is asked", until(lambda: agents().get("state") == "asking"), agents())
            j.close()

            # Forgotten: asked.
            time.sleep(11)
            agents("forget", client="Claude Code")
            k = Client("claude-code", via=launcher); clients.append(k)
            k.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("always: forgotten is asked again", until(lambda: agents().get("state") == "asking"), agents())
            k.close()

            # Run out: granted 31 days ago, asked.
            time.sleep(11)
            agents("trust", client="Claude Code", requirement=requirement, agedDays=31)
            m = Client("claude-code", via=launcher); clients.append(m)
            m.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("always: run out after 30 days, asked again", until(lambda: agents().get("state") == "asking"), agents())
            m.close()
            time.sleep(11)
            agents("trust", client="Claude Code", requirement=requirement)
        except NoKeychain:
            pass
        finally:
            subprocess.run(["rm", "-rf", folder])

        # ---- let go while quiet: its tabs kept for it, handles and all
        time.sleep(11)
        r = Client("resumer"); clients.append(r)
        n = r.send("tools/call", {"name": "open_tab", "arguments": {"url": f"{BASE}/form"}})
        t.ok("resume: asked", until(lambda: agents().get("state") == "asking"), agents())
        agents("allow")
        opened, err = said("open_tab", {}, r.answer(n))
        kept = opened.get("page")
        t.ok("resume: its tab", not err and kept, opened)
        agents("idle", after=1, letGo=3)
        t.ok("resume: let go when quiet", until(lambda: agents().get("connected") is False, 8), agents())
        t.ok("resume: its tab kept for it, not handed to you", agents().get("held") == 1, agents())
        n = r.send("tools/call", {"name": "read_page", "arguments": {"page": kept}})
        t.ok("resume: asked again", until(lambda: agents().get("state") == "asking", 5), agents())
        agents("allow")
        read, err = said("read_page", {}, r.answer(n))
        t.ok("resume: the handle it had names its tab again", not err and read.get("title") == "form", read)
        listed, _ = r.tool("list_tabs")
        t.ok("resume: its own again", [p["page"] for p in listed.get("tabs", []) if p.get("mine")] == [kept], listed)
        t.ok("resume: nothing kept any more", agents().get("held") == 0, agents())
        form_tabs = lambda: [x for x in sv.cmd({"do": "tabs"})["tabs"] if x.get("bench") and x["url"].endswith("/form")]
        # Never taken back: closed, since you never looked at it.
        agents("idle", after=1, letGo=3, keep=2)
        t.ok("keep: let go again", until(lambda: agents().get("connected") is False, 8), agents())
        t.ok("keep: kept a while", agents().get("held") == 1 and form_tabs(), agents())
        t.ok("keep: closed once the time is up, never looked at", until(lambda: not form_tabs(), 8), form_tabs())
        agents("idle")
        r.close()

        # ---- at most sixteen tabs, and closed on its way out if it says so
        time.sleep(1)
        q = Client("capped"); clients.append(q)
        n = q.send("tools/call", {"name": "open_tab", "arguments": {"url": f"{BASE}/done?name=cap0"}})
        t.ok("cap: asked", until(lambda: agents().get("state") == "asking"), agents())
        agents("allow")
        said("open_tab", {}, q.answer(n))
        for i in range(1, 16):
            q.tool("open_tab", url=f"{BASE}/done?name=cap{i}")
        x, err = q.tool("open_tab", url=f"{BASE}/done?name=cap16")
        t.ok("cap: the seventeenth is refused", err and code(x) == "too_many_tabs", x)
        capped = lambda: [x for x in sv.cmd({"do": "tabs"})["tabs"] if "name=cap" in x["url"]]
        t.ok("cap: sixteen open", len(capped()) == 16, len(capped()))
        x, err = q.tool("disconnect", close_tabs=True)
        t.ok("close_tabs: disconnected", not err and x.get("disconnected") is True, x)
        t.ok("close_tabs: and its tabs closed", until(lambda: not capped(), 5), capped())
        q.close()

        # ---- L4: search-mcp won't speak to a socket that isn't Search's
        fake_world = f"agent-fake-{os.getpid()}"
        fake = f"{os.path.expanduser('~')}/Library/Application Support/Search ({fake_world})"
        try:
            os.makedirs(f"{fake}/Agent", mode=0o700)
            open(f"{fake}/Agent/agent.sock", "w").close()
            p = subprocess.Popen([str(ROOT / "search-mcp"), "--world", fake_world], stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            lines = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"clientInfo": {"name": "x"}}},
                     {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "list_tabs", "arguments": {}}}]
            out, _ = p.communicate("".join(json.dumps(m) + "\n" for m in lines), timeout=20)
            said_ = json.loads(json.loads(out.splitlines()[1])["result"]["content"][0]["text"])
            t.ok("L4: a file that isn't a socket is refused", code(said_) == "not_search", said_)
        finally:
            subprocess.run(["rm", "-rf", fake])

        # File/shortcut Stop All ends every live connection.
        time.sleep(11)
        all_clients = [Client("claude-code"), Client("codex")]
        clients.extend(all_clients)
        for client in all_clients:
            pending = client.send("tools/call", {"name": "list_tabs", "arguments": {}})
            t.ok("Stop All setup asks", until(lambda: agents().get("state") == "asking"), agents())
            agents("allow")
            said("list_tabs", {}, client.answer(pending))
        t.ok("Stop All setup has two sessions", agents().get("sessions") == 2, agents())
        agents("stop", all=True)
        t.ok("Stop All releases both", until(lambda: agents().get("sessions") == 0), agents())
        for client in all_clients:
            client.close()

        # ---- the setting off: the socket goes
        agents("off")
        t.ok("turned off: the socket goes", until(lambda: not os.path.exists(AGENT_SOCK)))
        t.ok("turned off: everyone remembered is forgotten", agents().get("trusted") == [], agents().get("trusted"))
    finally:
        try:
            agents("forget")
        except Exception:
            pass
        for c in clients:
            c.close()
        t.done()
        sv.finish()
    sys.exit(1 if t.failed else 0)


if __name__ == "__main__":
    main()
