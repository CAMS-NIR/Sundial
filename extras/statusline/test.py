#!/usr/bin/env python3
"""Checks for sundial-statusline.py.

No DeepSeek key is needed. A stub HTTP server stands in for `/user/balance` and returns exactly the
JSON shape the API documents — strings for the amounts, `is_available`, `balance_infos` as a list —
so the parsing, the spend arithmetic and the staleness handling are all exercised for real rather
than being reasoned about.

    python3 test.py
"""

import json
import os
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "sundial-statusline.py"

state = {"body": None, "status": 200, "auth_seen": [], "hits": 0}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        state["hits"] += 1
        state["auth_seen"].append(self.headers.get("Authorization"))
        if self.path != "/user/balance":
            self.send_response(404)
            self.end_headers()
            return
        self.send_response(state["status"])
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(state["body"]).encode())

    def log_message(self, *a):
        pass


def balance(total, granted=0.0, topped=None, available=True, currency="CNY"):
    """The documented response shape: amounts are strings, not numbers."""
    return {
        "is_available": available,
        "balance_infos": [{
            "currency": currency,
            "total_balance": f"{total:.2f}",
            "granted_balance": f"{granted:.2f}",
            "topped_up_balance": f"{(total - granted) if topped is None else topped:.2f}",
        }],
    }


def stdin_json(session="sess-a", model="Opus", pct=8):
    return json.dumps({
        "session_id": session,
        "model": {"id": "deepseek-v4-pro", "display_name": model},
        "context_window": {"used_percentage": pct},
        "cost": {"total_cost_usd": 4.44},   # deliberately absurd: it must not appear
    })


def run(session="sess-a", env_extra=None, refresh_wait=1.2):
    env = dict(os.environ)
    env.update(ENV)
    env.update(env_extra or {})
    out = subprocess.run([sys.executable, str(SCRIPT)], input=stdin_json(session),
                         capture_output=True, text=True, env=env, timeout=20)
    if out.returncode != 0:
        return "CRASH: " + out.stderr.strip().splitlines()[-1]
    # The foreground never blocks on the network; give the detached refresh a moment to land, then
    # ask again so the line reflects it.
    if refresh_wait:
        time.sleep(refresh_wait)
        out = subprocess.run([sys.executable, str(SCRIPT)], input=stdin_json(session),
                             capture_output=True, text=True, env=env, timeout=20)
    return out.stdout.strip()


def age_out(dirname=None):
    """Make the stored reading look old.

    The TTL is checked against `fetched_at` *inside* the cache JSON, not the file's mtime, so
    touching the file does nothing — the first version of this test did exactly that and every case
    after the first silently reused the first reading.
    """
    f = Path(dirname or tmp) / "deepseek-balance.json"
    d = json.loads(f.read_text())
    d["fetched_at"] = 0
    f.write_text(json.dumps(d))


def plain(s):
    import re
    return re.sub(r"\033\[[0-9;]*m", "", s)


fails = []


def check(name, got, want_in=(), want_not_in=()):
    g = plain(got)
    bad = [w for w in want_in if w not in g] + [f"!{w}" for w in want_not_in if w in g]
    print(("  ✓ " if not bad else "  ✗ ") + name.ljust(46) + g)
    if bad:
        fails.append(f"{name}: missing/unwanted {bad}")


srv = HTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=srv.serve_forever, daemon=True).start()
PORT = srv.server_address[1]

tmp = tempfile.mkdtemp(prefix="dsline-")
ENV = {
    "CLAUDE_CONFIG_DIR": tmp,
    "DEEPSEEK_API_KEY": "sk-test-do-not-log",
    # The script's URL is a module constant; point it at the stub by rewriting a copy.
}
src = SCRIPT.read_text()
patched = Path(tmp) / "sundial-statusline.py"
patched.write_text(src.replace('BALANCE_URL = "https://api.deepseek.com/user/balance"',
                               f'BALANCE_URL = "http://127.0.0.1:{PORT}/user/balance"'))
SCRIPT = patched

print("=== balance and spend ===")
state["body"] = balance(110.00, granted=10.00)
check("first reading", run(), want_in=["Opus", "8% ctx", "DeepSeek ¥110.00"],
      want_not_in=["4.44", "session", "today"])

# Spend: the balance falls. The session baseline was taken at the first reading.
state["body"] = balance(107.55, granted=10.00)
age_out()   # force the TTL to have expired
# No "today" line here: it would read exactly the same as the session's, and repeating a number
# beside itself is noise. It appears once a *second* session has also spent something.
check("after spending ¥2.45", run(), want_in=["DeepSeek ¥107.55", "session −¥2.45"],
      want_not_in=["today"])

# A second session starts later: its own delta must be smaller than the day's.
state["body"] = balance(106.05, granted=10.00)
age_out()
run(session="sess-b")                                     # records the baseline for sess-b
state["body"] = balance(105.05, granted=10.00)
age_out()
# sess-b's baseline is 106.05 — the reading taken when it first appeared, not the 107.55 that was
# cached at that moment. The day's total still counts from 110.00.
check("second session, separate baseline", run(session="sess-b"),
      want_in=["session −¥1.00", "today −¥4.95"])

print("\n=== a top-up is not a refund ===")
state["body"] = balance(205.05, granted=10.00)
age_out()
check("balance went up", run(session="sess-b"), want_in=["DeepSeek ¥205.05"],
      want_not_in=["session −", "today −"])

print("\n=== currency and flags ===")
state["body"] = balance(12.5, currency="USD")
age_out()
# Switching currency must not produce a delta: the baselines were taken in CNY, and CNY − USD is
# not a number anybody should be shown. They are discarded and the accounting restarts.
check("USD, baselines discarded", run(session="sess-usd"), want_in=["DeepSeek $12.50"],
      want_not_in=["session −", "today −"])

state["body"] = {"is_available": False, "balance_infos": [
    {"currency": "CNY", "total_balance": "0.00", "granted_balance": "0.00",
     "topped_up_balance": "0.00"}]}
age_out()
check("out of money", run(session="sess-flat"), want_in=["DeepSeek ¥0.00", "insufficient"])

# Two currencies, only one funded: the funded one must win.
state["body"] = {"is_available": True, "balance_infos": [
    {"currency": "USD", "total_balance": "0.00", "granted_balance": "0.00", "topped_up_balance": "0.00"},
    {"currency": "CNY", "total_balance": "88.80", "granted_balance": "0.00", "topped_up_balance": "88.80"}]}
age_out()
check("picks the funded currency", run(session="sess-multi"), want_in=["DeepSeek ¥88.80"])

print("\n=== failures degrade, they do not blank ===")
good = balance(88.80)
state["body"], state["status"] = good, 401
age_out()
check("bad key keeps the last figure", run(session="sess-multi"),
      want_in=["DeepSeek ¥88.80", "key rejected"])
state["status"] = 500
age_out()
check("server error", run(session="sess-multi"), want_in=["HTTP 500"])
state["status"] = 200

print("\n=== no key configured ===")
env = {k: v for k, v in ENV.items()}
out = subprocess.run([sys.executable, str(SCRIPT)], input=stdin_json(),
                     capture_output=True, text=True, timeout=20,
                     env={**os.environ, "CLAUDE_CONFIG_DIR": tempfile.mkdtemp(prefix="dsnokey-"),
                          "DEEPSEEK_API_KEY": "", "ANTHROPIC_API_KEY": "", "ANTHROPIC_AUTH_TOKEN": "",
                          "ANTHROPIC_BASE_URL": ""})
check("says so quietly", out.stdout.strip(), want_in=["Opus", "no key"])

print("\n=== an Anthropic key is never sent to DeepSeek ===")
d = tempfile.mkdtemp(prefix="dsleak-")
before = state["hits"]
out = subprocess.run([sys.executable, str(SCRIPT)], input=stdin_json(),
                     capture_output=True, text=True, timeout=20,
                     env={**os.environ, "CLAUDE_CONFIG_DIR": d, "DEEPSEEK_API_KEY": "",
                          "ANTHROPIC_API_KEY": "sk-ant-secret",
                          "ANTHROPIC_BASE_URL": "https://api.anthropic.com"})
time.sleep(1.0)
check("base url is Anthropic → no request at all", out.stdout.strip(), want_in=["no key"])
if state["hits"] != before:
    fails.append("a request was made with an Anthropic key present")
    print("  ✗ no request was made".ljust(50) + f"hits went {before} → {state['hits']}")
else:
    print("  ✓ " + "no request was made".ljust(46) + f"hits still {state['hits']}")

# ...but it IS used when the base url points at DeepSeek, which is the zero-config case.
d = tempfile.mkdtemp(prefix="dsok-")
state["body"] = balance(50.0)
out = subprocess.run([sys.executable, str(SCRIPT)], input=stdin_json(),
                     capture_output=True, text=True, timeout=20,
                     env={**os.environ, "CLAUDE_CONFIG_DIR": d, "DEEPSEEK_API_KEY": "",
                          "ANTHROPIC_AUTH_TOKEN": "sk-deepseek-token",
                          "ANTHROPIC_BASE_URL": "https://api.deepseek.com/anthropic"})
time.sleep(1.2)
out = subprocess.run([sys.executable, str(SCRIPT)], input=stdin_json(),
                     capture_output=True, text=True, timeout=20,
                     env={**os.environ, "CLAUDE_CONFIG_DIR": d, "DEEPSEEK_API_KEY": "",
                          "ANTHROPIC_AUTH_TOKEN": "sk-deepseek-token",
                          "ANTHROPIC_BASE_URL": "https://api.deepseek.com/anthropic"})
check("DeepSeek base url → the token is reused", out.stdout.strip(), want_in=["DeepSeek ¥50.00"])
if "sk-deepseek-token" not in (state["auth_seen"][-1] or ""):
    fails.append("the DeepSeek token was not sent as a bearer token")

print("\n=== the key never reaches disk or stdout ===")
leaked = []
for root, _, files in os.walk(tmp):
    for f in files:
        try:
            if "sk-test-do-not-log" in (Path(root) / f).read_text(errors="ignore"):
                leaked.append(f)
        except OSError:
            pass
print(("  ✓ " if not leaked else "  ✗ ") + "not in the cache files".ljust(46)
      + (f"clean ({len(os.listdir(tmp))} files)" if not leaked else str(leaked)))
if leaked:
    fails.append(f"key found in {leaked}")

print("\n=== the status line never blocks on the network ===")
state["body"] = balance(50.0)
slow = tempfile.mkdtemp(prefix="dsslow-")
t0 = time.time()
subprocess.run([sys.executable, str(SCRIPT)], input=stdin_json(),
               capture_output=True, text=True, timeout=20,
               env={**os.environ, "CLAUDE_CONFIG_DIR": slow, "DEEPSEEK_API_KEY": "sk-x"})
elapsed = (time.time() - t0) * 1000
ok = elapsed < 300
print(("  ✓ " if ok else "  ✗ ") + "cold start, nothing cached".ljust(46) + f"{elapsed:.0f} ms")
if not ok:
    fails.append(f"cold start took {elapsed:.0f} ms")

srv.shutdown()
print()
if fails:
    print("FAILED:")
    for f in fails:
        print("  · " + f)
    sys.exit(1)
print("all pass")
