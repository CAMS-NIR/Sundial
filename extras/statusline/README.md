# Sundial for the status line

The same job the pet does, on the one surface a pet cannot reach: the terminal you are typing in.
Sundial reads an allowance and shows what is left — this reads **DeepSeek's** allowance and shows it
in Claude Code's own status bar.

```
Opus │ 8% ctx │ DeepSeek ¥107.55 · session −¥2.45 · today −¥12.80
```

## Read this first: what DeepSeek can and cannot tell you

**There is no "tokens remaining".** DeepSeek's entire account API is one endpoint,
[`GET /user/balance`](https://api-docs.deepseek.com/api/get-user-balance/), and it returns *money* —
a CNY or USD balance — not a token quota. Billing is pay-as-you-go: cost is `tokens × price`,
deducted from the balance, with promotional credit spent before topped-up funds. So "how much have I
got left" can only be answered in currency.

**There is no spend endpoint either.** No usage history, no cost query, nothing. The only way to know
what you have spent is to watch the balance fall, which is what this does: it remembers the balance
when the session started and when the day started, and reports the differences.

**Do not trust `total_cost_usd` when Claude Code is pointed at DeepSeek.** Claude Code puts a
`cost.total_cost_usd` on the status line's stdin, but it is Claude Code's own estimate from
Anthropic's price table for the model names it believes it is talking to — not what DeepSeek charged.
This script deliberately ignores it. The balance delta is the only figure that comes from DeepSeek.

## Install

```bash
cp extras/statusline/sundial-statusline.py ~/.claude/
chmod +x ~/.claude/sundial-statusline.py
```

Then in `~/.claude/settings.json`:

```json
{
  "statusLine": {
    "type": "command",
    "command": "~/.claude/sundial-statusline.py",
    "padding": 2,
    "refreshInterval": 30000
  }
}
```

`refreshInterval` matters. Without it the status line is only redrawn when something happens in the
session, so the balance would sit frozen on screen while you read or think.

Note that turning on a custom status line makes Claude Code hide most of the footer's keyboard hints,
including `esc to interrupt`. That is how the feature works, not something this script does.

## The key

Nothing to configure if Claude Code is already talking to DeepSeek. When `ANTHROPIC_BASE_URL`
contains `deepseek.com`, the script reuses `ANTHROPIC_AUTH_TOKEN` or `ANTHROPIC_API_KEY` — the same
key Claude Code is already using.

Otherwise, either:

```bash
export DEEPSEEK_API_KEY=sk-...
```

or put it in a file, which keeps it out of your shell history and your environment:

```bash
printf %s 'sk-...' > ~/.claude/deepseek.key && chmod 600 ~/.claude/deepseek.key
```

**An Anthropic key is never sent to DeepSeek.** The `ANTHROPIC_*` variables are only read when the
base URL actually points at DeepSeek. Reading them unconditionally would ship an Anthropic key to a
third party — a real credential leak, not just a failed request. There is a test for this.

The key is never printed, never written to the cache file, and never passed as a command-line
argument (where it would be visible to anyone running `ps`).

## What it shows

| Segment | Meaning |
|---|---|
| `Opus` | the model Claude Code thinks it is using |
| `8% ctx` | context window used |
| `DeepSeek ¥107.55` | account balance, granted credit included |
| `session −¥2.45` | balance fall since this session started |
| `today −¥12.80` | balance fall since midnight. Hidden when it would be the same number as the session's |
| `insufficient` | `is_available: false` — the account cannot make calls |
| `(offline, 4m old)` | the last reading, and why it is not current |
| `DeepSeek: no key` | nothing configured |

A balance that goes *up* is a top-up, not a refund, and is never reported as negative spend.

## How it avoids being slow

The status line runs on every assistant message, debounced at 300 ms, and **Claude Code cancels an
in-flight status line script when a new update arrives.** A blocking HTTP request would therefore not
merely be slow — much of the time it would be killed part-way and the balance would never appear at
all.

So the foreground never touches the network. It prints from a cache file and, if that is more than
45 s old, spawns a detached background process to refresh it. Cold start with nothing cached measures
about 50 ms. A lock file keeps concurrent sessions from stampeding the endpoint, and the cache is
shared across sessions rather than per-session, because a balance is a property of the account, not
of the window you are typing in.

One exception to the TTL: a session that has never been seen forces a reading. Its baseline is what
every later `session −` figure is measured against, so it has to come from a fresh reading — using
the cached one charges this session with whatever *other* sessions spent since. That was a real bug,
caught by the test below.

## Tests

```bash
python3 test.py
```

No DeepSeek key needed. A stub HTTP server stands in for `/user/balance` and returns exactly the
documented shape — amounts as strings, `is_available`, `balance_infos` as a list — so the parsing,
the spend arithmetic, and the failure paths are exercised rather than reasoned about. Fourteen checks
covering: spend across two overlapping sessions, a top-up, USD, an account out of money, two
currencies with only one funded, a currency change invalidating the baselines, a rejected key, an
HTTP 500, no key at all, the Anthropic-key leak guard, the key not reaching disk, and the cold-start
latency.

## Not verified

The machine this was written on has no DeepSeek key and Claude Code pointed at
`api.anthropic.com`, so **it has never run against the real endpoint.** Everything is checked against
the documented response shape via a local stub. If the live API differs from its documentation, the
first symptom will be `DeepSeek: bad response` or `no balance` in the status line — run
`python3 ~/.claude/sundial-statusline.py --refresh` by hand and then look at
`~/.claude/deepseek-balance.json` to see what came back.
