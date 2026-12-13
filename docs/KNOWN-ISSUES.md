# Known issues

This file tracks defects found by reading the ZxCMC source (`zxcmc.ahk` and
its `.ks` twin) and their status. Most issues from the first review were
**fixed on the `Experimental` branch**, which has since been merged into
`master`; line references below may still point at the original branch
review.

## Open

### 9. Macro Builder resize is broken under Linux/GTK

**Severity: LOW** — cosmetic, self-documented.

**Where:** `zxcmc.ks` carries the author's own
`total_hours_wasted_here: 16` note; the .ahk twin's `BuilderSize` works under
Windows only.

**What happens:** resizing the Builder window under GTK does not reflow the
action list and button row.

**Workaround:** keep the window at its default size (820x536); the builder
is still fully usable.

**Status:** accepted. This one is deliberately left alone.

### By design (not bugs)

- **Macro `run:`/`rw:` commands always run hidden** — the hard-coded `Hide`
  console for macro-run shell commands is intended behavior, not an
  oversight. Put interactive work in a Command Mapper binding instead (the
  `&` prefix there respects the profile's hidden-shell setting).
- **Settings INI encoding differs between runtimes** — the `.ahk`
  (AutoHotkey) targets UTF-16, the `.ks` (Keysharp) BOM-less UTF-8; either
  suite can read the other's output for the ASCII values stored here.
- **Tooltips and ListView theming differ off-Windows** — platform
  limitations of Keysharp, documented in the README's
  [Status & caveats](../README.md#status--caveats). (The old UpDown
  styling caveat is gone: the Settings tab uses plain number Edits now,
  see #18.)

## Fixed on `Experimental`

These were fixed in the `Experimental` branch and are expected to land in
`Main` after manual testing. Keep the descriptions here as a paper trail
until then.

| # | Title (fixed) | Fix, in brief |
|---|---|---|
| [1](#1-editing-a-pixel-binding-destroys-its-trigger-fixed) | Editing a pixel binding destroys its trigger | PX/PY/PC/PM fields are prefilled from the binding when editing |
| [2](#2-undo-does-not-cover-import-fully-fixed) | Undo does not cover import fully | Undo snapshots **all** profiles (bindings incl. Icp/SendMode, macros, settings); Undo restores the full state and re-registers |
| [3](#3-zxcmc-ahk-cannot-run-on-plain-autohotkey-v20-fixed) | `zxcmc.ahk` cannot run on plain AutoHotkey v2.0 | Layout uses `XC()`/`YC()` helpers: Keysharp `xc`/`yc` where supported, computed absolute `x`/`y` (Tab display area via `TCM_ADJUSTRECT`) on plain AHK v2.0 |
| [4](#4-profile-import-bypasses-the-safety-gate-fixed) | Profile import bypasses the safety gate | Import parses to temp state, reports rejected lines, shows the same Yes/No/Cancel gate, and pushes an undo snapshot |
| [5](#5-pixel-triggers-ignore-the-window-scope-fixed) | Pixel triggers ignore the window scope | Watchers carry the binding's `[wintitle]` scope; while the scoped window is inactive they skip firing and re-arm |
| [6](#6-run-at-startup-required-an-admin-token-unnecessarily-fixed) | "Run at startup" required an admin token unnecessarily | The `A_IsAdmin` gate was removed; the label reads "Run at startup" |
| [7](#7--prefix-under-uncompiled-keysharp-used-a-possibly-null-ahkpath-fixed) | `@` prefix under uncompiled Keysharp used a possibly-null `A_AhkPath` | Empty interpreter path is guarded: error is logged and shown instead of launching an empty command |
| [10](#10-undo-did-not-cover-profile-settings-fixed) | Undo did not cover profile settings | Covered by the same snapshot redesign as #2 |
| [11](#11-phantom-empty-profiles-from-a-stale-activeprofile-fixed) | Phantom empty profiles from a stale `ActiveProfile` | Stale active profile is kept for the session but marked phantom; empty phantoms are never written back on save |
| [12](#12-config-problems-are-not-reported-when-started-hidden-fixed) | Config problems were not reported when started hidden | When the report dialog cannot be shown, a tray tip with the rejected-line count is raised; detail stays in `error.log` |
| [13](#13-macro-outputs-on-hotstringpixel-triggered-bindings-did-not-replay-fixed) | `macro:` outputs on hotstring/pixel-triggered bindings did not replay | The command dispatcher routes `macro:` payloads through the key path |

### 1. Editing a pixel binding destroys its trigger (FIXED)

Previously the editor created the PX/PY/PC/PM fields with constant defaults
and never prefilled them when editing an existing pixel binding, so saving an
edit rewrote the trigger to `px:0,0,FFFFFF,to`. The field values are now
restored from the binding before the dialog shows.

### 2. Undo did not cover import fully (FIXED)

Previously undo snapshotted only the active profile's bindings and macros
(and dropped `Icp`/`SendMode`), so a multi-profile import was only partially
restorable. The snapshot now deep-copies every profile's bindings, macros and
settings; undo restores all of it and re-registers the hotkeys.

### 3. `zxcmc.ahk` could not run on plain AutoHotkey v2.0 (FIXED)

The layout used Keysharp's container-relative `xc`/`yc` options, which AHK
v2.0 rejects. Both scripts now build tab options through `XC(offset)` /
`YC(offset)` helpers: on Keysharp they emit the original `xc+N` / `yc+N`
strings (identical behavior); on plain AutoHotkey v2.0 they compute absolute
coordinates from the Tab control's true display-area origin
(`TCM_ADJUSTRECT`, with a conservative fallback), so the same visual layout
is produced. The probe is automatic — no user-visible setting.

### 4. Profile import bypassed the safety gate (FIXED)

The Profiles-tab import now parses everything into temporary maps first,
normalizes `hs:`/`px:` entries inside remap sections to command bindings,
reports rejected lines, and shows the same confirmation gate (Yes = merge and
activate, Cancel = no changes) before touching the live profile.

### 5. Pixel triggers ignored the window scope (FIXED)

Pixel watchers now record the binding's `[wintitle]` scope. When the scoped
window is not active the watcher does not fire and re-arms for the next
poll — the trigger stays armed instead of consuming a state edge.

### 6. "Run at startup" required an admin token unnecessarily (FIXED)

The `A_IsAdmin` check was removed; `A_Startup` already points at the per-user
Startup folder, so no elevation is needed. The Settings label and built-in
guide text were updated to match.

### 7. `@` prefix under uncompiled Keysharp used a possibly-null `A_AhkPath` (FIXED)

Interpreter launch now verifies `A_AhkPath` is non-empty; otherwise it logs
and reports the failure instead of silently launching an empty command.
(Compiled builds still intentionally disable `@` actions — there is no
interpreter to point at.)

### 10. Undo did not cover profile settings (FIXED)

See #2 — settings are part of the snapshot now.

### 11. Phantom empty profiles from a stale `ActiveProfile` (FIXED)

A saved active profile that is missing from the loaded `keybinds.cfg` still
becomes the active session profile (so references to it keep working), but it
is remembered as a phantom: empty phantom profiles are no longer written back
to the file on save.

### 12. Config problems were not reported when started hidden (FIXED)

When the load report cannot be shown because the window is hidden
(`--silent` / start-hidden), ZxCMC now raises a tray notification with the
number of rejected lines; the per-line detail remains in `error.log`.


### 13. `macro:` outputs on hotstring/pixel-triggered bindings did not replay (FIXED)

Hotstring and pixel triggers are stored as command bindings, and the command
dispatcher did not resolve `macro:Name` outputs - after a reload such
bindings ran `macro:Name` as a shell command instead of replaying the macro
(a session worked only because the editor had saved them as remaps). The
command dispatcher now routes `macro:` payloads through the key path, so
hotstring/pixel bindings reference macro-library entries reliably. Found
while building the TGM import feature (pixel-triggered TGMacro macros).

## Fixed on `master` (v0.2.0-beta follow-up)

User-reported against the v0.2.0-beta Linux build, fixed directly on
`master`.

| # | Title (fixed) | Fix, in brief |
|---|---|---|
| [14](#14-compiled-linux-executable-froze-on-startup-fixed) | Compiled Linux executable froze on startup | `InitApp` failure guard, tray-menu guard, `#Requires capability` directive removed |
| [15](#15-ks-started-with-the-ui-hidden-on-linux-fixed) | `.ks` started with the UI hidden on Linux | Off-Windows the UI always shows at startup unless `--silent`; `--show` forces it |
| [16](#16-no-animated-button-hover-feedback-on-linuxgtk-fixed) | No animated button hover feedback on Linux/GTK | The `+Background` styling in `BtnBg()` (which wipes GTK's animated hover gradients) is now Windows-only |

### 14. Compiled Linux executable froze on startup (FIXED)

The v0.2.0-beta Linux compiled binary could hang before the main window
appeared. Three contributing causes, all addressed:

- **`#Requires capability` (pre-UI):** under Keysharp this directive
  triggers a capability/polkit interaction *before* any UI exists; if it
  fails or blocks, startup dies invisibly. The directive has been removed
  (see the capability note below).
- **Swallowed GTK-callback exceptions:** on Linux/GTK an exception thrown
  during startup is caught by the event loop and vanishes, leaving the
  process alive with no window. `InitApp` now wraps the whole startup path:
  on failure the error is logged and the (empty or partial) window is
  force-shown, so a broken start is visible instead of a silent hang.
- **Tray-menu failure aborting startup:** building the tray menu is now
  guarded; if it fails the error is logged and the main window is shown
  anyway.

**Related Keysharp v0.0.0.19 caveat:** the `RequestCapabilities()` API
exists in `Keysharp.Core.dll` but is not reachable from scripts in this
release. Worse, merely *referencing* an unresolvable function name makes the
script emit a **blocking modal warning dialog at bootstrap** (unset-name
warnings surface before the UI), which by itself looks exactly like the
startup freeze above. The script therefore no longer references the API at
all; capability-related failures are caught and logged per hotkey
registration instead.

### 15. `.ks` started with the UI hidden on Linux (FIXED)

With `GuiVisible=0` saved, the Linux `.cks` assembly launched with no
window - indistinguishable from a crash unless you knew about the tray icon.
Off-Windows the UI now **always shows at startup** unless `--silent` is
passed explicitly. `--show` overrides `--silent` for one launch. On Windows
the saved `GuiVisible` setting is still honored.

### 16. No animated button hover feedback on Linux/GTK (FIXED)

Not a GTK bug in the end: ZxCMC's own `BtnBg()` helper applied a
`+Background`/CSS background to themed buttons, which on GTK3 replaces the
class's animated hover gradient with a flat color. The styling is now
applied on Windows only; Linux/macOS buttons keep the toolkit's native hover
animation.

## Fixed on `master` (v0.2.1-beta follow-up)

User-reported against the v0.2.1-beta Linux build, fixed directly on
`master`.

| # | Title (fixed) | Fix, in brief |
|---|---|---|
| [17](#17-compiled-linux-executable-still-froze-and-refused-sigterm-fixed) | Compiled Linux executable still froze and refused SIGTERM | Hotkey registration deferred past auto-exec (`RegisterDeferredHotkeys` timer), `#ErrorStdOut` for non-blocking uncaught-error reporting, non-blocking `InitApp` fallback |
| [18](#18-settings-tab-fell-apart-on-gtk-fixed) | Settings tab fell apart on GTK | Two-column relayout (fits the 600px minimum window), wrapped labels shortened to tooltips, UpDown spinners replaced by clamped number Edits |
| [19](#19-settings-controls-were-stuck-in-place-on-resize-fixed) | Settings controls were stuck in place on resize | `GuiSize` now delta-anchors the Settings control columns (and the TGM path edit) to the tab's right border |

### 17. Compiled Linux executable still froze and refused SIGTERM (FIXED)

The v0.2.0 fixes addressed init exceptions, but the real killer remained:
when a hotkey needs the global keyboard/mouse hook and Keysharp cannot
install it (the separate `keysharp-input` system component missing or
unreachable), the runtime surfaces a **modal warning dialog during
auto-exec** — before the Eto/GTK loop runs. The compiled exe drew the
window, then blocked forever inside the modal; because Keysharp installs a
SIGTERM handler that queues a graceful exit on the (blocked) main scheduler,
`pkill` was swallowed too — only `kill -9` worked.

Three-part fix:

- **Deferred registration** — all `Hotkey()` calls now run from a one-shot
  `SetTimer(RegisterDeferredHotkeys, -1)` after the main loop is live. The
  window is interactive first; if the hook warning appears it is a
  dismissible dialog, never a frozen pre-loop block. Start-as-suspended
  semantics are preserved (profile binds are skipped, app binds register).
- **`#ErrorStdOut`** — uncaught errors go to stderr instead of a modal
  dialog (critical for GUI-launched executables with no terminal).
- **Non-blocking `InitApp` fallback** — the last-resort startup-error MsgBox
  (same pre-loop blocking failure mode) was replaced with LogError + tray
  tip + status line.

Note: on a machine without `keysharp-input`, global hotkeys genuinely cannot
fire. The v0.2.2 analysis blamed a modal warning dialog for the freeze; that
turned out to be wrong - see #20 for the traced root cause and the real fix.

## Fixed on `master` (v0.2.2-beta follow-up)

User-reported again against the v0.2.2-beta Linux build (same freeze), with a
full launch-flow trace and a release-binary comparison against v0.1.0-beta.

| # | Title (fixed) | Fix, in brief |
|---|---|---|
| [20](#20-compiled-linux-executable-froze-root-cause-traced-and-fixed) | Compiled Linux executable froze (root cause traced and fixed) | `LinuxHotkeysBlocked()` probe skips global hotkey registration when the keysharp-input control socket is absent (the first `Hotkey()` call deadlocks the 0.0.0.19 Linux hook thread); startup-recovery window no longer crashes on unloaded theme/settings; startup errors now log `Extra` + `Stack` |

### 18. Settings tab fell apart on GTK (FIXED)

Three symptoms, one root cause class (fixed-geometry single column):

- **Rows below "advanced mode" missing** — the single-column stack needed
  750px+ inside the 820px tab, but `InitialWinSize` clamps the window to
  `A_ScreenHeight - 120`; on shorter screens everything after row 9 was
  clipped into nothing. The tab is now **two-column** (general settings on
  the left, UI-function keybinds on the right), capping the stack at 474px
  so the full page fits even the 600px minimum window.
- **Wrapped, cut-off labels** — "Start as suspended (unsuspend manually to
  arm triggers)" and "Advanced mode (Send modes and advanced output
  options)" exceeded the 330px label width at GTK font metrics; the second
  line was clipped by the fixed 24px height. Labels were shortened; the
  removed context moved into tooltips (Windows) and the usage guide.
- **"Just two numbers and up/down arrows"** — Keysharp UpDowns are
  standalone NumericUpDown controls that render minimally on GTK. Replaced
  with plain number Edits (identical look on both runtimes); the change
  handlers clamp out-of-range/garbage input exactly like the old UpDown
  ranges did.

### 19. Settings controls were stuck in place on resize (FIXED)

`GuiSize` already followed the lists, tab control and status strip, but the
Settings-tab buttons/edits/dropdowns kept their design x forever. They are
now delta-anchored (`GetPos` + shift) to the tab's right border on every
resize, in both runtimes; the TGM-import path edit follows too. Labels stay
left-anchored by design.

> **Superseded in v0.2.6:** the Settings-tab delta anchoring was removed
> again (see #23 follow-up in the v0.2.6-beta section) - the approach broke
> under tiling window managers and any window width other than the design
> width. The Settings tab is a single scrollable column now.

### 20. Compiled Linux executable froze (root cause traced and fixed)

**Symptom (v0.2.0-beta through v0.2.2-beta, unchanged):** the compiled Linux
executable opened the UI, then froze; it refused `pkill`/SIGTERM, and only
`kill -9` ended it. The `.cks` assembly run through the interpreter worked.
The v0.1.0-beta executable (Keysharp 0.0.0.18) also worked - the regression
arrived with the 0.0.0.19 runtime bump.

**Trace findings (instrumented 0.0.0.19 build + release binary in a sandbox
GUI rig):**

- The v0.2.2 modal-dialog theory was wrong. `#ErrorStdOut` is irrelevant
  here and deferring hotkey registration past the UI loop made no
  difference, because the failure is **inside the first `Hotkey()` call
  itself**: with the deferred timer armed, `RegisterDeferredHotkeys()` runs,
  `RegisterAppHotkeys()` reaches `Hotkey("F1", ...)` and never returns.
- On Linux, Keysharp 0.0.0.19 routes *every* global `Hotkey()`/`Hotstring()`
  through the separate `keysharp-input` system component (there is no
  non-hook hotkey path). When the component's control socket is absent
  (it ships in neither the official runtime tarball nor the .deb), that
  call **deadlocks the hook thread** (thread parked on a futex forever;
  no warning, no exception). The UI thread keeps pumping initially, the
  process looks alive, SIGTERM's graceful-exit enqueue lands on a scheduler
  that never runs it - the exact reported freeze.
- A second, independent defect surfaced in the same trace: if startup fails
  *before* theme/settings loading (e.g. the runtime's regex engine failing
  to deploy its native library), the `InitApp` recovery path itself crashed
  (`BuildMainGui` reads `App.Theme["Text"]` and settings slots that were
  never populated), leaving a silent zombie with no window.

**Fixes:**

- **`LinuxHotkeysBlocked()` probe** - before any global registration,
  `RegisterAllHotkeys()`/`RegisterAppHotkeys()` check the keysharp-input
  control socket (`$KEYSHARP_INPUT_SOCKET`, else
  `/run/keysharp-input/keysharp-input.sock`; `FileExist` sees Unix
  sockets). When it is missing, registration is skipped entirely -
  functionally equivalent, since no global hotkey can work without the
  component - with a one-time `error.log` entry and tray tip. The UI,
  profile switcher, macro builder and every non-input feature keep
  working. With the component installed, hotkeys register exactly as
  before. Windows and macOS are unaffected (no probe there; the plain
  AutoHotkey v2 mirror always reports available).
- **Recovery hardening** - the `InitApp` failure path now reloads the theme
  and settings before rebuilding the window, so the recovery UI actually
  appears instead of dying on unset slots.
- **Diagnostics** - startup failures log the error's `Extra` and `Stack`
  alongside the message, which is what turned the opaque "Regular
  expression compile error" style failures into diagnosable entries.

## Fixed on `master` (v0.2.4-beta follow-up)

User-reported against the v0.2.3-beta Linux build: the UI loads, then the
process dies; `error.log` is completely empty even though keysharp-input,
keysharp-desktop and the runtime are installed and current. SIGTERM is
handled by the (frozen) window. Compared the full launch flow, UI code and
timers against v0.1.0-beta.

| # | Title (fixed) | Fix, in brief |
|---|---|---|
| [21](#21-silent-deaths-with-an-empty-error-log-observability-overhauled) | Silent deaths with an empty `error.log` (observability overhauled) | global `OnError` crash logger, exit-reason logging, guarded timer callbacks, `ZXCMC_NO_HOOKS=1` diagnostics kill-switch |

### 21. Silent deaths with an empty `error.log` (observability overhauled)

**Root mechanism of the empty log (found, and it is ours):** the scripts run
under `#ErrorStdOut` (added in the v0.2.2 hardening pass). Any exception that
escapes our own `try`/`catch` guards is printed to the *process stderr* and
the process exits. A GUI-launched executable has no visible stderr, and our
`LogError` only ever sees exceptions we caught ourselves - so an uncaught
failure produces **exactly** the reported signature: UI up, process gone, log
empty. (Redirecting stderr from script was investigated and is not possible:
Keysharp 0.0.0.19 builtin objects such as `Clr`/`Json` are unreachable from
script code.)

**v0.1.0 comparison:** function-level diff of `zxcmc.ks`/`zxcmc.ahk` between
v0.1.0-beta and master found no runtime-level suspect in our own code - the
launch flow, `GuiSize`, window sizing and event handlers are all guarded at
least as well as in v0.1.0, which predates `#ErrorStdOut` (so on 0.0.0.18 the
same uncaught failure would have shown a visible error dialog instead of dying
silently). The regression therefore correlates with the 0.0.0.19
keysharp-input hook path that v0.1.0's runtime never used - and it may be an
exception, not a deadlock, now that the component is installed.

**Fixes (all paths now land in `~/.config/ZxCMC/error.log` / `%APPDATA%\ZxCMC\error.log`):**

- **Global `OnError` crash logger** (`LogCrash`, registered before `InitApp()`)
  - every uncaught exception is logged with message, `What`, `File`, `Line`,
    `Extra` and `Stack`, then suppressed instead of silently exiting to
    invisible stderr. (Implementation note: the handler is variadic because
    Keysharp 0.0.0.19 calls `OnError` callbacks with two arguments while
    AutoHotkey v2 passes one.)
- **Exit-reason logging** - `ExitFunc` logs `reason=` and `code=` on every
    exit path; a log that ends without an exit line, with no crash entry,
    means a native/runtime abort rather than a script exception.
- **Timer-callback audit** - `RegisterDeferredHotkeys`, `AutosaveFire` and
    `TgmSpinTick` are now fully try/catch-guarded (an uncaught throw in a
    timer after the UI is up was the most likely silent-death candidate);
    a `deferred registration done: N profile variant(s)` entry confirms the
    startup registration actually completed.
- **`ZXCMC_NO_HOOKS=1` kill-switch** - setting this environment variable
    (any platform) skips ALL global hotkey/hotstring registration with a
    one-time log entry. If the process survives with it set, the failure
    lives in the hook/hotkey path; if it still dies, the failure is
    elsewhere - this bisects the remaining unknown.

With these in place the next failure report will name its own cause instead
of presenting an empty log.
## Fixed on `master` (v0.2.5-beta follow-up)

User found the v0.2.4 freeze trigger and reported the Settings tab still
mangled on the compiled Linux executable.

| # | Title (fixed) | Fix, in brief |
|---|---|---|
| [22](#22-compiled-linux-executable-froze-on-an-invisible-polkit-prompt) | Compiled Linux executable froze on an invisible polkit prompt | `LinuxHotkeysBlocked()` now also checks for a stored input grant, a running graphical polkit agent and a controlling terminal before registering; with none of the three it skips registration with instructions instead of blocking forever |
| [23](#23-settings-tab-rendered-mangled-on-gtk-labels-invisible-edits-black) | Settings tab rendered mangled on GTK (labels invisible, edits black) | off-Windows no themed color options are passed at all - GTK ignores the window BackColor but honors Edit backgrounds, so the dark preset painted white text on the native white page and near-black edit boxes |

### 22. Compiled Linux executable froze on an invisible polkit prompt

**User finding:** launching the executable triggered the polkit permission
request as intended, but no dialog ever appeared - so the request blocked
forever and the UI froze. Launching from a terminal worked, because polkit
then asks for the password right in the CLI (Keysharp registers the
`pkttyagent` terminal fallback when a controlling terminal exists).

**Why every new binary prompts again:** keysharp-input keys its permanent
grants to the *executable identity*, and compiled executables are
user-writable - per Keysharp's docs, "changed user-writable executables
require renewed authorization". A freshly compiled release binary therefore
needs one new polkit authorization; the `.cks` assembly (run by the
installed, protected interpreter binary) keeps its grant and never prompts.

**Fix:** `LinuxHotkeysBlocked()` now allows registration only when at least
one of these holds (checked in order, all non-blocking):

1. a stored input grant exists (`keysharp-input permissions list` mentions
   `input-monitoring`/`input-control`) - no prompt will be needed;
2. a graphical polkit authentication agent is running in the session
   (`pgrep` for `polkit*agent` processes; the system `polkitd` daemon does
   not count) - the dialog will actually appear;
3. the process has a controlling terminal (stdin is a TTY) - the runtime's
   `pkttyagent` fallback will take the password in the CLI.

With none of the three, registration is skipped with a one-time `error.log`
entry and tray tip explaining both fixes: start ZxCMC once from a terminal
(the grant is then stored permanently for that executable), or run a polkit
agent in the desktop session. The probe commands are `timeout`-bounded and
best-effort - any failure counts as "no evidence" and skips registration,
which is always the safe side (skipped hotkeys can be enabled by
authorizing; a blocked UI cannot).

### 23. Settings tab rendered mangled on GTK (labels invisible, edits black)

**Reproduced in a GUI rig:** the window rendered with a WHITE page (the GTK
backend ignores `Gui.BackColor`) while the dark theme preset was still
applied to individual controls - which GTK *does* honor for Edit fields.
Result: white label text on the white page (every label invisible), and
near-black edit boxes (`#3A3A3A`) with light text. The user perceives this
as "settings missing their buttons/edit fields, new settings missing their
toggles and hotkey fields, the hotkey toggles in a separate column" - only
the native GTK buttons (with their own text color) and the Clear buttons
stayed visible.

**Fix (same rule `BtnBg()`/`FaceBg()` already follow):** off-Windows no
themed color options are passed at all. New `EditColors()`, `SetWinBg()` and
`TextColorOpt()` helpers return the themed options on Windows and nothing on
GTK; `SetUIThemeFont` strips the font color, `TransOpt()` no longer emits
`+BackgroundTrans` (which made GTK Text labels vanish entirely), and
`ApplyTheme()` is Windows-only. GTK then renders its native light controls
with native text colors - always readable, no half-applied dark theme.

## Fixed on `master` (v0.2.6-beta follow-up)

User re-tested the v0.2.5 binary from a terminal: the CLI echoed
`-c: line 1: unexpected EOF while looking for matching '` errors from our
own probe commands, the polkit terminal fallback still never fired
(hotkey-blocking case 3), and the Settings tab was still mangled exactly as
in #23.

| # | Title (fixed) | Fix, in brief |
|---|---|---|
| [22](#22-compiled-linux-executable-froze-on-an-invisible-polkit-prompt) (follow-up) | Probes produced shell noise and the terminal case never fired | `RunCapture` writes the probe to a temp script and runs `/bin/sh "<script>"` (no quoting round-trips); `HasControllingTerminal` reads `/proc/self/stat` `tty_nr` directly instead of `test -t 0` in a child |
| [23](#23-settings-tab-rendered-mangled-on-gtk-labels-invisible-edits-black) (follow-up) | Settings controls disappeared on every non-design window width | `AnchorSettingsControls` removed; Settings tab rebuilt as one scrollable column (`AutoScroll` on the Keysharp side) |

### 22 follow-up: probe shell noise (`-c: unexpected EOF`) and dead terminal case

**Root cause (verified against Keysharp 0.0.0.19 source):** `Run` splits the
target at the first space - double quotes delimit the executable path, but
everything after it is passed to .NET's Unix argument tokenizer, which
honors **double quotes only, never single quotes**. The polkit probes ran
`/bin/sh -c 'timeout 5 keysharp-input ...'`, which arrived at `sh` as the
argument list `["-c", "'timeout", "5", ...]` - `sh` parsed the fragment
`'timeout` (unterminated quote -> the reported EOF error) and took the next
word as `$0`, producing the odd `5:` / `3:` / `-t:` prefixes in the CLI
output.

**Fix:** `RunCapture` no longer round-trips the command through the `Run`
tokenizer. It writes the command into a temp script file (one line, with
output redirection into a temp capture file) and runs `/bin/sh "<script>"`.
The probe stderr noise is gone, and captured output no longer depends on
the shell's interpretation of mis-quoted fragments.

**Terminal case fix:** the old `test -t 0 && echo tty` probe had the same
quoting defect and, worse, tested the *child's* stdin, not the running
process's terminal. `HasControllingTerminal` now parses
`/proc/self/stat`: after the closing parenthesis of the comm field the
fifth remaining field is `tty_nr` - zero means no controlling terminal.
No child process, no shell, no stdin dependency.

### 23 follow-up: Settings tab rebuilt as one scrollable column

**Root cause of the recurring mangling:** the v0.2.2 right-border anchoring
computed `dx := tabW - 726` and shifted all 22 anchored controls by it.
Whenever the real window width differed from the 900 px design width -
tiling window managers (Hyprland et al.), maximized starts, HiDPI-reported
sizes - the delta grew far beyond the tab's width and pushed the buttons,
edit fields, dropdowns and toggles to coordinates outside the visible tab,
leaving only the un-anchored labels. That matches every report since v0.2.2,
including #23's original one.

**Fix:** `AnchorSettingsControls` and the `GuiSize` delta block were removed
entirely. The Settings tab is now a single column (labels `x10 w195`,
controls from `x210`; the UI-keybind rows follow the same geometry), and the
Gui is created with the `AutoScroll` option (Keysharp side), which on the
GTK backend wraps the form content in an Eto `Scrollable` - the tab content
scrolls, so element overflow can no longer make controls vanish. Plain
AutoHotkey v2 has no `AutoScroll`, so the `.ahk` mirror gets the same
single-column layout without the scroll wrapper.

## Fixed on `master` (v0.2.7-beta follow-up)

User re-tested the v0.2.6 binary: the Settings tab rendered correctly, but
(almost) every sidebar button had vanished except Exit and Export, mouse
wheel scrolling moved the ENTIRE window instead of the tab contents, and
GUI launches froze again because the no-graphical-polkit-agent fallback was
never hit (terminal launches now show the CLI password prompt correctly).

### 24 (new): polkit agent probe always matched itself

`PolkitAgentRunning()` ran `timeout 3 pgrep -af 'polkit.*agent|agent.*polkit'`.
`pgrep -f` matches FULL command lines - and the `timeout` wrapper process's
own command line contains the literal pattern - so the probe always "found
an agent" (itself) and returned TRUE on every machine, agent or not. The
v0.2.5 guard therefore never reached its no-agent fallback, and GUI
launches without a polkit agent proceeded straight into the invisible
`pkttyagent` prompt: the freeze was back. Terminal launches kept working
because the visible CLI prompt needs no agent detection - the guard was
simply never protecting the GUI case.

**Fix:** the `timeout` wrapper is dropped (pgrep is a single /proc scan
that cannot hang), and any result line still mentioning `pgrep` or
`timeout` is filtered out as defense in depth. With no agent, no stored
grant and no terminal, the guard skips registration and logs instructions
again.

### 25 (new): `AutoScroll` scrolled the whole window and broke the sidebar

Keysharp's `AutoScroll` gui option wraps the ENTIRE form content in one
Eto `Scrollable` (there is no per-tab or per-container scrolling in
0.0.0.19). Two visible consequences: mouse-wheel scrolling moved the whole
GUI (sidebar, tab strip and all), and the sidebar's flow-stacked buttons
(`xs y+m` Section anchors) lost their layout inside the scroll container -
only the two absolutely-positioned buttons (Exit, pinned by coordinates)
survived.

**Fix:** `AutoScroll` removed. The Settings tab now uses TWO INNER
SUB-TABS - "General" and "UI function keybinds" - the same pattern the
Usage Guide already uses. The single-column stack ran ~770 px while the
tab offers only ~480 px at the 800x600 minimum window (short screens,
tiling WMs); each sub-tab page now fits that minimum (General ~474 px,
keybinds ~274 px), so nothing needs to scroll at all. `GuiSize` resizes
the inner tab control together with the outer one.

Also hardened: `HasControllingTerminal` now reads the tty_nr field after
the LAST `)` of `/proc/self/stat`'s comm field (the first `)` would break
on a comm containing a parenthesis).

## Fixed on `master` (v0.2.8-beta follow-up)

User re-tested the v0.2.7 binary: Settings and sidebar are fixed, but GUI
launches still froze (the no-agent fallback was still not hit), and the
UI-function keybind fields rejected multi-character key names (End, Tab,
Home) while a test "D" bind was never freed after clearing.

### 26 (new): grant probe matched OTHER executables' grants

`PermInputGrantExists()` matched the scope names (`input-monitoring` /
`input-control`) anywhere in `keysharp-input permissions list` output.
But the shared permission store returns the grant records of EVERY
executable of the uid - and `input-control` grants are shared with
`keysharp-desktop` (installed alongside ZxCMC). So keysharp-desktop's
grant made the guard proceed for our un-authorized binary, straight into
the invisible polkit prompt: the fallback was still unreachable even
after the v0.2.7 pgrep fix. (Verified against the keysharp-input source:
entries print `uid=`, `hash=`, `executable=`, `scopes=`,
`granted_at_utc=` - only granted entries, per uid, across executables.)

**Fix:** the store output is parsed per entry, and only a record whose
`executable=` basename matches OUR binary (`A_ScriptFullPath`) and whose
scopes include `input-monitoring` (what hotkey hooks require) counts as
an existing grant. Rig-verified against five output shapes: another
executable's grant -> false, our grant with either scope set -> true,
similarly named executables -> false, empty store -> false.

### 27 (new): UI keybind fields committed on every keystroke and never freed

Two defects in the Settings "UI function keybinds" rows:

1. **Capture:** the Edit committed on the `Change` event, i.e. on every
   keystroke. Typing a multi-character key name was impossible: "E"
   applied as the hotkey `E`, then "EN" failed validation and the
   handler RESET the field text to the stored setting - eating the "N".
   End/Tab/Home (and any name longer than one character) could never be
   entered. Fix: the field commits on **LoseFocus** (Keysharp 0.0.0.19
   supports the event on Edit); typing is free-form, and only a commit
   normalizes, conflict-checks and applies. A commit is skipped when
   the text matches the stored setting, so tabbing through fields is a
   no-op. The field now also shows the canonical normalized form after
   applying.

2. **Freeing:** `Hotkey()` creates or updates a hotkey but never removes
   one - a cleared or changed UI keybind kept its old hook alive (the
   test "D" bind kept intercepting D after Clear). Fix:
   `RegisterUiKeybinds` tracks the names registered by the previous
   pass and disables every name that is no longer configured with
   `Hotkey(name, , "Off")` - a disabled hook hotkey passes the key
   through. Applies to clear, change, profile switch, undo and load.

## Fixed on `master` (v0.2.9-beta follow-up)

| Issue | Symptom | Fix |
|---|---|---|
| [28](#28-new-environment-probes-could-not-prove-authorization-the-gate-now-queries-the-runtime-itself) | GUI-launched executables still froze when the polkit agent was registered but broken | `LinuxHotkeysBlocked()` no longer probes the environment; it queries the runtime's own authorization state with the (now reachable) `RequestCapabilities()` API and only registers hotkeys when both input scopes are granted or a real terminal prompt is possible |

### 28 (new): environment probes could not prove authorization - the gate now queries the runtime itself

Every freeze report since v0.2.0 had the same signature: a compiled,
GUI-launched executable opened the main window and then hung/died with
an (almost) empty `error.log`. The v0.2.5-v0.2.8 fixes approached the
problem with environment probes: control-socket existence
(v0.2.3/v0.2.5), grant-store scraping (v0.2.6/v0.2.8), `pgrep` for
polkit agents (v0.2.7). Each closed one blind spot and the freeze
survived - because the blocking decision does not belong to the
environment. Reading the 0.0.0.19 sources shows the exact mechanism:

- The FIRST input operation (hook setup for `Hotkey()`/`Hotstring()`,
  but equally `Send()`/`BlockInput`) calls
  `KeysharpInputManager.EnsureOperations` ->
  `LinuxPermissions.RequestPermission` with **prompt allowed**.
- `CanInteract` is true for any normal GUI launch, so the request
  escalates to interactive polkit authorization **on the calling
  thread**. If the session has a polkit agent that is registered but
  never displays its dialog (the reported failure mode), that request
  blocks for up to 125 seconds (`AuthorizationTimeoutMs`) and then
  throws - the UI-thread freeze, with `#ErrorStdOut` then erasing the
  evidence.
- Only the *desktop* authority (window functions) uses `prompt: false`
  everywhere - input is the one authority that escalates.

No environment probe can predict that decision reliably: a socket can
exist without a grant, a grant record can belong to another
executable, a registered agent may be broken, and `pgrep` matches are
meaningless. But the runtime exposes the state itself:
`Ks.RequestCapabilities()`. It is NOT a global built-in in v0.0.0.19
(bare `RequestCapabilities()` compiles to an unset variable and pops a
blocking modal - see the v0.2.2 note), but a wildcard module import
binds every `Ks` method the AHK surface does not already supply:

    #Import Ks { * }

With NO arguments `RequestCapabilities()` returns the status of every
capability **without prompting** - Check mode only. Provably
non-blocking: `KeysharpInputManager.TryConnect` connects the lease
with no scopes (never prompts) and a `prompt=false` request can never
escalate to interactive authorization (verified in the sources and by
test run - it returns instantly with no keysharp-input present).

`LinuxHotkeysBlocked()` now gates registration on that answer:

- `InputMonitoring` **and** `InputControl` granted -> register. Both
  are required: half an authorization is as fatal as none, because the
  first `Send()` escalates exactly like the startup hook setup did.
- status **Denied** (component present, no grant) AND this process owns
  a **foreground controlling terminal** with **pkttyagent available** ->
  one prompting `RequestCapabilities("InputMonitoring", "InputControl")`:
  the runtime runs its own pkttyagent flow, the password lands in the
  CLI (the case confirmed working) and the grant is stored permanently
  for this executable. The foreground + pkttyagent conditions mirror
  the runtime's `LinuxTerminalAuthentication.HasControllingTerminal`
  exactly, because when its own gate refuses to start the agent it
  STILL falls through to the interactive request - the block that must
  never be triggered.
- anything else (GUI launch without a stored grant, component missing
  or unreachable, query failure) -> global hotkey/hotstring
  registration is skipped with an `error.log` note and a tray tip; the
  app and all non-input features keep working.

Trade-off, documented deliberately: a healthy graphical polkit agent
would also work, but the runtime offers no way to distinguish it from
a registered-but-broken one - and guessing wrong is exactly the
freeze. The grant persists per executable identity, so the safe path
costs one terminal run per compiled binary.

Rig-verified: interpreter run and freshly compiled executable both
render the UI, log the skip with the precise status
(`InputMonitoring=Unsupported` in the component-less rig), exit cleanly
on SIGTERM with `exit: reason=Close code=0`.

## Fixed on `master` (v0.2.10-beta follow-up)

| Issue | Symptom | Fix |
|---|---|---|
| [29](#29-new-user-action-registration-and-playback-paths-were-unfenced) | Freezes persisted although the startup gate skipped registration | every remaining escalation path is fenced (user-action `Hotkey()`/`Hotstring()`/`Send()`, pixel-triggered macros, editor Test, macro Run), the gate result is cached (one status query per run) and the decision is always logged |

### 29 (new): user-action registration and playback paths were unfenced

The v0.2.9 gate fenced STARTUP registration only. Several paths reach
`Hotkey()` / `Hotstring()` / `Send()` from USER ACTIONS without ever
passing it - and each escalates to the same invisible polkit prompt
(the first input operation is what escalates, not the startup):

- adding / toggling / undoing a binding, imports and config applies
  call `RegHotkey` -> `EnsureVariant` / `RegisterHotstringBinding`
  (user-action `Hotkey()`/`Hotstring()` while unauthorized);
- the builder **Test run**, the macro **Run** button, the editor
  **Test** button and **pixel-triggered macros** call `Send()`
  directly - `EnsureOperations` prompts on the first input operation
  exactly like the startup hook setup did;
- the v0.2.9 gate ALSO re-ran its status query on EVERY call (two
  queries per startup against a slow or wedged keysharp-input daemon).

**Fix:**

- `LinuxHotkeysBlocked()` is now a cached front: the authorization
  query runs at most ONCE per process, and the decision is logged
  every run (`input authorization decision: global hotkey registration
  SKIPPED/ENABLED ...`), so `error.log` always states whether - and
  why - global hotkeys are on or off for a given run. If a freeze
  ever recurs, this line plus the reason above it identifies the
  state immediately.
- `EnsureVariant`, `RegisterHotstringBinding`, `RunMacroSequence`,
  `MacroRunSelected` and the editor Test send are fenced with the
  cached gate: while input is unauthorized they log and show a status
  message instead of escalating. When the gate ALLOWS registration,
  the fences are free (cached flag).

Note: pixel watchers themselves are desktop-authority operations
(`prompt: false` - they cannot escalate) and keep working; only their
macro playback that sends keys is fenced.
