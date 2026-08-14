#!/usr/bin/env python3
"""Sundial for the status line — DeepSeek balance inside Claude Code.

The same job the pet does, on the one surface a pet cannot reach: the terminal you are typing in.
Sundial reads an allowance and shows what is left; this reads a different provider's allowance and
shows it in Claude Code's own status bar.

Claude Code pipes session JSON to this script on stdin and prints whatever it writes to stdout.
This prints the model, context use, and the DeepSeek account balance with how much this session and
today have cost.

Two facts about DeepSeek's API shape the whole design, and both are worth knowing before reading on:

  1. **There is no "tokens remaining".** DeepSeek is pay-as-you-go: the only account endpoint is
     `GET /user/balance`, which returns money (CNY or USD), and cost is deducted from it as
     tokens × price. So "how much have I got left" is a currency amount, not a token count.

  2. **There is no spend endpoint.** No usage history, no cost query. The only way to know what you
     have spent is to watch the balance go down, which is what this script does — it remembers the
     balance at the start of the session and at the start of the day, and reports the difference.

A third point matters if you are pointing Claude Code at DeepSeek: the `cost.total_cost_usd` that
Claude Code puts on stdin is **not** what DeepSeek charged you. It is Claude Code's own estimate,
computed from Anthropic's price table for the model names it thinks it is talking to. This script
deliberately does not show it. The balance delta is the only figure that comes from DeepSeek.

Install
-------
    cp extras/statusline/sundial-statusline.py ~/.claude/
    chmod +x ~/.claude/sundial-statusline.py

then in ~/.claude/settings.json:

    {
      "statusLine": {
        "type": "command",
        "command": "~/.claude/sundial-statusline.py",
        "padding": 2,
        "refreshInterval": 30000
      }
    }

`refreshInterval` is there because the status line is otherwise only redrawn when something happens
in the session. Without it the balance would freeze on screen while you sit and think.

The key
-------
Nothing to configure if Claude Code is already talking to DeepSeek: this reuses
`ANTHROPIC_AUTH_TOKEN` / `ANTHROPIC_API_KEY` when `ANTHROPIC_BASE_URL` points at deepseek.com.
Otherwise set `DEEPSEEK_API_KEY`, or put the key in `~/.claude/deepseek.key` (chmod 600).

The key is never printed, never written to the cache, and never passed on a command line.
"""

import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import date
from pathlib import Path

BALANCE_URL = "https://api.deepseek.com/user/balance"

STATE = Path(os.environ.get("CLAUDE_CONFIG_DIR", Path.home() / ".claude")) / "deepseek-balance.json"
LOCK = STATE.with_suffix(".lock")

# How old a reading may be before a refresh is kicked off. The status line runs on every assistant
# message; one HTTP request per message would be both rude and pointless, since a balance only moves
# when a request completes.
TTL = 45
# Past this the figure stops being presented as current and gets an age against it.
STALE = 150
# A refresh that has not finished in this long is assumed dead, so the lock does not wedge the
# balance permanently at whatever it last said.
LOCK_TIMEOUT = 30

# Kept only so the session/day deltas do not grow without bound.
MAX_SESSIONS = 24

SYM = {"CNY": "¥", "USD": "$"}

DIM = "\033[2m"
RESET = "\033[0m"
WARN = "\033[33m"
BAD = "\033[31m"


# ── the key ────────────────────────────────────────────────────────────────────────────────────────

def api_key():
    """The DeepSeek key, or None.

    Order matters. `DEEPSEEK_API_KEY` wins because it is unambiguous — someone who sets it means it.
    The Anthropic variables are only trusted when `ANTHROPIC_BASE_URL` actually points at DeepSeek:
    reading them unconditionally would send an Anthropic key to DeepSeek, which is a real credential
    leak to a third party, not merely a failed request.
    """
    if key := os.environ.get("DEEPSEEK_API_KEY"):
        return key.strip()
    base = os.environ.get("ANTHROPIC_BASE_URL", "")
    if "deepseek.com" in base.lower():
        for name in ("ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY"):
            if key := os.environ.get(name):
                return key.strip()
    keyfile = Path(os.environ.get("CLAUDE_CONFIG_DIR", Path.home() / ".claude")) / "deepseek.key"
    try:
        return keyfile.read_text(encoding="utf-8").strip() or None
    except OSError:
        return None


# ── state ──────────────────────────────────────────────────────────────────────────────────────────

def load():
    try:
        with STATE.open(encoding="utf-8") as f:
            s = json.load(f)
        return s if isinstance(s, dict) else {}
    except (OSError, ValueError):
        return {}


def save(state):
    """Write via a temporary file in the same directory, then rename.

    The status line and a background refresh can be running at the same time, and a half-written
    file read by the other one shows up as the balance vanishing for a frame. Rename is atomic
    within a filesystem, so a reader sees either the old file or the new one.
    """
    try:
        STATE.parent.mkdir(parents=True, exist_ok=True)
        tmp = STATE.with_suffix(".tmp")
        with tmp.open("w", encoding="utf-8") as f:
            json.dump(state, f)
        os.replace(tmp, STATE)
    except OSError:
        pass


# ── fetching ───────────────────────────────────────────────────────────────────────────────────────

def fetch(key):
    """One request. Returns the parsed balance, or a dict with an `error` for the line to show."""
    req = urllib.request.Request(
        BALANCE_URL,
        headers={"Authorization": "Bearer " + key, "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=8) as r:
            body = json.load(r)
    except urllib.error.HTTPError as e:
        # 401 is the one worth naming: it means the key is wrong, which no amount of retrying fixes.
        return {"error": "key rejected" if e.code in (401, 403) else f"HTTP {e.code}"}
    except urllib.error.URLError as e:
        return {"error": "offline" if isinstance(e.reason, OSError) else "unreachable"}
    except (ValueError, TimeoutError):
        return {"error": "bad response"}

    infos = body.get("balance_infos") or []
    if not isinstance(infos, list) or not infos:
        return {"error": "no balance"}
    # Several currencies can come back. Prefer the one with money in it — a zeroed USD row alongside
    # a funded CNY row would otherwise be reported as an empty account.
    def total(info):
        try:
            return float(info.get("total_balance", 0))
        except (TypeError, ValueError):
            return 0.0
    best = max((i for i in infos if isinstance(i, dict)), key=total, default=None)
    if best is None:
        return {"error": "no balance"}
    # The API returns these as strings ("110.00"), not numbers.
    def num(field):
        try:
            return float(best.get(field, 0))
        except (TypeError, ValueError):
            return 0.0
    return {
        "currency": best.get("currency", ""),
        "total": num("total_balance"),
        "granted": num("granted_balance"),
        "topped_up": num("topped_up_balance"),
        "is_available": bool(body.get("is_available", True)),
        "error": None,
    }


def refresh(session_id):
    """Fetch and fold into the stored state. Runs in the background process, never in the status line."""
    key = api_key()
    if not key:
        return
    result = fetch(key)
    state = load()
    state["fetched_at"] = time.time()
    if result.get("error"):
        # Keep the last good reading: a momentary network failure should not blank the balance, only
        # mark it as not current.
        state["error"] = result["error"]
    else:
        state["error"] = None
        # A change of currency invalidates every stored baseline: subtracting a CNY figure from a USD
        # one produces a number, and that number is nonsense. Start the accounting again instead.
        if state.get("currency") and state["currency"] != result["currency"]:
            state.pop("sessions", None)
            state.pop("day", None)
        state.update({k: result[k] for k in
                      ("currency", "total", "granted", "topped_up", "is_available")})
        today = date.today().isoformat()
        if state.get("day") != today:
            state["day"] = today
            state["day_start"] = result["total"]
        sessions = state.get("sessions")
        if not isinstance(sessions, dict):
            sessions = {}
        if session_id and session_id not in sessions:
            sessions[session_id] = result["total"]
        if len(sessions) > MAX_SESSIONS:
            # Oldest first — dict order is insertion order, and the ones at the front are the
            # sessions that ended long ago.
            for k in list(sessions)[: len(sessions) - MAX_SESSIONS]:
                sessions.pop(k, None)
        state["sessions"] = sessions
    save(state)


def kick_off(session_id):
    """Start a refresh without waiting for it.

    The status line must not block on the network. Claude Code debounces at 300 ms and **cancels an
    in-flight status line script** when a new update arrives, so a blocking request would not merely
    be slow — much of the time it would be killed part-way and the balance would never appear.
    """
    now = time.time()
    try:
        if now - LOCK.stat().st_mtime < LOCK_TIMEOUT:
            return                      # somebody is already on it
    except OSError:
        pass
    try:
        LOCK.parent.mkdir(parents=True, exist_ok=True)
        LOCK.touch()
    except OSError:
        return
    try:
        subprocess.Popen(
            [sys.executable, os.path.abspath(__file__), "--refresh", session_id or ""],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            start_new_session=True,     # survives the status line being cancelled
        )
    except OSError:
        pass


# ── formatting ─────────────────────────────────────────────────────────────────────────────────────

def money(currency, amount):
    sym = SYM.get(currency, (currency + " ") if currency else "")
    return f"{sym}{amount:,.2f}"


def age(seconds):
    if seconds < 90:
        return f"{int(seconds)}s"
    if seconds < 5400:
        return f"{int(seconds / 60)}m"
    return f"{int(seconds / 3600)}h"


def balance_segment(state, session_id, has_key):
    if not has_key:
        return f"{DIM}DeepSeek: no key{RESET}"
    if "total" not in state:
        err = state.get("error")
        return f"{WARN}DeepSeek: {err}{RESET}" if err else f"{DIM}DeepSeek: …{RESET}"

    currency = state.get("currency", "")
    total = state["total"]
    parts = [f"DeepSeek {money(currency, total)}"]

    # Spend is the balance going down, so only a fall counts. A top-up makes the delta negative,
    # which is not a refund and must not be reported as one.
    spent_session = None
    start = (state.get("sessions") or {}).get(session_id)
    if start is not None and start - total > 0.0049:
        spent_session = start - total
    spent_day = None
    if state.get("day") == date.today().isoformat() and state.get("day_start") is not None:
        d = state["day_start"] - total
        if d > 0.0049:
            spent_day = d

    if spent_session is not None:
        parts.append(f"session −{money(currency, spent_session)}")
    if spent_day is not None and (spent_session is None or spent_day - spent_session > 0.0049):
        parts.append(f"today −{money(currency, spent_day)}")

    if not state.get("is_available", True):
        parts.append(f"{BAD}insufficient{RESET}")

    line = f"{DIM} · {RESET}".join(parts)
    fetched = state.get("fetched_at", 0)
    old = time.time() - fetched
    if state.get("error"):
        line += f" {WARN}({state['error']}, {age(old)} old){RESET}"
    elif old > STALE:
        line += f" {DIM}({age(old)} ago){RESET}"
    return line


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--refresh":
        refresh(sys.argv[2] if len(sys.argv) > 2 else "")
        try:
            LOCK.unlink()
        except OSError:
            pass
        return

    try:
        data = json.load(sys.stdin)
    except (ValueError, OSError):
        data = {}

    session_id = data.get("session_id") or ""
    state = load()
    has_key = api_key() is not None
    # A session whose baseline has not been recorded forces a reading even inside the TTL. Its
    # baseline is what every later "session −" figure is measured against, so it has to come from a
    # fresh reading: taking the cached one instead charges this session with whatever *other*
    # sessions spent since that reading was taken. Recording baselines is left entirely to
    # `refresh`, which by definition has just been to the server.
    unknown_session = bool(session_id) and session_id not in (state.get("sessions") or {})
    if has_key and (unknown_session or time.time() - state.get("fetched_at", 0) > TTL):
        kick_off(session_id)

    bits = []
    if model := (data.get("model") or {}).get("display_name"):
        bits.append(model)
    ctx = data.get("context_window") or {}
    if (pct := ctx.get("used_percentage")) is not None:
        bits.append(f"{pct:.0f}% ctx")
    bits.append(balance_segment(state, session_id, has_key))
    print(f"{DIM} | {RESET}".join(bits))


if __name__ == "__main__":
    main()
