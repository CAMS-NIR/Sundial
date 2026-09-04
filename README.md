# Sundial · 日晷

*English · [简体中文](README.zh-CN.md)*

A small sun that sits on your desktop, showing live Claude Code session activity
and how much of your usage allowance is left. macOS and Windows, with the figures
on an [Apple Watch](#on-your-wrist) too.

**A subscription is not required.** The session half reads local files, so it
works the moment you install it; only the two usage dials need Claude Max or Pro.

> **An unofficial personal project. It is not affiliated with Anthropic, nor
> endorsed or supported by them.** The usage half depends on an undocumented
> endpoint and may stop working at any time — see [Please read this first](#-please-read-this-first).
>
> Written with Claude Code, reviewed and tested by a human.

<p align="center">
  <img src="docs/demo.gif" width="380"
       alt="Light mode: the sun dozes, expands on hover, a session starts, the cursor approaches and the rays are drawn towards it, the session finishes and is marked unread, then everything folds away">
  <img src="docs/demo-dark.gif" width="380"
       alt="Dark mode: the same sequence in the dark palette">
</p>

<p align="center"><sub>
Left: light mode · Right: dark mode (follows the system setting)<br>
Dozing → expand on hover → a session begins → the rays reach towards the cursor →
left alone, the dials pull and push the rays into a slow breath → finished, unread → folded away
</sub></p>

<p align="center">
  <img src="docs/demo-dodge.gif" width="380"
       alt="Light mode, nothing running: the sleeping sun pulls its rays away from the approaching cursor and leans back">
  <img src="docs/demo-dodge-dark.gif" width="380"
       alt="Dark mode: the same, in the dark palette">
</p>

<p align="center"><sub>
With nothing running, the gravity reverses: the sleeping sun <em>shies away</em> from
the cursor rather than reaching for it — rays drawn in on the near side, pushed out on the far side.
</sub></p>

---

## Download

Grab the latest build from [Releases](../../releases):

| Platform | File | Notes |
|---|---|---|
| macOS 13+ | `Sundial-x.y.z-macOS.zip` | Universal binary; runs on both Intel and Apple silicon |
| Windows 10/11 | `Sundial-x.y.z-Windows-x64.exe` | Self-contained; no .NET installation needed |

**Opening it for the first time on macOS.** The app is not notarised by Apple,
so Gatekeeper will stop it. Either drag it into Applications and run this once
in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Sundial.app
```

…or avoid the terminal entirely: double-click, let it be blocked, then open
**System Settings › Privacy & Security**, scroll down to the notice about
Sundial, and choose **Open Anyway**.

**Opening it for the first time on Windows.** SmartScreen will show a blue
warning, because the executable is not signed with a Microsoft code-signing
certificate. Choose **More info → Run anyway**.

---

## What it does

### Two usage dials (Max / Pro only)

A ring sits on either side of the sun, with the percentage in the middle and a
label beneath.

- **Left ring (honey gold)** — the five-hour allowance.
- **Right ring (apricot pink)** — whichever weekly allowance is under the most
  pressure. That may be *Weekly · all models*, or a limit belonging to one
  particular model. Whichever is tightest is the one shown, and the label
  changes with it.

Details worth knowing:

- The arc fills **clockwise** from the top, easing smoothly as the figure changes.
- **Overruns are shown honestly.** If the endpoint returns 106%, it says 106%
  rather than clamping to 100. Clamping would suggest you had *just* run out,
  hiding how far past the line you actually are.
- The easing state is **kept per ring position, not per label**. The limit shown
  on the right changes identity from time to time; keeping state by label means a
  newly promoted label has no history and grows from zero, which reads as usage
  suddenly collapsing (measured: a jump from 216° to 54° in a single frame).

### The sun is itself the indicator

Even folded down to a single sun, a glance tells you where things stand.

- **Its expression** follows usage: a broad grin when there is room, a flat line
  around halfway, a frown as the limit approaches. Eyebrows only appear once
  things get tight, angled high on the inside.
- **Its colour** deepens continuously with usage, rather than stepping between bands.
- **The ray tips** take on the colour of the dial on that side, and **glow
  brighter the fuller it gets**. The gradient sits only at the far end — the
  roots keep the body colour, so the colour reads as having been picked up
  *from* the dial.
- **Ray length** is pulled by the dials on either side: whichever allowance is
  tightest draws the rays towards it, and it does so as **a breath that both
  attracts and repels** — reaching out on the positive half-cycle, drawing back
  on the negative. The fuller the allowance, the faster the breathing. The two
  sides run in opposite phase, so the whole corona sways.
- **Cursor gravity.** As the pointer approaches — from outside the window, not
  just within it — the rays are drawn towards it, the body leans in slightly, the
  eyes follow, and the grin widens. While dozing this reverses: the rays shy away
  and the body draws back.
- **Dozing.** With no session running the sun turns grey, closes its eyes and
  drifts a few z's. The usage signal survives even then, in the brightness of the
  ray tips, so the folded state is never entirely mute.

### Session blocks

One block per running Claude Code session, up to four:

- Session title, what it is doing, and **how long the current turn has been running**.
- **Context consumption** (for instance `824.8k / 1.0M`), read from the ring on
  the right of the block. This figure needs no subscription.
- Status: `Thinking` · `Waiting for you` (a session asking a question **jumps to
  the top**) · `Background task running` · `Unread · just finished` ·
  `Not responding · no update for N min`.
- Click a block to dismiss the "finished but unread" marker.
- Blocks **roll** in and out, with the ones below sliding up in step, rather than
  appearing and vanishing on the spot.

The dial on the right of each block carries two readings at once, which only
works because they sit on separate tracks. **How full the context window is** is
a static arc from twelve o'clock, neutral and deepening as it fills, with the
figure in the middle — the one thing on the card with no colour of its own, so
that the two dials and the sun keep theirs. **What the session is doing** is motion on the track outside it: a
comet travelling round while it thinks, the whole halo pulsing while it waits for
you. A finished turn you have not read yet is marked by a breathing dot in front
of the word `Unread` instead, next to the thing it qualifies. A spinner could not
have absorbed the context reading — its legibility came from the arc length
itself oscillating, so length was already spoken for.

Working out *when* things happened turned out to be the fiddly part, and several
faults have been fixed along the way: the turn's start is anchored to the user's
message itself (locating it via `last-prompt` runs 112 seconds late); pressing
Esc clears the start; placeholder records left by API errors are no longer taken
as the end of a turn; and a timeout reports *not responding* rather than
pretending the work finished.

### The interface

- **When idle, only the sun remains**, floating on the desktop with no card and
  no backing.
- Hovering expands it; moving away folds it up. Folding uses an S-curve over
  0.62 s, and the dials fade out ahead of the window — otherwise they are cut off
  by the window edge and appear to snap out of existence.
- On macOS the card is the system's **Liquid Glass** (`NSGlassEffectView`); on
  Windows it is a hand-drawn translucent panel (see [Known limitations](#known-limitations)).
- It follows the system **light / dark** setting, and both palettes have had
  their contrast measured item by item.
- Drag to move it; the position is remembered. The glass takes on a warm tint
  while a session waits for your input.
- There is a small sun in the **menu bar / system tray** too, and **it turns
  while a session is running**.

### Everything else

- **Minimise.** A button appears in the top-left corner of the card on hover —
  a 14pt disc, the size and glyph proportions AppKit uses for a window's own
  miniaturise button. Press it and everything folds down to the sun alone, and
  stays there — hovering will not pop it back open. Click the sun to bring the card back. If a session starts
  waiting on an answer while you are minimised, the sun pulses rather than
  forcing the card open: the reminder still reaches you, without overriding the
  decision you just made.
- **Interface language.** English or 简体中文, or follow the system, from the
  Language submenu. Following the system is the default; choosing explicitly
  sticks, so a later change to the system setting will not override it.
- Context menu: sign in / sign out, refresh now, keep the usage breakdown open,
  minimise to just the sun, open the web usage page, language, clearer glass,
  always on top, launch at login, bring the pet back to the centre of the
  screen, quit.
- The current version number sits at the top of the menu — worth quoting in any
  bug report.
- System accessibility settings are respected: **Reduce Motion** disables the
  cursor-following displacement, **Reduce Transparency** substitutes an opaque panel.
- Power: idle drops to 24 fps and disk polling slows down. **While a session is
  running, however, it does use CPU continuously** — full-frame custom drawing
  plus a transcript poll every 0.8 s, measured at roughly a third of one core
  (28–37% on macOS). On a laptop it will sit fairly high in Activity Monitor.
  On macOS the drawing stops entirely when the display sleeps, and the transcript
  poll drops to once every 15 seconds — or stops too, if the watch app is not in
  the picture. The Windows build does not yet manage any of this.

---

## Using it without a subscription

The two halves of the app are independent:

| | Where the data comes from | Account needed? |
|---|---|---|
| Session state, context consumption | Local transcript files under `~/.claude` | **No** |
| The two usage dials | Anthropic's endpoint | Max / Pro |

Without a subscription, Claude's authorisation page states plainly that
connecting Claude Code requires Max or Pro, and refuses. **That is expected —
simply skip signing in.** The sun and the session blocks carry on as usual.

The "or use an API key" option on that page does not help here: it is a
different billing arrangement, with no *subscription allowance* figure to show.

### Even with a subscription, most people never sign in

There are two ways the dials can obtain credentials, and **the first is the default**:

1. **Reuse the credentials Claude Code already holds** (Keychain, or
   `~/.claude/.credentials.json`). If you have signed in to the command-line
   Claude Code, this simply works — **the dials are there on first launch, and no
   authorisation flow takes place at all**.
2. **Have Sundial sign in itself** — needed only when the first route finds
   nothing. The usual reason is that you are using the **desktop** Claude Code,
   which keeps its sign-in elsewhere.

In other words, *Sign in to Claude account* in the menu is a fallback rather than
a required step. If the dials are already turning, you can ignore it.

---

## Building it yourself

```bash
# macOS (requires the Xcode command line tools)
cd src
./build.sh              # local debug build, installed alongside the repository
./build.sh share        # universal binary (Intel + Apple silicon), packaged into dist/
./build.sh release      # requires a Developer ID certificate; includes notarisation

# Icons (only needed after changing the shape of the sun)
./icon/make-icons.sh          # light background
./icon/make-icons.sh dark     # dark background

# Apple Watch, and the Mac app with iCloud (requires Xcode, XcodeGen and a Developer team)
cd src-watch
./build.sh mac          # Mac app signed with the iCloud entitlement → ../Sundial.app
./build.sh watch        # watch app onto the paired Apple Watch (Developer Mode on)
./build.sh sim          # watch app in the simulator with sample figures, plus a screenshot
./build.sh testflight   # archive and upload the watch app to App Store Connect (TestFlight)
./build.sh project      # only regenerate Sundial.xcodeproj, to open in Xcode

# Windows build, cross-compiled on macOS (requires the .NET 10 SDK: brew install dotnet)
cd src-windows
./build.sh x64           # win-x64
./build.sh arm64         # win-arm64 (Snapdragon X and similar)
./build.sh check         # verification only: core logic plus offscreen renders to PNG
```

The `VERSION` file at the repository root is the single source of truth for the
version number; both build scripts read it.

---

## Repository layout

```
VERSION                     single source of truth for the version number
src/                        macOS build (Swift + AppKit)
  ├ PetView.swift           all drawing and animation state
  ├ App.swift               window, menus, tray, power, accessibility
  ├ Activity.swift          reads Claude Code transcripts
  ├ Usage.swift             usage endpoint parsing and fetch scheduling
  ├ Auth.swift              OAuth PKCE and token storage
  ├ Model.swift / Theme.swift / Lang.swift
  ├ Snapshot.swift          the wrist copy: what crosses to the watch (Foundation only, shared)
  ├ Wrist.swift             writes the wrist copy to iCloud's key-value store
  └ icon/                   icon generator
src-watch/                  Apple Watch app + complication, and the Xcode project for both platforms
  ├ project.yml             XcodeGen spec: Mac app (from src/), watch app, widget, iOS stub for TestFlight
  ├ Watch/ · Widget/        SwiftUI watch app and the WidgetKit complications
  ├ Shared/                 store reader, palette, sample figures
  └ build.sh                build, sign, install on the paired watch
src-windows/                Windows build (C# + Avalonia)
  ├ src/Sundial.Core/       pure logic, no UI dependency — testable on macOS
  ├ src/Sundial.App/        Avalonia interface
  └ tests/
     ├ LiveCheck/           runs the core layer against real local transcripts
     └ RenderCheck/         renders offscreen to PNG for frame-by-frame comparison with macOS
extras/statusline/          Sundial for the status line — DeepSeek balance inside Claude Code
  ├ sundial-statusline.py   the script; no dependencies beyond python3
  └ test.py                 14 checks against a stub of DeepSeek's balance endpoint
tests/                      standalone checks: snap geometry, DeepSeek parsing, the wrist copy
dist/                       packaged builds produced by `./build.sh share`
docs/                       images used by this README
  └ make-demo.swift         offscreen frame-by-frame renderer for the demo GIFs
                            (not a screen recording — reruns are identical)
NOTES.md                    maintenance notes: design decisions and the traps hit along the way
```

Both platforms share the same shape parameters and behavioural logic; fifteen
key constants are compared item by item to keep them in step.

---

## Other providers

If you point Claude Code at a different backend — `ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic`
and a DeepSeek key, say — **the two usage dials stop meaning anything.** They read Anthropic's usage
endpoint, which knows nothing about a DeepSeek account, so what they show has no relation to what you
are actually being billed for. The session half keeps working: it reads local transcripts and does not
care who served the response.

`extras/statusline/` covers that case on the surface where it matters. It is the same idea as the pet —
read an allowance, show what is left — for DeepSeek, printed into Claude Code's own status bar:

```
Opus │ 8% ctx │ DeepSeek ¥107.55 · session −¥2.45 · today −¥12.80
```

Two things about DeepSeek are worth knowing before expecting more of it: there is **no "tokens
remaining"** (the only account endpoint returns a money balance — billing is pay-as-you-go, cost is
tokens × price), and there is **no spend endpoint at all**, so spend can only be derived by watching
the balance fall. See `extras/statusline/README.md`.

## On your wrist

<a id="apple-watch"></a>

<p align="center">
  <img src="docs/watch-sim.png" width="211"
       alt="The watch app in the simulator: two dials, 42% and 71%, over a session card that is waiting for an answer">
</p>

The same figures on an Apple Watch: the two dials, the sessions, and a
complication for the watch face. It is a watch-only app (no iPhone half), and
it needs no configuration once installed — the Mac is doing all the work.

**How it works.** The watch cannot see any of what Sundial reads. The usage
token lives in the Mac's Keychain and the sign-in flow pastes a code from a
browser, which a watch does not have; the transcripts are files under
`~/.claude`. So the Mac stays the only reader of both, and every minute or so
it writes a small digest — percentages, reset times, session titles and context
figures, **never the token** — to iCloud's key-value store under your Apple ID.
The watch app reads that store. Nothing passes through any server of ours;
there is no account to make and nothing to point at anything.

**What it shows.** Both dials with the sun between them — the same creature as
on the Mac, rays breathing towards whichever dial is tighter and taking its
colour at the tip, the body deepening and the expression souring with usage,
grey and dozing when nothing runs, pulsing brighter while a session waits for
you — then the plan name, one card per running or unread session (title, what
it is doing, a live turn timer, the context dial), and which Mac wrote it and
when. The sun animates only while the app is on screen. Past eight minutes without a write the figures are
dimmed under a notice saying when the Mac was last heard from — a Mac that has
gone to sleep stops writing, and a frozen figure shown as current would be a lie.

**The complication** comes in the circular, corner, rectangular and inline
families. WidgetKit refreshes complications on its own budget (roughly every
fifteen minutes at best), so the face is "about right" and the app is where the
live picture is; opening the app also reloads the complication straight away.

**What it needs.**

- The Mac build from the Xcode project (`src-watch/build.sh mac`), which is
  signed with the iCloud entitlement. The `src/build.sh` builds cannot write to
  iCloud and say so once in the log; everything else about them is unchanged.
- The same Apple ID signed in to iCloud on the Mac and on the watch (via its
  iPhone), with iCloud Drive on.
- watchOS 10 or later.

**Installing it on your own watch** needs an Apple Developer membership (the
iCloud entitlement is tied to a team) and Developer Mode switched on on the
watch (Settings › Privacy & Security › Developer Mode). Then:

```bash
cd src-watch
./build.sh          # Mac app with iCloud → ../Sundial.app, and the watch app onto the paired watch
```

The first run registers the App IDs with the iCloud capability and your Mac
and watch as development devices. If Xcode cannot reach the watch (the debug
connection over Wi-Fi is temperamental), go through TestFlight instead:
`./build.sh testflight` archives and uploads, and the TestFlight app on the
iPhone installs it on the watch. That needs an app record on App Store Connect
first (platform iOS, bundle id `com.cams-nir.sundial.watch`) — App Store Connect
has no watchOS platform, so a watch-only app travels as an iOS app with no code
that carries the watch app inside, which is also how Xcode's own template does it.

To hand it to somebody else, distribute both halves through TestFlight or the
stores from the same team: their Mac writes to their iCloud, their watch reads
from it, and there is nothing for them to set up.

## Data and privacy

The session half **only reads local files**. What it reads is set out below in
some detail, because "it doesn't read your messages" is the sort of claim that
is very easily overstated:

| What is read | What for | Displayed? |
|---|---|---|
| Record type, timestamps | Busy/idle detection, elapsed time for the current turn | No |
| `custom-title` / `ai-title` | Session title | **Yes** — permanently, on your desktop |
| Token counts, model name | Context consumption percentage | Yes (the figures only) |
| The **opening characters** of user messages | Recognising `[Request interrupted` (Esc) and `<task-notification` (background task finished) | No |

That last row deserves to be spelt out: the parser **does read the text of your
messages into memory** — [Activity.swift](src/Activity.swift) assembles it into
a string in order to test its prefix. It is not displayed, not retained and not
sent anywhere, but saying the app "never touches your messages" would not be accurate.

Note also that **session titles are shown on your desktop**. If a title contains
something sensitive, it is visible in screenshots and while screen-sharing.

- The sign-in token is stored locally only: on macOS in the application support
  directory (mode 0600), on Windows encrypted with DPAPI, so only your account
  can read it.
- Apart from the usage endpoint described below, nothing is sent anywhere. No
  analytics, no crash reporting.
- With the watch build, the digest described in [On your wrist](#on-your-wrist)
  goes to **your own** iCloud account: percentages, reset times, session titles
  and context figures. The token does not; neither does any message text.

---

## ⚠️ Please read this first

**This is an unofficial personal project with no connection to Anthropic.**

Two of its dependencies come with no guarantees whatsoever.

1. **Usage figures come from an undocumented endpoint,** `GET /api/oauth/usage`.
   Nothing about it is promised to remain stable; it may change or disappear at
   any time. When that happens the app will say it received data it could not
   make sense of, rather than inventing a figure for you.
2. **The fallback sign-in route reuses Claude Code's own OAuth `client_id`**
   instead of credentials registered for this app. The identifier itself is not a
   secret, but putting a third-party program through that authorisation flow
   **may not be consistent with Anthropic's terms of service**, and the route may
   well be tightened in future. The default route — reusing credentials that
   already exist — is unaffected, as it makes no authorisation request at all.

Realistically the consequence of both is that **the dials stop turning one day**,
not that something happens to your account: reading usage is a single `GET`,
writes nothing, and consumes no allowance.

One point does need stating plainly, though: **the fallback sign-in requests
broader permissions than reading usage requires.** The scope is
`org:create_api_key user:profile user:inference`
([Auth.swift:14](src/Auth.swift#L14)) — Claude Code's own set, carried over
verbatim rather than pared down to what this app needs. Sundial uses it solely to
call the usage endpoint, but **the scope you approve on the authorisation page is
genuinely wider than that**. If that bothers you, do not take this route; reusing
existing credentials makes no authorisation request.

**Both points affect the usage dials only.** The session half reads local
transcript files, depends on no endpoint, and needs no account.

---

## Known limitations

- The macOS build is ad-hoc signed and **not notarised** (only a free Apple
  Development certificate is available, which cannot produce a Developer ID
  signature), so the quarantine flag has to be cleared by hand on first launch.
- The Windows build supports only a **natively installed** Claude Code; it cannot
  see transcripts inside WSL. The usage dials are unaffected.
- The Windows card is a hand-drawn translucent panel rather than system acrylic.
  Acrylic applies only to a whole rectangular window, and this pet changes shape
  every frame, so enabling it exposes a rectangular backing outside the rounded
  corners. There is an experimental switch in the menu; either way this aspect
  remains a notch behind the macOS build.
- The icon does not follow the system light/dark setting — the traditional macOS
  `.icns` format cannot express that. A dark version lives at
  `src/Sundial-dark.icns`; run `./icon/make-icons.sh dark` to switch.
- **Not yet verified on real hardware:** Intel Macs, macOS 13/14/15, VoiceOver
  actually speaking the interface, and on Windows the tray menu, launch at login
  and acrylic blur. The Windows sign-in flow *has* been verified on real hardware.

---

## Supporting this

It is free, MIT-licensed, and built in spare time. If it saves you from
opening `/usage` for the tenth time today, a small sponsorship is welcome and
entirely optional — nothing is gated behind it, and nothing ever will be.

Bug reports and reproduction steps are worth just as much. The awkward ones —
timing that looks wrong, a session block that says the wrong thing — are
exactly what is hardest to find alone.

---

## Licence

MIT — see [LICENSE](LICENSE).
