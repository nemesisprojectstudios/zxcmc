; =============================================================
; ZxCMC - Key remapper utility
; AutoHotkey v2.0 - full rewrite per rev-2 design spec
; Keysharp port (zxcmc.ks): mechanical mirror of zxcmc.ahk
;   plus platform adaptations for Windows, Linux and macOS
;
; Comment convention used throughout this file:
;   ;        regular comment
;   ; *      highlighted / important
;   ; !      alert or warning
;   ; ?      query / open question / runtime-verify item
;   ; todo:  known follow-up work
;   ; //     crossed-out code (kept as a removal trace)
;
; Sections (in order):
;   1. Header / directives / entry point
;   2. class App          - all shared state (no globals anywhere)
;   3. class Keys         - KEY_LIST: single authoritative key-name list
;   4. class Consts       - verified Win32 constants
;   5. InitApp            - startup sequence
;   6. Config I/O          - theme, settings, keybinds.cfg, import/export
;   6b. Shell detection    - dynamic shell list + shell execution helpers
;   7. Hotkey engine       - normalize, register, unregister, dispatch
;   8. GUI build           - Tips helper, icons, main window
;   9. GUI events / editor - list views, dialogs, key picker
;  10. Tray / profiles / undo / macro recorder
;  11. Exit path           - single DoExit + vetoable ExitFunc
; =============================================================

; ---------- 1. Header / directives ----------
; * #SingleInstance Force: a second launch replaces the first (the
;   "Single" exit reason skips the config save - the file may have
;   been edited externally and must not be clobbered).
; * #UseHook: keyboard hook for every hotkey - stops our own Send
;   output from re-triggering our hotkeys (off-Windows the bare-name
;   registration in HkName covers the same concern).
; ! Capability note: the old `#Requires capability ...` directive was
;   REMOVED (Linux freeze report). The directive runs BEFORE any UI
;   exists; on Linux it prompts for permissions (polkit) and exits the
;   app when denied - a GUI-launched executable (no terminal, often no
;   polkit agent) froze invisibly before drawing a single window.
;   Removing it restores "try to register, log failures" semantics -
;   superseded in v0.2.9 by the deterministic RequestCapabilities gate
;   (see LinuxHotkeysBlocked).
#Requires AutoHotkey v2.0
#SingleInstance Force
#UseHook
; * #ErrorStdOut: report uncaught errors on stderr instead of modal
;   dialogs (plain AHK v2 semantics). Critical for the COMPILED
;   executable on Linux: a GUI-launched exe has no terminal, and a
;   modal error dialog raised during auto-exec (before the Eto loop
;   starts pumping timers/signals) blocks forever - the "compiled exe
;   freezes on startup, refuses SIGTERM" report. With #ErrorStdOut
;   uncaught errors go to stderr and our own InitApp guard logs and
;   recovers without blocking. Note: this does NOT suppress Keysharp
;   runtime warning dialogs (e.g. the hook-unavailable warning) - the
;   deferred hotkey registration below handles that.
#ErrorStdOut

; * v0.2.9: wildcard-import the Ks built-in module. Its members are
;   NOT global built-ins (bare RequestCapabilities() compiles to an
;   unset variable in v0.0.0.19 - verified), but a wildcard module
;   import binds every public static Ks method that the AHK surface
;   does not already supply. That makes RequestCapabilities() - the
;   runtime's own authorization API - callable from script: with NO
;   arguments it returns the status of every capability WITHOUT
;   prompting (Check mode only, provably non-blocking), which is the
;   deterministic primitive the Linux hotkey gate needed all along.
#Import Ks { * }

; // ProcessSetPriority removed (round 125): on some devices the
; // underlying .NET priority call raises a NATIVE CLR exception that
; // try/catch CANNOT intercept (Keysharp catches AHK Error objects
; // only - the user's try-wrapped call still crashed there). The
; // bump was optional anyway (flagged questionable in round 113).
SetWinDelay(-1)
SetControlDelay(-1)

; * global uncaught-error net (v0.2.4 diagnostics). #ErrorStdOut
;   sends any exception escaping our try/catch guards to the process
;   stderr and exits - invisible for a GUI-launched executable, and
;   the reason "empty error.log" used to accompany every silent
;   death. OnError catches what our own guards miss, logs it to
;   error.log and returns 1 to suppress the default stderr exit, so
;   the failure at least lands where the user can find it. Registered
;   before InitApp() so nothing can fail unobserved.
OnError(LogCrash)

; * startup entry point - everything below it is definitions
InitApp()

; =============================================================
; 2. class App - shared state (design D-01: no global statements)
; * every function reads and writes shared state through this class
;   only - neither file contains a `global` keyword
; =============================================================
class App {
    static Name := "ZxCMC"
    static Title := "ZxCMC - Crossplatform Macro Client"
    static Profiles := Map()        ; profileName -> Map(bindingId -> bindingMap)
    static ActiveProfile := "Default"
    static ActiveHotkeys := Map()   ; "key|scope" -> dispatcher fn (ONE per hotkey VARIANT)
    static VariantIcp := Map()      ; "key|scope" -> interception type the variant is registered under
    static Settings := Map()
    static Shells := []            ; detected shells: Maps {Id, Name, Path, ArgStyle, Family}
    static Seq := 0                ; registration sequence: "later binding wins" per variant
    static MacroLib := Map()       ; VIEW of the active profile's macros (see ProfileMacros)
    static ProfileMacros := Map()  ; profileName -> Map(macro name -> sequence)
    static ProfileSettings := Map() ; profileName -> Map(setting key -> value)
    static PixelWatchers := []      ; live pixel triggers: {Name, Kind, X, Y, Color, Mode,
                                    ;  Seq, Fired, Dead} (binding kind adds Id; the Fired/Dead
                                    ;  state survives list rebuilds)
    static UpHotkeys := Map()       ; key|scope -> fn for "key up" variants (release-trigger macros)
    static Hotstrings := Map()      ; binding id -> fn for hotstring-triggered bindings
    static LV_Hotstrings := 0      ; the Hotstrings tab list
    static BuilderRows := []        ; macro builder: current action rows (Maps)
    static BuilderGui := 0         ; the (single-instance) builder window
    static ActionDlgGui := 0       ; the cached action dialog
    static ActionDlgRow := 0       ; 0 = append, else 1-based row being edited
    static EditorLastTrig := ""   ; remembers a Hotstring trigger across editor Type switches
    ; // WatchFn / BuilderW / BuilderH removed - leftovers of the abandoned
    ; // builder resize timer watcher (porting-notes round 14)
    static Theme := Map()
    static UndoStack := []           ; max 10 snapshots: {Profile, Bindings, Macros}
    static IsDirty := false
    static Suspended := false   ; custom suspend: triggers not intercepted (F1/window/tray stay live)
    static HasXC := false        ; engine supports container-relative xc/yc (Keysharp); plain AutoHotkey v2 does not
    static TabOrigins := Map()   ; tab name -> [displayAreaX, displayAreaY] in client coords (plain AHK v2 only)
    static CurTab := ""          ; which tab container the next XC()/YC() call resolves against
    static PhantomProfiles := Map() ; profiles restored from the INI but absent from the cfg (never persisted while empty)
    static TgmBusy := false         ; TGM import reentrancy guard
    static TgmRows := []            ; last TGM import translation rows
    static TgmParsed := 0           ; last TGM parse result
    static TgmBriefTxt := ""        ; last TGM import briefing text
    static TgmFile := ""            ; last TGM project file path
    static TgmSpin := 0             ; TGM spinner frame index
    static TgmDone := 0             ; TGM spinner progress
    static TgmTotal := 0
    static TgmSpinLbl := 0          ; TGM spinner label control
    static TgmResGui := 0           ; TGM results window
    static TgmResLV := 0
    static TgmResDetail := 0
    static ProfilePop := 0          ; the profile-switcher popup Gui (UI-keybind feature)
    ; // ExitConfirmed removed - written in ExitFunc but never read
    static CTab := 1
    static MainGui := 0
    static LV_Cmd := 0
    static LV_Key := 0
    static LV_Macros := 0
    static Ui := Map()               ; named GUI controls
    static LogFile := ""
    static ConfigFile := ""
    static ThemeFile := ""
    static IniFile := ""
    static StartupLnk := ""
    static ValidKeys := Map()        ; UPPER(name) -> canonical name
    static PickerCats := Map()       ; picker category -> array of key names (from KEY_LIST)
    static Filter_Cmd := ""
    static Filter_Key := ""
    static Icons := 0                ; imagelist id; 0 = icons unavailable
}

; =============================================================
; 3. class Keys - KEY_LIST: single list of ALL valid multi-char
;    key names (canonical AHK spellings). Split at startup into
;    App.ValidKeys; reused by the editor key picker and by the
;    macro-recorder EndKeys. Single-char keys (A-Z, 0-9) are
;    validated by regex and generated for the picker.
; =============================================================
class Keys {
    static List := "Escape,Tab,Enter,Space,Backspace,Delete,Insert,PgUp,PgDn,Home,End,Up,Down,Left,Right,F1,F2,F3,F4,F5,F6,F7,F8,F9,F10,F11,F12,F13,F14,F15,F16,F17,F18,F19,F20,F21,F22,F23,F24,Numpad0,Numpad1,Numpad2,Numpad3,Numpad4,Numpad5,Numpad6,Numpad7,Numpad8,Numpad9,NumpadEnter,NumpadAdd,NumpadSub,NumpadMult,NumpadDiv,NumpadDot,NumpadIns,NumpadDel,NumpadClear,NumpadUp,NumpadDown,NumpadLeft,NumpadRight,NumpadHome,NumpadEnd,NumpadPgUp,NumpadPgDn,LButton,RButton,MButton,XButton1,XButton2,AppsKey,PrintScreen,Pause,ScrollLock,CapsLock,Media_Play_Pause,Media_Stop,Media_Next,Media_Prev,Volume_Mute,Volume_Up,Volume_Down,Browser_Back,Browser_Forward,Browser_Refresh,Browser_Stop,Browser_Search,Browser_Favorites,Browser_Home"
}

; =============================================================
; 4. class Consts - verified Win32 constants (facts file section 1)
;    LVM_FIRST = 0x1000; SETBKCOLOR = +1, SETTEXTCOLOR = +36,
;    SETTEXTBKCOLOR = +38. The old code's 0x30B/0x30C values were
;    wrong (text colors were never applied).
; =============================================================
class Consts {
    static LVM_SETBKCOLOR := 0x1001
    static LVM_SETTEXTCOLOR := 0x1024
    static LVM_SETTEXTBKCOLOR := 0x1026
    ; Main window CLIENT size (Gui.Show w/h = client area on every
    ; platform). The window is fixed-size borderless, so every Show()
    ; passes this explicitly; toolkit auto-sizing (which differs
    ; between AutoHotkey and Keysharp/WinForms/GTK) is never used.
    ; Derived from the BuildMainGui layout constants (D-06):
    ;   WinW = contentX(160) + contentW(726) + marginX(14)         = 900
    ;   WinH = contentY(10) + tabH(820) + 6 + status h24 + marginY(12) = 872
    ; BuildMainGui verifies these against its own constants at build time.
    static WinW := 900
    static WinH := 872
}

; =============================================================
; 5. InitApp - startup sequence (design section 12)
; =============================================================

; * Startup failure guard. Keysharp dispatches the startup path
;   through the GUI event loop; an exception raised in that callback
;   is swallowed by the runtime, which used to leave a fully hidden,
;   "frozen" process with no window and no log entry (Linux user
;   report). Everything init does now runs inside this guard:
;   failures are logged, the window is force-shown so the user can
;   see the client and save their config. The last-resort MsgBox was
;   removed: in the compiled executable a modal dialog raised during
;   auto-exec (before the Application loop starts) blocks forever
;   with no window drawn - the same failure mode as the hook warning
;   (see #ErrorStdOut above). A logged error plus a tray/status note
;   is the non-blocking fallback.
InitApp() {
    try {
        InitAppInner()
        return
    } catch as Err {
        emsg := "Startup failed: " Err.Message
        try LogError(emsg)
        ; ! Extra/Stack turn generic failures (e.g. Keysharp's "Regular
        ;   expression compile error", whose real cause is the wrapped
        ;   native/CLR exception) into diagnosable log entries.
        try if (Err.Extra != "")
            LogError("  extra: " Err.Extra)
        try if (Err.Stack != "")
            LogError("  at: " Err.Stack)
        App.Settings["GuiVisible"] := 1
        shown := false
        try {
            ; * the failure may have struck before theme/settings/config
            ;   loading finished (e.g. a regex-engine failure in the
            ;   ValidKeys loop, which runs first) - BuildMainGui reads
            ;   App.Theme["Text"] and App.Settings values directly and
            ;   would throw "Item has no value" on the unset slots,
            ;   killing the recovery window itself. Reload what is
            ;   reloadable before building; both are safe re-runs.
            try LoadTheme()
            try LoadSettings()
            if !IsObject(App.MainGui)
                BuildMainGui()
            App.MainGui.Show(InitialWinSize())
            shown := true
        } catch as Err2 {
            try LogError("startup recovery Show failed: " Err2.Message "  extra: " Err2.Extra)
            try if (Err2.Stack != "")
                LogError("  at: " Err2.Stack)
        }
        if !shown {
            ; ! non-blocking fallback only: a MsgBox here would hang the
            ;   compiled exe (modal during pre-loop auto-exec). LogError
            ;   already captured emsg; make the failure visible without
            ;   blocking.
            try TrayTip(emsg, App.Name, "Icon!")
            try SetStatus("Startup failed - see error.log")
        }
    }
}

InitAppInner() {
    ; --- paths (JoinPath, design D-04) ---
    App.ConfigFile := JoinPath(A_ScriptDir, "keybinds.cfg")
    App.ThemeFile := JoinPath(A_ScriptDir, "theme.cfg")
    App.IniFile := JoinPath(A_ScriptDir, "zxcmcsettings.ini")
    App.StartupLnk := JoinPath(A_Startup, App.Name ".lnk")
    logDir := JoinPath(A_AppData, "ZxCMC")
    App.LogFile := JoinPath(logDir, "error.log")

    ; sweep leftover @-prefix temp scripts from previous runs
    ; (security review F4; our own file does not exist yet)
    try FileDelete(JoinPath(A_Temp, "ZxCMC_expr_*.ahk"))
    ; ...and leftover bash syntax-check temp files (section 6b)
    try FileDelete(JoinPath(A_Temp, "ZxCMC_syntax_*.sh"))

    ; --- ValidKeys + picker categories from the single KEY_LIST (D-03) ---
    for , name in StrSplit(Keys.List, ",") {
        App.ValidKeys[StrUpper(name)] := name
        cat := KeyCategory(name)
        if (cat != "") {
            if !App.PickerCats.Has(cat)
                App.PickerCats[cat] := []
            App.PickerCats[cat].Push(name)
        }
    }

    ; --- shell detection, theme, settings, --silent flag ---
    DetectShells()   ; populates App.Shells before LoadSettings reconciles ShellCmd
    LoadTheme()
    LoadSettings()
    isSilent := false
    showArg := false
    for , arg in A_Args {
        if (arg = "--silent") {
            isSilent := true
        } else if (arg = "--show") {
            showArg := true   ; explicit visibility request wins over --silent
        }
    }
    if (isSilent && !showArg)
        App.Settings["GuiVisible"] := 0
    ; * Linux/macOS: a persisted GuiVisible=0 start ("hide the UI")
    ;   was reported as "the crossplatform version starts hidden" and
    ;   was indistinguishable from the frozen-startup bug - a process
    ;   with no window, findable only via the tray. Off-Windows the UI
    ;   now ALWAYS shows at startup unless --silent is passed (--show
    ;   forces it even then). Windows keeps the persisted behavior.
    if (!IsWindowsOS() && !isSilent)
        App.Settings["GuiVisible"] := 1

    ; --- config, GUI, theme, icons, tooltips ---
    report := []
    ; * register := false: profile hotkeys are NOT registered here.
    ;   Every Hotkey() call on Linux may surface a runtime warning
    ;   dialog when the global hook cannot install (keysharp-input
    ;   missing/unreachable - Keysharp 0.0.0.19
    ;   WarnIfRegisteredHotkeysHotstringsHooksUnavailable). A modal
    ;   dialog raised DURING auto-exec blocks before the Eto loop
    ;   runs: the compiled exe looks frozen and SIGTERM is swallowed
    ;   by the runtime's graceful-exit handler. All registration is
    ;   deferred to RegisterDeferredHotkeys (timer) which runs after
    ;   Application.Run, when the window is up and any warning is
    ;   dismissible.
    LoadConfig(App.ConfigFile, &report, false)
    ; ! hand-edited cfg damage is reported at launch too - but never
    ;   as a modal dialog when the window is hidden (it would block
    ;   invisibly): unseen loads get a tray notification instead
    if (App.Settings["GuiVisible"])
        ShowCfgReport(report)
    else if (report.Length > 0)
        TrayTip(report.Length " config line(s) were rejected - see error.log", App.Name, "Icon!")
    ; * start-as-suspended: seed the flag BEFORE the GUI build so the
    ;   Suspend button shows the right caption; F1/tray stay live
    ;   (RegisterAppHotkeys runs after this)
    App.Suspended := App.Settings["StartSuspended"] ? true : false
    if (App.Suspended) {
        UnregisterAllHotkeys()
        App.PixelWatchers := []
    }
    ; * advanced: apply the restored profile's default Send mode
    ApplyDefaultSendMode()
    BuildMainGui()
    ApplyTheme()
    InitRowIcons()
    RefreshGuiData()

    ; --- show EARLY: tooltips/tray/hotkeys attach afterwards (user
    ;     report: the window did not always appear promptly) ---
    if (App.Settings["GuiVisible"])
        App.MainGui.Show(InitialWinSize())
    InstallTips()

    ; --- tray, app hotkeys, exit hook ---
    ; ! Tray creation is wrapped: a tray failure (e.g. a minimal Linux
    ;   session without a StatusNotifier/systray host) used to abort
    ;   startup AFTER the window was built. Force-showing the window
    ;   here keeps the app controllable when the tray is unusable.
    try BuildTrayMenu()
    catch as Err {
        LogError("tray menu failed: " Err.Message)
        App.Settings["GuiVisible"] := 1
        try App.MainGui.Show(InitialWinSize())
    }
    ; * deferred hotkey registration - see the register := false note
    ;   above: Hotkey() during auto-exec can raise a blocking modal
    ;   warning dialog in the compiled exe. A -1 timer fires once,
    ;   after the main loop is live.
    SetTimer(RegisterDeferredHotkeys, -1)
    OnExit(ExitFunc, 1)
}

; * one-shot post-loop registration: profile binds first (mirrors the
;   old LoadConfig(register) placement), app binds last; start-as-
;   suspended skips the profile binds exactly like the old
;   UnregisterAllHotkeys() sweep did.
RegisterDeferredHotkeys() {
    ; * fully guarded (v0.2.4): an uncaught exception here fires inside
    ;   a timer after the UI is up - the exact "UI loads, then dies
    ;   with an empty log" signature before OnError existed.
    try {
        n := 0
        if (!App.Suspended) {
            RegisterAllHotkeys()
            n := App.ActiveHotkeys.Count
        }
        RegisterAppHotkeys()
        nUi := 0
        try nUi := App.ActiveHotkeys.Count - n
        LogError("deferred registration done: " n " profile variant(s)" (nUi > 0 ? " + " nUi " ui" : "") (App.Suspended ? " (start suspended: profile binds down)" : ""))
    } catch as Err {
        LogError("deferred hotkey registration failed: " Err.Message)
        try if (Err.Extra != "")
            LogError("  extra: " Err.Extra)
        try if (Err.Stack != "")
            LogError("  at: " Err.Stack)
    }
}

; =============================================================
; 6. Config I/O
; =============================================================

; --- Small shared helpers ---

; Join path parts with "\" (design D-04).
JoinPath(parts*) {
    ; Keysharp: A_DirSeparator is "\" on Windows and "/" elsewhere
    ; (Full on every platform per the capabilities matrix). AHK v2.0
    ; has no A_DirSeparator, so zxcmc.ahk keeps "\" - documented
    ; divergence (final review F1: the fixed "\" silently broke
    ; every path off-Windows; proof: a file literally named
    ; dist\zxcmcsettings.ini produced by a real run).
    sep := InStr(A_Temp, "/") ? "/" : "\"   ; A_Temp starts with "/" on Unix
    ; ! A_DirSeparator is Full per the current docs, but the installed
    ;   Keysharp build lacks it: reading it yields null, and (null != "")
    ;   is TRUE in Keysharp - a simple emptiness check happily
    ;   overwrote the heuristic WITH null (that is exactly how the
    ;   UnsetError survived the first fix). Only a literal separator
    ;   value may override the heuristic.
    try if (A_DirSeparator = "/" || A_DirSeparator = "\")
        sep := A_DirSeparator
    result := ""
    for , part in parts {
        if (part = "")
            continue
        if (result = "")
            result := part
        else if (SubStr(result, -1) = sep)
            result := result part
        else
            result := result sep part
    }
    return result
}

; Timestamped line appended to %APPDATA%\ZxCMC\error.log.
; ! Must never throw (design D-08): logging is the last line of
;   defense - a throw here would kill the handler being logged.
; Parent dir is created lazily; entries are capped at 2000 chars so a
; huge imported config cannot balloon the log (security review F8).
LogError(msg) {
    try {
        if (StrLen(msg) > 2000)
            msg := SubStr(msg, 1, 2000) "..."
        logDir := JoinPath(A_AppData, "ZxCMC")
        if !DirExist(logDir)
            DirCreate(logDir)
        logFile := (App.LogFile != "") ? App.LogFile : JoinPath(logDir, "error.log")
        FileAppend(A_Now " [" A_ScriptName "] " msg "`r`n", logFile, "UTF-8-RAW")
    } catch as Err {
        return   ; logging must never crash the script - swallow
    }
}

; --- global uncaught-error handler (see the OnError note above) ---
; * err is the thrown Error object. Returning 1 suppresses the
;   default #ErrorStdOut behavior (stderr print + exit); the failure
;   is preserved in error.log instead. Every accessor is try-wrapped:
;   a crash INSIDE the crash logger would be unobservable.
LogCrash(err, *) {   ; * variadic: Keysharp 0.0.0.19 calls OnError handlers with 2 args (AHK v2 with 1)
    msg := "uncaught: " err.Message
    try msg .= "  what: " err.What
    try msg .= "  file: " err.File
    try msg .= "  line: " err.Line
    LogError(msg)
    try if (err.Extra != "")
        LogError("  extra: " err.Extra)
    try if (err.Stack != "")
        LogError("  at: " err.Stack)
    return 1
}

Notify(msg, *) {
    ; TrayTip replacement (see SetStatus comment); extra args from the
    ; old call sites (title, options) are accepted and ignored.
#if WINDOWS
    try TrayTip(msg, App.Name, "Iconi")
#else
    SetStatus(msg)
#endif
}

; Transient feedback on the bottom status strip; auto-clears
; after 4 s through ONE managed timer.
; * the -4000 one-shot timer is re-armed per message, never stacked
; ! TrayTip on non-Windows builds the notification GVariant from a
;   NULL string on this build (GLib-CRITICAL spam) - notifications
;   stay status-strip-only there (user-approved trade).
SetStatus(msg) {
    if !App.Ui.Has("Status")
        return
    try {
        App.Ui["Status"].Text := msg
        if (msg != "")
            SetTimer(ClearStatus, -4000)
    } catch as Err {
        LogError("status: " Err.Message)
    }
}

ClearStatus(*) {
    if !App.Ui.Has("Status")
        return
    try App.Ui["Status"].Text := ""
    catch as Err {
        return   ; never crash for status cleanup
    }
}

; Mark bindings as changed (BUG-08). Set by every mutation,
; cleared by a successful SaveConfig of the main config file.
; * Autosave: a debounced -500 timer fires a SILENT save - changes
;   persist without any status-strip feedback.
SetDirty() {
    App.IsDirty := true
    if (App.Settings["Autosave"])
        SetTimer(AutosaveFire, -500)
}

; Silent debounced autosave (armed by SetDirty when Autosave is on).
; * timer callback: an uncaught throw here would kill the process
;   silently after the UI is up (v0.2.4 audit) - guard and log.
AutosaveFire() {
    try {
        if (App.Settings["Autosave"] && App.IsDirty)
            SaveConfig(App.ConfigFile, true)
    } catch as Err {
        LogError("autosave failed: " Err.Message)
    }
}

; Total number of bindings across all profiles.
CountAllBindings() {
    n := 0
    for , profile in App.Profiles
        n += profile.Count
    return n
}

; ! Never-throw integer parse for values that may come from config
;   files, INI files or UI controls: returns `def` when the value is
;   blank or non-numeric ("abcd"), otherwise the integer (decimal
;   text like "250.0" truncates; "-13" parses - callers clamp).
SafeInt(v, def) {
    try {
        if IsInteger(v)
            return Integer(v)
        v := Trim("" v)
        if RegExMatch(v, "^-?\d+([.,]\d+)?$")
            return Integer(RegExReplace(v, "[.,]\d+$", ""))
    } catch as Err {
        ; a sanitizer must never throw
    }
    return def
}

; --- theme.cfg (feature 8; read with FileRead, D-05) ---

LoadTheme() {
    ; "Hint" is the dimmed empty-state text color, preset per theme to
    ; pass WCAG AA on its Background (a11y review P1-2: the old fixed
    ; 808080 scored 4.22:1 on dark and 3.56:1 on light - both fail).
    dark := Map("Background", "1E1E1E", "Control", "3A3A3A", "Text", "FFFFFF", "Hint", "9E9E9E", "Transparency", "255")
    light := Map("Background", "F3F3F3", "Control", "EDEDED", "Text", "1A1A1A", "Hint", "595959", "Transparency", "255")
    theme := dark
    auto := 0
    fileVals := Map()
    if FileExist(App.ThemeFile) {
        try {
            text := FileRead(App.ThemeFile, "UTF-8")
            for , raw in StrSplit(text, "`n", "`r") {
                line := Trim(raw)
                if (line = "" || SubStr(line, 1, 1) = ";")
                    continue
                pos := InStr(line, "=")
                if (pos = 0)
                    continue
                key := Trim(SubStr(line, 1, pos - 1))
                val := Trim(SubStr(line, pos + 1))
                if (key = "Auto") {
                    auto := (val = "1") ? 1 : 0
                } else if (key = "Background" || key = "Control" || key = "Text" || key = "Hint" || key = "Transparency") {
                    fileVals[key] := val
                }
            }
        } catch as Err {
            LogError("theme read failed: " Err.Message)
        }
    }
    if (auto) {
#if WINDOWS
        useLight := 0
        try {
            ; * dynamic-name call: Func() is a TYPE in v2 (Func("Name")
            ;   was v1 syntax - user report); %name%() is the v2 form
            ;   for calling a function by string, and it still keeps
            ;   the literal away from the parser's unassigned-local
            ;   analysis (round 119). An engine without RegRead falls
            ;   back to the dark preset (the call throws -> caught).
            funcName := "RegRead"
            useLight := %funcName%("HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 0)
        } catch as Err {
            useLight := 0
        }
        theme := useLight ? light : dark
#else
        theme := dark   ; Keysharp: RegRead() is unsupported off-Windows - dark preset
#endif
    }
    ; explicit keys in the file override the preset individually -
    ; but only when they are VALID, so a hand-corrupted theme.cfg can
    ; never abort GUI construction downstream (review finding 6).
    for key, val in fileVals {
        if (key = "Transparency") {
            ; ! 0 = a fully transparent (invisible, unrecoverable)
            ;   window - clamp at 16 so a hand-set 0 stays faint but usable
            if val is Integer && (val >= 16 && val <= 255)
                theme[key] := val
            else
                LogError("theme: invalid Transparency '" val "' (16..255) - using preset")
        } else {
            if RegExMatch(val, "^[0-9A-Fa-f]{6}$")
                theme[key] := val
            else
                LogError("theme: invalid " key " '" val "' - using preset")
        }
    }
    App.Theme := theme
}

; Restyle both ListViews with the verified LVM constants (D-02)
; and keep the existing BGR byte-swap math (theme hex is RRGGBB,
; COLORREF is 0x00BBGGRR).
StyleListView(LV) {
    if !IsObject(LV)
        return
    try {
        LV.Opt("+Background" App.Theme["Background"])
#if WINDOWS
        ; Keysharp: Win32 LVM coloring is Windows-only (GTK ListViews
        ; have no equivalent); the BGR byte-swap math feeds only these
        ; guarded messages, so it is compiled out off-Windows too.
        bg := Integer("0x" App.Theme["Background"])
        txt := Integer("0x" App.Theme["Text"])
        bgBgr := (bg & 0xFF) << 16 | (bg & 0xFF00) | (bg & 0xFF0000) >> 16
        txtBgr := (txt & 0xFF) << 16 | (txt & 0xFF00) | (txt & 0xFF0000) >> 16
        SendMessage(Consts.LVM_SETBKCOLOR, 0, bgBgr, LV.Hwnd)
        SendMessage(Consts.LVM_SETTEXTCOLOR, 0, txtBgr, LV.Hwnd)
        SendMessage(Consts.LVM_SETTEXTBKCOLOR, 0, bgBgr, LV.Hwnd)
#endif
    } catch as Err {
        LogError("listview style failed: " Err.Message)
    }
}

ApplyTheme() {
    if !IsObject(App.MainGui)
        return
#if WINDOWS
    ; * the window background: the docs accept the bare 6-digit hex
    ;   form, but a Keysharp-Windows run stayed WHITE with the dark
    ;   preset and Auto=0 (user report) - either the string form was
    ;   silently rejected or the assignment was lost. The property
    ;   documents that it READS BACK AS "" while the DEFAULT color is
    ;   in effect - use that as the detector and walk the alternate
    ;   documented forms (bare hex -> 0x hex -> integer).
    try {
        wantHex := StrUpper(App.Theme["Background"])
        forms := [App.Theme["Background"], "0x" App.Theme["Background"], Integer("0x" App.Theme["Background"])]
        okBack := false
        for , f in forms {
            App.MainGui.BackColor := f
            cur := App.MainGui.BackColor
            if (cur != "" && InStr(StrUpper(cur), wantHex)) {
                okBack := true
                break
            }
        }
        if !okBack
            LogError("theme: BackColor rejected every documented form - background stays the backend default")
    } catch as Err {
        LogError("theme apply failed: " Err.Message)
    }
    ; * transparency only when it actually does something: 255 = fully
    ;   opaque = the engine default; skipping the call removes a whole
    ;   class of backend-specific layered-window quirks (the call was
    ;   in the same try block as BackColor - a throw here used to
    ;   mask the theme state).
    try {
        tr := Integer(App.Theme["Transparency"])
        if (tr >= 0 && tr < 255)
            WinSetTransparent(tr, App.MainGui)
    } catch as ErrT {
        LogError("transparency: " ErrT.Message)
    }
#endif
    ; * off-Windows nothing is applied at all: the GTK backend ignores
    ;   Gui.BackColor (the page renders native white), and the dark
    ;   preset's control colors on that white page are what mangled
    ;   the Settings tab (user report). Native look, native colors,
    ;   always readable - same rule as BtnBg()/FaceBg().
    StyleListView(App.LV_Cmd)
    StyleListView(App.LV_Key)
}

; --- zxcmcsettings.ini (BUG-06: UTF-16 with BOM is the only
;     Unicode encoding IniRead/IniWrite support; facts section 9) ---

; Returns "UTF-16" (FF FE / FE FF), "UTF-8BOM" (EF BB BF),
; "CP0" (no BOM) or "" on I/O problem (facts section 10c).
DetectFileBOM(file) {
    try {
        f := FileOpen(file, "r")
        if !IsObject(f)
            return ""
        buf := Buffer(2, 0)
        n := f.RawRead(buf, 2)   ; returns the number of bytes read
        f.Close()
        if (n < 2)
            return "CP0"
        b := NumGet(buf, 0, "UShort")
        if (b = 0xFEFF || b = 0xFFFE)   ; FF FE (LE) or FE FF (BE)
            return "UTF-16"
        if (b = 0xBBEF)                   ; EF BB (BF) = UTF-8 BOM
            return "UTF-8BOM"
        return "CP0"
    } catch as Err {
        return ""
    }
}

; One-time settings-INI normalization: rewrite as UTF-16 with
; BOM unless the file already is UTF-16. Never converts TO UTF-8.
EnsureIniUtf16(file) {
    ; ! .ks divergence (final review F4): Keysharp's IniRead/IniWrite are
    ;   .NET-based and write plain BOM-less text (proven by the
    ;   dist\zxcmcsettings.ini artifact a real run produced), so the
    ;   normalization target here is BOM-less UTF-8 ("UTF-8-RAW") -
    ;   NOT the Win32-style UTF-16 that zxcmc.ahk targets. Either
    ;   suite reads the other's output for the ASCII values we store.
    if !FileExist(file)
        return true
    bom := DetectFileBOM(file)
    if (bom = "CP0")
        return true   ; already BOM-less - Keysharp-native or plain ASCII
    text := ""
    try {
        text := (bom = "UTF-16") ? FileRead(file, "UTF-16") : FileRead(file, "UTF-8")
        FileDelete(file)
        FileAppend(text, file, "UTF-8-RAW")   ; no BOM, Keysharp-native
        return true
    } catch as Err {
        LogError("INI migration failed: " Err.Message)
        try {
            ; best-effort restore so settings are not lost
            if (text != "" && !FileExist(file))
                FileAppend(text, file, "UTF-8-RAW")
        } catch as Err2 {
            LogError("INI restore failed: " Err2.Message)
        }
        return false
    }
}

; IniRead with an explicit default (facts section 9: a default-less
; read throws OSError on a missing key), integer-parsed and clamped.
ReadIniInt(key, def, minV, maxV) {
    try {
        v := Integer(Trim(IniRead(App.IniFile, "SETTINGS", key, def)))
        if (v < minV)
            return minV
        if (v > maxV)
            return maxV
        return v
    } catch as Err {
        LogError("ini read '" key "': " Err.Message)
        return def
    }
}

ReadIniStr(key, def) {
    try {
        return IniRead(App.IniFile, "SETTINGS", key, def)
    } catch as Err {
        LogError("ini read '" key "': " Err.Message)
        return def
    }
}

LoadSettings() {
    s := Map()
    s["DoRepeatOutputs"] := 0
    s["RepeatBuffer"] := 0
    s["RepeatDelay"] := 0
    s["ActiveProfile"] := "Default"
    s["ShellCmd"] := "cmd"
    s["ShellHidden"] := 1
    s["WarnedDefaultOverride"] := 0
    s["GuiVisible"] := 1
    s["StartSuspended"] := 0
    s["Autosave"] := 0
    s["AdvancedMode"] := 0
    s["UiKeySuspend"] := ""
    s["UiKeyHideShow"] := ""
    s["UiKeyRecord"] := ""
    s["UiKeyProfiles"] := ""
    s["UiKeyExit"] := ""
    s["UiSounds"] := 0
    s["SendMode"] := "Unspecified"   ; per-profile (Advanced mode only)
    s["DoStartup"] := FileExist(App.StartupLnk) ? 1 : 0   ; seeded, never persisted
    EnsureIniUtf16(App.IniFile)
    if FileExist(App.IniFile) {
        s["DoRepeatOutputs"] := ReadIniInt("DoRepeatOutputs", 0, 0, 1)
        s["RepeatBuffer"] := ReadIniInt("RepeatBuffer", 0, 0, 1000)
        s["RepeatDelay"] := ReadIniInt("RepeatDelay", 0, 0, 500)
        s["ActiveProfile"] := ReadIniStr("ActiveProfile", "Default")
        s["ShellCmd"] := ReadIniStr("ShellCmd", "cmd")
        s["ShellHidden"] := ReadIniInt("ShellHidden", 1, 0, 1)
        s["GuiVisible"] := ReadIniInt("GuiVisible", 1, 0, 1)
        s["StartSuspended"] := ReadIniInt("StartSuspended", 0, 0, 1)
        s["Autosave"] := ReadIniInt("Autosave", 0, 0, 1)
        s["AdvancedMode"] := ReadIniInt("AdvancedMode", 0, 0, 1)
        s["UiKeySuspend"] := ReadIniStr("UiKeySuspend", "")
        s["UiKeyHideShow"] := ReadIniStr("UiKeyHideShow", "")
        s["UiKeyRecord"] := ReadIniStr("UiKeyRecord", "")
        s["UiKeyProfiles"] := ReadIniStr("UiKeyProfiles", "")
        s["UiKeyExit"] := ReadIniStr("UiKeyExit", "")
        s["UiSounds"] := ReadIniInt("UiSounds", 0, 0, 1)
    }
    ; ShellCmd is now a shell Id; "cmd" and "powershell" from older
    ; versions remain valid Ids. Reconcile against the detected list
    ; (DetectShells runs first): an unknown Id falls back to the
    ; first detected shell, so the setting can never point at a
    ; missing shell.
    if (App.Shells.Length > 0) {
        found := false
        for , sh in App.Shells {
            if (sh["Id"] = s["ShellCmd"]) {
                found := true
                break
            }
        }
        if !found
            s["ShellCmd"] := App.Shells[1]["Id"]
    }
    App.Settings := s
}

SaveSettings() {
    try {
        IniWrite(App.Settings["DoRepeatOutputs"], App.IniFile, "SETTINGS", "DoRepeatOutputs")
        IniWrite(App.Settings["RepeatBuffer"], App.IniFile, "SETTINGS", "RepeatBuffer")
        IniWrite(App.Settings["RepeatDelay"], App.IniFile, "SETTINGS", "RepeatDelay")
        IniWrite(App.Settings["ActiveProfile"], App.IniFile, "SETTINGS", "ActiveProfile")
        IniWrite(App.Settings["ShellCmd"], App.IniFile, "SETTINGS", "ShellCmd")
        IniWrite(App.Settings["ShellHidden"], App.IniFile, "SETTINGS", "ShellHidden")
        IniWrite(App.Settings["GuiVisible"], App.IniFile, "SETTINGS", "GuiVisible")
        IniWrite(App.Settings["StartSuspended"], App.IniFile, "SETTINGS", "StartSuspended")
        IniWrite(App.Settings["Autosave"], App.IniFile, "SETTINGS", "Autosave")
        IniWrite(App.Settings["AdvancedMode"], App.IniFile, "SETTINGS", "AdvancedMode")
        IniWrite(App.Settings["UiKeySuspend"], App.IniFile, "SETTINGS", "UiKeySuspend")
        IniWrite(App.Settings["UiKeyHideShow"], App.IniFile, "SETTINGS", "UiKeyHideShow")
        IniWrite(App.Settings["UiKeyRecord"], App.IniFile, "SETTINGS", "UiKeyRecord")
        IniWrite(App.Settings["UiKeyProfiles"], App.IniFile, "SETTINGS", "UiKeyProfiles")
        IniWrite(App.Settings["UiKeyExit"], App.IniFile, "SETTINGS", "UiKeyExit")
        IniWrite(App.Settings["UiSounds"], App.IniFile, "SETTINGS", "UiSounds")
    } catch as Err {
        LogError("settings write failed: " Err.Message)
    }
}

; =============================================================
; 6b. Shell detection + shell execution (dynamic shell layer;
;     detection is platform-branched - see the #if directives)
; =============================================================

; Build one shell Map from its Id / display name / absolute path.
; The small semantics table here encodes HOW each shell takes a
; command (never WHETHER it exists): cmd -> /c; powershell/pwsh ->
; -Command; everything else (bash zsh sh dash ksh fish ...) accepts
; sh -c style, hence Family "posix" / ArgStyle "-c".
MakeShellMap(id, name, path) {
    if (id = "cmd") {
        family := "cmd"
        argStyle := "/c"
    } else if (id = "powershell" || id = "pwsh") {
        family := "ps"
        argStyle := "-Command"
    } else {
        family := "posix"
        argStyle := "-c"
    }
    return Map("Id", id, "Name", name, "Path", path, "ArgStyle", argStyle, "Family", family)
}

; Append one shell entry to App.Shells, deduplicated by Id (the
; first detected path wins). Undetectable entries (Path "") are
; skipped per the data model.
AddDetectedShell(id, name, path) {
    if (id = "" || path = "")
        return
    for , sh in App.Shells {
        if (sh["Id"] = id)
            return
    }
    App.Shells.Push(MakeShellMap(id, name, path))
}

; Basename of an executable path with one extension stripped: the
; shell Id (lowercased by the caller) and DDL display name derive
; from it. SplitPath accepts "/" and "\" alike, so the helper is
; shared verbatim with the .ahk (this file's Unix branch derives
; the Ids with it; the Windows probes name their Ids directly).
ShellBaseName(path) {
    name := ""
    SplitPath(path, , , , &name)
    return name
}

; PATH search helper: the first PATH directory holding `name`
; wins; returns "" when nothing matched. The list separator and
; the join character follow the platform (compile-time branch).
SearchPathFor(name) {
    try {
        paths := EnvGet("PATH")
        if (paths = "")
            return ""
#if WINDOWS
        for , dir in StrSplit(paths, ";") {
            if (dir = "")
                continue
            candidate := JoinPath(dir, name)
            if FileExist(candidate)
                return candidate
        }
#else
        for , dir in StrSplit(paths, ":") {
            if (dir = "")
                continue
            candidate := (SubStr(dir, -1) = "/") ? dir name : dir "/" name
            if FileExist(candidate)
                return candidate
        }
#endif
    } catch as Err {
        LogError("PATH search '" name "': " Err.Message)
    }
    return ""
}

; * Windows-only built-ins read NULL under Keysharp builds that omit
; them (A_ComSpec proven by the user's crash: a null argument surfaces
; as "Missing a required parameter"; the A_DirSeparator class). The
; env vars are the portable source under BOTH engines on Windows;
; the hardcoded fallbacks are paranoia.
ComSpecPath() {
    cs := EnvGet("COMSPEC")
    return (cs != "") ? cs : "cmd.exe"
}

WinDirPath() {
    d := EnvGet("SystemRoot")
    return (d != "") ? d : "C:\Windows"
}

ProgramFilesPath() {
    d := EnvGet("ProgramFiles")
    return (d != "") ? d : "C:\Program Files"
}

; Populate App.Shells at startup, before LoadSettings reads the
; ShellCmd Id. Every probe is guarded; detection failure degrades
; to the fallback entry, so the list is never empty.
DetectShells() {
    App.Shells := []
    ; * RUNTIME-branched probes: #if WINDOWS resolves at COMPILE time
    ;   on the HOST, so a Linux-built .cks shipped to Windows ran the
    ;   Unix probes and found nothing but sh (user report). Every
    ;   probe is guarded, so the "wrong" platform's probes would
    ;   simply find nothing anyway - the branch only picks the order.
    if (IsWindowsOS()) {
        ; --- Windows: cmd via COMSPEC; PowerShell/pwsh at their
        ;     standard locations or PATH; Git Bash FIRST (a bare PATH
        ;     search can surface WSL's System32\bash.exe, which would
        ;     silently run commands inside WSL - final review F6). ---
        AddDetectedShell("cmd", "cmd", ComSpecPath())
        psPath := JoinPath(WinDirPath(), "System32\WindowsPowerShell\v1.0\powershell.exe")
        if FileExist(psPath)
            AddDetectedShell("powershell", "PowerShell", psPath)
        pwshPath := SearchPathFor("pwsh.exe")
        if (pwshPath = "") {
            pwshPath := JoinPath(ProgramFilesPath(), "PowerShell\7\pwsh.exe")
            if !FileExist(pwshPath)
                pwshPath := ""
        }
        if (pwshPath != "")
            AddDetectedShell("pwsh", "pwsh", pwshPath)
        gitBash := JoinPath(ProgramFilesPath(), "Git\bin\bash.exe")
        if !FileExist(gitBash)
            gitBash := JoinPath(ProgramFilesPath(), "Git\usr\bin\bash.exe")
        if FileExist(gitBash) {
            ; * found at Git's install paths - label it accordingly
            AddDetectedShell("bash", "Git Bash", gitBash)
        } else {
            bashPath := SearchPathFor("bash.exe")
            ; System32\bash.exe is WSL, not a Windows shell
            if (bashPath != "" && InStr(bashPath, WinDirPath() "\") != 1)
                AddDetectedShell("bash", "bash", bashPath)
        }
    } else {
        ; --- Unix: /etc/shells is the system's canonical list of valid
        ;     login shells - fully dynamic, nothing hardcoded. The
        ;     user's login shell ($SHELL) is promoted to the front,
        ;     then every existing entry in file order (deduplicated
        ;     by Id, first path wins). ---
        loginPath := ""
        try loginPath := EnvGet("SHELL")
        if (loginPath != "" && FileExist(loginPath)) {
            bn := ShellBaseName(loginPath)
            AddDetectedShell(StrLower(bn), bn, loginPath)
        }
        shellsListed := false
        if FileExist("/etc/shells") {
            try {
                for , raw in StrSplit(FileRead("/etc/shells", "UTF-8"), "`n", "`r") {
                    line := Trim(raw)
                    if (line = "" || SubStr(line, 1, 1) = "#")
                        continue
                    if !FileExist(line)
                        continue
                    bn := ShellBaseName(line)
                    AddDetectedShell(StrLower(bn), bn, line)
                }
                shellsListed := true
            } catch as Err {
                LogError("shell detection (/etc/shells): " Err.Message)
            }
        }
        if !shellsListed {
            ; /etc/shells missing or unreadable: probe the POSIX basics
            if FileExist("/bin/sh")
                AddDetectedShell("sh", "sh", "/bin/sh")
            if FileExist("/bin/bash")
                AddDetectedShell("bash", "bash", "/bin/bash")
        }
    }
    ; paranoia: never leave the list empty - the DDL (and the shell
    ; selection) would have nothing to show. The entry is created
    ; even when its path does not exist: the user sees the error at
    ; run time, not a broken DDL.
    if (App.Shells.Length = 0) {
        if (IsWindowsOS())
            AddDetectedShell("cmd", "cmd", ComSpecPath())
        else
            AddDetectedShell("sh", "sh", "/bin/sh")
    }
}

; Look up a detected shell by Id. An unknown Id gets the documented
; fallback (cmd via ComSpecPath() on Windows, /bin/sh off-Windows) so
; command dispatch always has a shell to run through.
GetShellById(id) {
    for , sh in App.Shells {
        if (sh["Id"] = id)
            return sh
    }
    ; * RUNTIME branch: a Linux-built .cks must fall back to cmd
    ;   when run on Windows (#if resolves at compile time)
    if (IsWindowsOS())
        return MakeShellMap("cmd", "cmd", ComSpecPath())
    return MakeShellMap("sh", "sh", "/bin/sh")
}

; Escape a command for the posix -c "..." wrapper so the command-
; line parser hands the shell EXACTLY the original text. Backslashes
; are doubled first (a payload \ before a " would otherwise close
; the double-quoted argument early and mangle the command - caught
; by the spec's third hand-check case), then every internal "
; becomes \", which the parser folds back into a literal quote.
EscapePosixQuotes(s) {
    s := StrReplace(s, "\", "\\")
    return StrReplace(s, '"', '\"')
}

; Run `rest` through `shell` (a Map from App.Shells or the
; GetShellById fallback). Bash shells get an always-on bash -n
; syntax validation first (milliseconds; only bash - other shells
; have incompatible syntax and could be false-rejected): a failing
; command is logged and NOT executed. Returns true when the command
; was launched, false when it was rejected or the launch failed.
RunViaShell(shell, rest, hidden) {
    try {
        if (shell["Id"] = "bash" && shell["Path"] != "") {
            ; per-process temp file; the startup sweep clears any
            ; leftovers (same pattern as the @ prefix, review F4)
            file := JoinPath(A_Temp, "ZxCMC_syntax_" A_ScriptHwnd ".sh")
            try {
                if FileExist(file)
                    FileDelete(file)
                FileAppend(rest "`n", file, "UTF-8-RAW")
                ; RunWait RETURNS the exit code; its 4th parameter is a
                ; PID output, not the exit code
                exitCode := RunWait('"' shell["Path"] '" -n "' file '"', , "Hide")
            } catch as ErrV {
                try if FileExist(file)
                    FileDelete(file)   ; final review F8: no temp leak on throw
                throw ErrV
            }
            if FileExist(file)
                FileDelete(file)
            if (exitCode != 0) {
                LogError("bash syntax error (exit " exitCode ") in: " rest)
                SetStatus("bash syntax error - see error log")
                return false
            }
        }
        switch shell["Family"] {
            case "cmd":
                Run(ComSpecPath() " /c " rest, , hidden)
            case "ps":
                Run('"' shell["Path"] '" -NoProfile -Command ' rest, , hidden)
            default:
                ; posix: -c with the command double-quoted, inner
                ; quotes escaped (zsh/fish/sh/dash all accept sh -c)
                Run('"' shell["Path"] '" -c "' EscapePosixQuotes(rest) '"', , hidden)
        }
        return true
    } catch as Err {
        LogError("shell run failed via " shell["Id"] " (" rest "): " Err.Message)
        SetStatus("Command failed - see error log")
        return false
    }
}

; --- keybinds.cfg (design section 2 grammar) ---

; Parse per the rev-2 grammar and REPLACE all profiles in memory.
; Malformed lines are skipped, logged and collected into `report`
; (BUG-07). Duplicate ids in the file are reported; last one wins.
; Returns false without touching profiles/hotkeys if the file is
; unreadable (a missing file leaves an empty Default profile, as
; the data model requires). register=false (import preview):
; commit + refresh but do NOT activate hotkeys yet - the caller
; decides (security review F3).
LoadConfig(file, &report, register := true) {
    report := []
    App.PhantomProfiles := Map()   ; a fresh load has no stale selection stubs
    if (file = "")
        file := App.ConfigFile
    if !FileExist(file) {
        if !App.Profiles.Has("Default")
            App.Profiles["Default"] := Map()
        return false
    }
    text := ""
    try text := FileRead(file, "UTF-8")
    catch as Err {
        LogError("config read failed (" file "): " Err.Message)
        return false
    }
    newProfiles := Map("Default", Map())
    curProfile := newProfiles["Default"]
    curProfileName := "Default"
    newPMacros := Map("Default", Map())
    newPSettings := Map("Default", Map())
    section := "cmd"
    inMacros := false
    lineNo := 0
    for , raw in StrSplit(text, "`n", "`r") {
        lineNo++
        line := Trim(raw)
        ; comments are skipped BEFORE any splitting
        if (line = "" || SubStr(line, 1, 1) = ";")
            continue
        ; profile header: [Profile:Name]
        if (SubStr(line, 1, 9) = "[Profile:" && SubStr(line, -1) = "]") {
            inMacros := false
            name := Trim(SubStr(line, 10, StrLen(line) - 10))
            if (name = "") {
                report.Push({Line: lineNo, Text: raw, Reason: "empty profile name"})
                LogError("cfg line " lineNo ": empty profile name - skipped")
                continue
            }
            if !newProfiles.Has(name) {
                newProfiles[name] := Map()
                newPMacros[name] := Map()
                newPSettings[name] := Map()
            }
            curProfile := newProfiles[name]
            curProfileName := name
            section := "cmd"
            continue
        }
        ; [Macros]: the global macro library (name;sequence)
        if (line = "[Macros]") {
            inMacros := true
            continue
        }
        if (inMacros) {
            mparts := StrSplit(line, ";", , 2)
            if (mparts.Length < 2 || Trim(mparts[1]) = "" || Trim(mparts[2]) = "") {
                report.Push({Line: lineNo, Text: raw, Reason: "malformed macro (expected NAME;SEQUENCE)"})
                LogError("cfg line " lineNo ": malformed macro - skipped")
                continue
            }
            mname := Trim(mparts[1])
            newPMacros["Default"][mname] := StrReplace(Trim(mparts[2]), "{SEMICOLON}", ";")
            continue
        }
        if (inMacros)
            continue
        ; separator: a full line of 3+ dashes switches cmd -> key
        if RegExMatch(line, "^-{3,}$") {
            section := "key"
            continue
        }
        ; binding: keypart ";" payload - split at the FIRST ";"
        ; only, so extra semicolons stay in the payload (BUG-07)
        parts := StrSplit(line, ";", , 2)
        if (parts.Length < 2 || Trim(parts[1]) = "" || Trim(parts[2]) = "") {
            report.Push({Line: lineNo, Text: raw, Reason: "malformed line (expected KEY;PAYLOAD)"})
            LogError("cfg line " lineNo ": malformed line - skipped")
            continue
        }
        keypart := Trim(parts[1])
        payload := Trim(parts[2])
        ; "*" prefix = disabled binding
        enabled := true
        if (SubStr(keypart, 1, 1) = "*") {
            enabled := false
            keypart := Trim(SubStr(keypart, 2))
        }
        ; "[wintitle]" suffix = per-app scope (feature 11)
        scope := ""
        if RegExMatch(keypart, "^([^\[\]]*)\[(.*)\]$", &m) {
            keypart := Trim(m[1])
            scope := m[2]
        }
        if (SubStr(keypart, 1, 6) = "macro:" || SubStr(keypart, 1, 4) = "set:") {
            ; per-profile macro and settings entries live inside the section
            k := SubStr(keypart, 1, 6) = "macro:" ? SubStr(keypart, 7) : SubStr(keypart, 5)
            if (k = "") {
                report.Push({Line: lineNo, Text: raw, Reason: "empty macro/set name"})
                LogError("cfg line " lineNo ": empty macro/set name - skipped")
                continue
            }
            v := StrReplace(payload, "{SEMICOLON}", ";")
            if (SubStr(keypart, 1, 6) = "macro:")
                newPMacros[curProfileName][k] := v
            else
                newPSettings[curProfileName][k] := v
            continue
        }
        if (SubStr(keypart, 1, 3) = "hs:" || SubStr(keypart, 1, 3) = "px:") {
            key := keypart
            icp := ""
            if (SubStr(key, 1, 3) = "hs:") {
                hsText := SubStr(key, 4)
                if (hsText = "" || InStr(hsText, "|")) {
                    report.Push({Line: lineNo, Text: raw, Reason: "invalid hotstring trigger"})
                    LogError("cfg line " lineNo ": invalid hotstring trigger - skipped")
                    continue
                }
            } else {
                pp := StrSplit(SubStr(key, 4), ",")
                pxOk := (pp.Length >= 4)
                if pxOk {
                    try {
                        Integer(pp[1])
                        Integer(pp[2])
                    } catch as ErrP {
                        pxOk := false
                    }
                    if (pxOk && !RegExMatch(StrUpper(pp[3]), "^[0-9A-F]{6}$"))
                        pxOk := false
                    if (pxOk && pp[4] != "to" && pp[4] != "from")
                        pxOk := false
                }
                if !pxOk {
                    report.Push({Line: lineNo, Text: raw, Reason: "invalid pixel trigger (expected px:X,Y,RRGGBB,to|from)"})
                    LogError("cfg line " lineNo ": invalid pixel trigger - skipped")
                    continue
                }
            }
        } else {
            ; trailing ~/$/* run = the interception type (B~, B$* ...)
            icp := ""
            if RegExMatch(keypart, "[~$*]+$", &im) {
                icp := im[0]
                keypart := SubStr(keypart, 1, StrLen(keypart) - StrLen(icp))
            }
            key := NormalizeKey(keypart)
            if (key = "") {
                report.Push({Line: lineNo, Text: raw, Reason: "invalid key '" keypart "'"})
                LogError("cfg line " lineNo ": invalid key '" keypart "' - skipped")
                continue
            }
        }
        payload := StrReplace(payload, "{SEMICOLON}", ";")
        type := (section = "cmd") ? "cmd" : "key"
        if (SubStr(key, 1, 3) = "hs:" || SubStr(key, 1, 3) = "px:")
            type := "cmd"   ; hotstring/pixel triggers are command bindings (remaps are hotkey-only)
        smode := ""
        if (type = "key" && RegExMatch(payload, "\|SM:([A-Za-z]+)$", &smm)) {
            ; * advanced: a trailing |SM:Mode on a remap action is its
            ;   Send mode - ALWAYS parsed (the action stays clean) but
            ;   only applied while Advanced mode is on
            smode := SmValid(smm[1])
            payload := SubStr(payload, 1, StrLen(payload) - StrLen(smm[0]))
        }
        action := (type = "key") ? NormalizeAction(payload) : payload
        id := type "|" key "|" scope
        if curProfile.Has(id) {
            report.Push({Line: lineNo, Text: raw, Reason: "duplicate binding (last wins)"})
            LogError("cfg line " lineNo ": duplicate id " id " - last one wins")
        }
        ; Seq preserves "later line wins" across restarts: the
        ; dispatcher picks the highest-Seq enabled binding per variant
        App.Seq++
        curProfile[id] := Map("Type", type, "Key", key, "Scope", scope, "Action", action, "Enabled", enabled, "Icp", icp, "SendMode", smode, "Seq", App.Seq)
    }
    ; commit: replace all profiles, one register pass, one refresh
    UnregisterAllHotkeys()
    App.Profiles := newProfiles
    App.ProfileMacros := newPMacros
    App.ProfileSettings := newPSettings
    ; * the LAST active profile (INI) is restored at launch: a name
    ;   missing from the cfg is created empty instead of falling back
    ;   to Default - closing without saving must not lose the selection
    want2 := App.Settings["ActiveProfile"]
    if (want2 = "")
        want2 := "Default"
    if !newProfiles.Has(want2) {
        newProfiles[want2] := Map()
        newPMacros[want2] := Map()
        newPSettings[want2] := Map()
        App.PhantomProfiles[want2] := true   ; selection restored, but nothing to persist
    }
    App.ActiveProfile := want2
    SetProfileView(App.ActiveProfile)
    ; // App.MacroLib := App.ProfileMacros[App.ActiveProfile] - removed:
    ; // redundant, SetProfileView already pointed the view at the profile
    if !App.Profiles.Has("Default")
        App.Profiles["Default"] := Map()
    ; // want := App.Settings["ActiveProfile"] - removed: dead local
    App.Settings["ActiveProfile"] := App.ActiveProfile
    if (register)
        RegisterAllHotkeys()
    App.IsDirty := false
    RebuildProfilesMenu()
    RefreshGuiData()
    return true
}

; MsgBox summary of rejected lines (truncated to 10, total shown).
ShowCfgReport(report) {
    if (report.Length = 0)
        return
    msg := "The configuration file contained " report.Length " rejected line(s):`n`n"
    shown := 0
    for , r in report {
        if (shown >= 10) {
            msg .= "... and " (report.Length - shown) " more`n"
            break
        }
        msg .= "Line " r.Line ": " r.Reason "`n"
        shown++
    }
    try MsgBox(msg, App.Name, "Icon!")
    catch as Err {
        LogError("report dialog failed: " Err.Message)
    }
}

; Write every profile per the section-2 grammar. Default profile
; is headerless (old AHK versions can still read the file); every
; other profile gets its [Profile:Name] header. CRLF line endings,
; UTF-8 without BOM ("UTF-8-RAW").
; * The write is ATOMIC: the text goes to a .tmp file which then
;   replaces the target via FileMove, so a crash / disk-full / AV
;   lock can never destroy the old config (security review F2).
SaveConfig(file := "", quiet := false) {
    if (file = "")
        file := App.ConfigFile
    tmp := file ".tmp"
    try {
        text := BuildConfigText()
        if FileExist(tmp)
            FileDelete(tmp)
        FileAppend(text, tmp, "UTF-8-RAW")
        FileMove(tmp, file, 1)
    } catch as Err {
        LogError("save failed (" file ", partial text in " tmp "): " Err.Message)
        SetStatus("Save failed - see error log")
        return false
    }
    if (file = App.ConfigFile) {
        App.IsDirty := false
        if !quiet {   ; * autosave fires silently - no status-strip feedback
            n := CountAllBindings()
            SetStatus("Saved " n " bindings")
            Notify("Saved " n " bindings", App.Name, "Iconi")
        }
    } else if !quiet {
        SetStatus("Exported " CountAllBindings() " bindings")
    }
    return true
}

ProfileIsEmpty(name) {
    if App.Profiles.Has(name) && App.Profiles[name].Count > 0
        return false
    if App.ProfileMacros.Has(name) && App.ProfileMacros[name].Count > 0
        return false
    if App.ProfileSettings.Has(name) && App.ProfileSettings[name].Count > 0
        return false
    return true
}

BuildConfigText() {
    ; sync the per-profile settings from the live App.Settings first
    if !App.ProfileSettings.Has(App.ActiveProfile)
        App.ProfileSettings[App.ActiveProfile] := Map()
    ; a phantom (restored selection absent from the cfg) must not get
    ; its live settings stamped in - that alone would persist it
    if !(App.PhantomProfiles.Has(App.ActiveProfile) && App.Profiles.Has(App.ActiveProfile)
            && App.Profiles[App.ActiveProfile].Count = 0) {
        ps := App.ProfileSettings[App.ActiveProfile]
        for , k in ["DoRepeatOutputs", "RepeatBuffer", "RepeatDelay", "ShellCmd", "ShellHidden"]
            ps[k] := App.Settings[k]
        if (App.Settings["AdvancedMode"])
            ps["SendMode"] := App.Settings["SendMode"]
    }

; * The Default profile is written FIRST, explicitly by name, so
    ;   the output never depends on Map enumeration order (AHK Maps
    ;   keep insertion order, Keysharp's are sorted before enumeration).
    text := ""
    first := true
    if App.Profiles.Has("Default") {
        text .= ProfileSectionText("Default", App.Profiles["Default"])
        first := false
    }
    for name, profile in App.Profiles {
        if (name = "Default")
            continue
        if !first
            text .= "`r`n"
        text .= ProfileSectionText(name, profile)
        first := false
    }
    return text
}

; One profile's cfg section: [Profile:Name] header for non-Default
; profiles, command bindings, separator, key bindings.
ProfileSectionText(name, profile) {
    eol := "`r`n"
    s := (name != "Default") ? "[Profile:" name "]" eol : ""
    pm := App.ProfileSettings.Has(name) ? App.ProfileSettings[name] : 0
    if IsObject(pm) {
        for k, v in pm
            s .= "set:" k ";" v eol
    }
    if App.ProfileMacros.Has(name) {
        for mn, ms in App.ProfileMacros[name]
            s .= "macro:" mn ";" StrReplace(ms, ";", "{SEMICOLON}") eol
    }
    for , b in profile {
        if (b["Type"] = "cmd")
            s .= FormatBindingLine(b) eol
    }
    s .= "-------------" eol
    for , b in profile {
        if (b["Type"] = "key")
            s .= FormatBindingLine(b) eol
    }
    return s
}

; "*" prefix for disabled, "[scope]" suffix for scoped bindings.
; * {SEMICOLON} escaping makes literal semicolons round-trip - the
;   grammar's one hard separator.
FormatBindingLine(b) {
    keyText := (b["Enabled"] ? "" : "*") . b["Key"] . BindingIcp(b) . (b["Scope"] != "" ? "[" b["Scope"] "]" : "")
    act := StrReplace(b["Action"], ";", "{SEMICOLON}")
    ; * per-remap Send mode: trailing |SM:Mode marker on the action
    if (b["Type"] = "key" && BindingSendMode(b) != "")
        act .= "|SM:" BindingSendMode(b)
    return keyText ";" act
}

; --- Load / Save / Import / Export button + tray flows ---

; Sidebar/tray Save: write keybinds.cfg atomically.
SaveBindings(*) {
    SaveConfig(App.ConfigFile)
}

; // Apply button + ApplyBindings removed (round 114): binding changes
; // apply live (the engine registers on every mutation) and Autosave
; // covers persistence; the button slot is now Suspend/Unsuspend.

LoadBindings(*) {
    report := []
    if !LoadConfig(App.ConfigFile, &report) {
        SetStatus("Config file not found or unreadable")
        return
    }
    ShowCfgReport(report)
    LoadTheme()
    ApplyTheme()
    SetStatus("Configuration loaded")
    Notify("Configuration loaded", App.Name, "Iconi")
}

ImportConfig(*) {
    file := FileSelect(3, , "Select a .cfg file to import", "Config Files (*.cfg)")
    if (file = "")
        return
    report := []
    PushUndo()
    ; Preview: load to memory WITHOUT activating anything (F3 gate).
    if !LoadConfig(file, &report, false) {
        SetStatus("Import failed - see error log")
        return
    }
    ShowCfgReport(report)
    nEnabled := CountEnabledBindings()
    msg := "Imported " CountAllBindings() " bindings (" nEnabled " enabled in this profile).`n`n"
    msg .= "Yes = activate the enabled bindings now`n"
    msg .= "No = import everything as disabled`n"
    msg .= "Cancel = undo this import"
    switch MsgBox(msg, App.Name, "YesNoCancel Icon! Default2") {
        case "Cancel":
            Undo()
            SetStatus("Import cancelled")
            return
        case "No":
            DisableAllBindings()
    }
    RegisterAllHotkeys()
    RefreshGuiData()
    SetDirty()
    SetStatus("Imported " CountAllBindings() " bindings, rejected " report.Length)
    Notify("Imported " CountAllBindings() " bindings", App.Name, "Iconi")
}

; Enabled-binding count of the ACTIVE profile (import gate message).
CountEnabledBindings() {
    n := 0
    for , b in ActiveProfileMap() {
        if (b["Enabled"])
            n++
    }
    return n
}

; Mark every binding in EVERY profile disabled (import gate, "No").
DisableAllBindings() {
    for , profile in App.Profiles {
        for , b in profile
            b["Enabled"] := false
    }
}

ExportConfig(*) {
    file := FileSelect("S24", JoinPath(A_ScriptDir, "save.cfg"), "Save settings", "Config Files (*.cfg)")
    if (file = "")
        return
    SaveConfig(file)
}

; =============================================================
; 7. Hotkey engine (design section 3)
; =============================================================

; Text-syntax modifier conversion (extra-defect fix: the old two-pass
; regex mangled "waltz" -> "w!z"). Four plain string replacements -
; RegExReplace's Replacement parameter is Type: String in v2.0 (no
; callback form; that is v2.1-alpha only). Word boundaries protect
; non-modifier words; the optional trailing "+" is consumed so
; "WIN+CTRL+ALT+G" and "win g" both produce "#^!G".
; Order is irrelevant: the four words share no boundaries.
ConvertModifierWords(str) {
    str := RegExReplace(str, "i)\bWIN\b\+?", "#")
    str := RegExReplace(str, "i)\bCTRL\b\+?", "^")
    str := RegExReplace(str, "i)\bALT\b\+?", "!")
    str := RegExReplace(str, "i)\bSHIFT\b\+?", "+")
    return str
}

; Keep the old pipeline (trim, strip "$", text->symbol, whitespace
; strip, duplicate-modifier check, final regex) with two changes:
; word-boundary modifier words and canonical casing of the base key
; (single char uppercased, multi-char via ValidKeys) so ids and
; Hotkey() variant lookups stay consistent.
NormalizeKey(key) {
    if (key = "")
        return ""
    key := Trim(key)
    key := RegExReplace(key, "^\$")
    key := ConvertModifierWords(key)
    key := RegExReplace(key, "\s")
    pos := RegExMatch(key, "[\w]")
    if (pos = 0)
        return ""
    modifiers := SubStr(key, 1, pos - 1)
    baseKey := SubStr(key, pos)
    if (StrLen(baseKey) = 1) {
        baseKey := StrUpper(baseKey)
    } else {
        upper := StrUpper(baseKey)
        if !App.ValidKeys.Has(upper)
            return ""
        baseKey := App.ValidKeys[upper]
    }
    ; duplicate-modifier check (e.g. "#^#G" is invalid)
    if (StrLen(RegExReplace(modifiers, "[^#]", "")) > 1)
        return ""
    if (StrLen(RegExReplace(modifiers, "[^\^]", "")) > 1)
        return ""
    if (StrLen(RegExReplace(modifiers, "[^!]", "")) > 1)
        return ""
    if (StrLen(RegExReplace(modifiers, "[^+]", "")) > 1)
        return ""
    if !RegExMatch(baseKey, "^[\w]+$")
        return ""
    key := modifiers baseKey
    if !RegExMatch(key, "^[\^!+#]*[\w]+$")
        return ""
    return key
}

; Word-boundary modifier conversion for key-binding actions - but
; ONLY when the ENTIRE action is text syntax (modifier words plus an
; optional final key and repeat count). Macro strings pass through
; untouched, so recorded text like "press alt now" is never mangled.
NormalizeAction(action) {
    action := Trim(action)
    if RegExMatch(action, "i)^(?:WIN|CTRL|ALT|SHIFT)(?:[\s+]+(?:WIN|CTRL|ALT|SHIFT))*[\s+]+(?:\{[^}]+\}|\w+)(?:[ ]+\d+)?$") {
        action := RegExReplace(action, "i)\bWIN[\s+]*", "#")
        action := RegExReplace(action, "i)\bCTRL[\s+]*", "^")
        action := RegExReplace(action, "i)\bALT[\s+]*", "!")
        action := RegExReplace(action, "i)\bSHIFT[\s+]*", "+")
    }
    return action
}

; The active profile's binding map (auto-vivified, never throws).
ActiveProfileMap() {
    if !App.Profiles.Has(App.ActiveProfile)
        App.Profiles[App.ActiveProfile] := Map()
    return App.Profiles[App.ActiveProfile]
}

GetBinding(id) {
    profile := ActiveProfileMap()
    return profile.Has(id) ? profile[id] : 0
}

HkName(key) {
    ; ! Windows: the "$" hook prefix stops our own Send from re-firing
    ;   our hotkeys. Off-Windows there is no RegisterHotkey hook
    ;   convention, and a user runtime test under Hyprland produced
    ;   GLib-CRITICAL portal warnings with prefixed names - register
    ;   bare names there.
#if WINDOWS
    return "$" key
#else
    return key
#endif
}

; Variant name = engine hook prefix + the binding's interception
; type ("" = none).
; * the engine "$" is skipped when the user's own prefix already
;   contains it (no "$$B" doubles)
HkVariantName(key, icp) {
#if WINDOWS
    p := icp
    if !InStr(p, "$")
        p := "$" p
    return p key
#else
    return icp key
#endif
}

; ! keysharp-input authorization gate (Linux only). On Keysharp
;   0.0.0.19+ EVERY global Hotkey()/Hotstring() on Linux routes through
;   the separate keysharp-input system component - no non-hook path
;   exists. The FIRST such call makes the runtime escalate to an
;   interactive polkit authorization ON THE CALLING THREAD
;   (KeysharpInputManager.EnsureOperations ->
;   LinuxPermissions.RequestPermission: the prompt flag defaults to
;   allowed whenever the process can interact, which a normal GUI
;   launch always can). If the session has a polkit agent that is
;   registered but never displays its dialog - the user's reported
;   failure mode - that request blocks the calling thread for up to
;   125 seconds (AuthorizationTimeoutMs) and then throws: the "UI
;   loads, freezes, dies with empty logs" reports since v0.2.0. The
;   same escalation hides behind the first Send()/BlockInput too
;   (EnsureOperations always prompts), so HALF an authorization is
;   as fatal as none.
; * v0.2.5-v0.2.8 probed the ENVIRONMENT around that behavior (socket
;   existence, grant-store scraping, pgrep for agents); each probe
;   fixed one blind spot and the freeze survived, because the decision
;   belongs to the runtime's grant state, not to the environment. The
;   complete fix asks the runtime ITSELF: RequestCapabilities() with
;   NO arguments returns the authorization status of every capability
;   WITHOUT prompting - Check mode only, provably non-blocking
;   (KeysharpInputManager.TryConnect connects the lease with no
;   scopes, which never prompts; a prompt=false request can never
;   escalate to interactive authorization; verified against the
;   0.0.0.19 sources and by test run). The gate is then exact:
;     - InputMonitoring AND InputControl GRANTED -> register.
;     - DENIED + this process owns a FOREGROUND controlling terminal
;       with pkttyagent available -> one prompting
;       RequestCapabilities("InputMonitoring", "InputControl"): the
;       runtime runs its own pkttyagent flow, the password lands in
;       the CLI (the case the user confirmed working) and the grant
;       is stored permanently for this executable. The foreground +
;       pkttyagent conditions mirror the runtime's
;       LinuxTerminalAuthentication exactly, because when its own
;       gate refuses to start pkttyagent it STILL falls through to
;       the interactive request - the block we must never trigger.
;     - Anything else (GUI launch, no stored grant, missing
;       component) -> skip global registration with instructions:
;       the app runs without global hotkeys instead of freezing.
;       The grant persists, so this is a one-time terminal run per
;       executable. A healthy graphical agent would also work, but
;       the runtime exposes no way to distinguish it from a
;       registered-but-broken one, and guessing wrong is exactly
;       the freeze.
;   Windows registers through the OS and needs no gate; macOS uses
;   native event taps. Compile-time scoped so the plain AutoHotkey v2
;   mirror (Windows-only) never sees the #if blocks.
; * v0.2.10: cached front. The status query runs at most ONCE per
;   process and the decision is LOGGED once, so error.log always shows
;   whether global hotkeys were enabled or skipped for this run (and
;   why - the probe's reason lines land above it). Every caller -
;   startup registration, user-action registration, macro playback -
;   goes through here, so a mid-run authorization change requires a
;   restart (deliberate: the interactive authorization must never be
;   re-tried from a running GUI).
LinuxHotkeysBlocked() {
    static cached := unset
    if !IsSet(cached) {
        blocked := LinuxHotkeysBlockedProbe()
        cached := blocked ? true : false
#if LINUX
        LogError("input authorization decision: global hotkey registration " (cached ? "SKIPPED (reason above)" : "ENABLED (input authorized)") " - cached for this run")
#endif
    }
    return cached
}

LinuxHotkeysBlockedProbe() {
    ; * manual kill-switch (v0.2.4 diagnostics): ZXCMC_NO_HOOKS=1
    ;   skips ALL global hotkey/hotstring registration on every
    ;   platform - bisects whether the failure lives in the hook path
    ;   (process survives with the variable set) or elsewhere.
    static noHooks := unset
    if !IsSet(noHooks)
        noHooks := (EnvGet("ZXCMC_NO_HOOKS") != "")
    if (noHooks) {
        static noHooksLogged := false
        if !noHooksLogged {
            noHooksLogged := true
            LogError("ZXCMC_NO_HOOKS=1 - global hotkey/hotstring registration skipped (diagnostics)")
        }
        return true
    }
#if LINUX
    static notified := false
    caps := ""
    try caps := RequestCapabilities()   ; NO args = status of all capabilities, NEVER prompts
    catch as e {
        if !notified {
            notified := true
            LogError("keysharp-input status query failed (" e.Message ") - global hotkey/hotstring registration skipped (fail-safe: the interactive authorization must never run on the GUI thread)")
            try TrayTip("Global hotkeys are disabled: the input authorization status could not be queried - see error.log.", App.Name, "Icon!")
        }
        return true
    }
    mon := ""
    ctl := ""
    try {
        mon := caps.InputMonitoring
        ctl := caps.InputControl
    } catch {
        mon := ""
    }
    if (mon = "Granted") {
        if (ctl != "Granted") {
            ; * half-authorized: hook setup would work, but the first
            ;   Send()/BlockInput escalates exactly like the startup
            ;   freeze did (EnsureOperations prompts: true) - registering
            ;   would plant a delayed freeze.
            if !notified {
                notified := true
                LogError("keysharp-input authorization incomplete (InputMonitoring=Granted, InputControl=" ctl ") - global hotkey/hotstring registration skipped (input actions would freeze on the first Send). Fix: start ZxCMC once from a TERMINAL to authorize both scopes.")
                try TrayTip("Global hotkeys need complete authorization: start ZxCMC once from a terminal - see error.log.", App.Name, "Icon!")
            }
            return true
        }
        return false   ; fully authorized (stored grant) - safe to register
    }
    if (mon = "Denied" && HasControllingTerminal() && TerminalForeground() && PkttyAgentAvailable()) {
        ; * terminal launch: let the runtime prompt - pkttyagent takes
        ;   the password in the CLI, the flow the user confirmed
        ;   working. Both input scopes in ONE transaction so hotkeys
        ;   AND Send get authorized in a single prompt.
        caps2 := ""
        mon2 := ""
        try {
            caps2 := RequestCapabilities("InputMonitoring", "InputControl")
            mon2 := caps2.InputMonitoring
        } catch as e {
            LogError("terminal input authorization failed: " e.Message)
        }
        if (mon2 = "Granted")
            return false
    }
    if !notified {
        notified := true
        if (mon = "Unsupported")
            msg := "keysharp-input is missing or unreachable (InputMonitoring=Unsupported) - global hotkeys/hotstrings are disabled. Install/start the keysharp-input system component; every Linux Hotkey()/Hotstring() needs it."
        else
            msg := "this executable has no stored input authorization (InputMonitoring=" mon ") - global hotkey/hotstring registration skipped (registering would block the GUI thread on an invisible polkit prompt for up to 125 s). Fix: start ZxCMC once from a TERMINAL and enter the password at the CLI prompt - the grant is stored permanently for this executable. Verify with: keysharp-input permissions list"
        LogError(msg)
        try TrayTip("Global hotkeys need one-time authorization: start ZxCMC once from a terminal (the password prompt lands in the CLI) - see error.log.", App.Name, "Icon!")
    }
    return true
#else
    return false
#endif
}

; Parse /proc/self/stat into the fields AFTER the comm field (which
; may contain spaces and parentheses): f[1]=state, f[2]=ppid, f[3]=pgrp,
; f[4]=session, f[5]=tty_nr, f[6]=tpgid. Returns "" on any failure.
; Reading /proc needs no shell, no child and no stdin (v0.2.6:
; replaced the "test -t 0" probe, which asked about the CHILD's
; stdin and never worked). Field order verified empirically.
ProcStatFields() {
#if LINUX
    try {
        s := FileRead("/proc/self/stat", "UTF-8")
        p := InStr(s, ")", , , -1)   ; LAST ')' closes the comm field
        if !p
            return ""
        return StrSplit(SubStr(s, p + 2), " ")
    } catch {
        return ""
    }
#else
    return ""
#endif
}

; True when this process HAS a controlling terminal (tty_nr != 0) -
; then Keysharp's pkttyagent fallback can take the password in the
; CLI (user report v0.2.4: that is why terminal launches work).
HasControllingTerminal() {
#if LINUX
    f := ProcStatFields()
    return (f != "" && f.Length >= 5 && f[5] != "0")
#else
    return false
#endif
}

; True when the controlling terminal's FOREGROUND process group is
; OURS (pgrp == tpgid, /proc/self/stat fields 3 and 6 after comm). The runtime
; only starts its terminal authentication agent for a foreground
; process - "a background job must not steal the foreground job's
; password input" (LinuxTerminalAuthentication.HasControllingTerminal:
; open(/dev/tty) AND tcgetpgrp(tty) == getpgrp()). Launched in the
; background (`zxcmc &`) it would skip pkttyagent and STILL fall
; through to the interactive request that can block on a broken
; session agent - so the prompting gate requires BOTH conditions,
; mirroring the runtime exactly.
TerminalForeground() {
#if LINUX
    f := ProcStatFields()
    return (f != "" && f.Length >= 6 && f[6] != "0" && f[3] = f[6])
#else
    return false
#endif
}

; True when the runtime's terminal authentication agent binary can be
; found - LinuxTerminalAuthentication.FindAgent scans /usr/bin plus
; PATH for pkttyagent, and when it is missing Start() returns null
; while RequestPermission STILL falls through to the interactive
; request (which would block on a broken session agent) - so the
; prompting gate must verify it.
PkttyAgentAvailable() {
#if LINUX
    if FileExist("/usr/bin/pkttyagent")
        return true
    path := EnvGet("PATH")
    for , dir in StrSplit(path, ":") {
        if (dir != "" && SubStr(dir, 1, 1) = "/" && FileExist(dir "/pkttyagent"))
            return true
    }
    return false
#else
    return false
#endif
}

; Run a shell command and capture stdout (Linux diagnostics probes).
; Returns "" on any failure - probes must never throw nor block.
; * v0.2.6: the command is written to a temporary script file that is
;   run via /bin/sh <script>. Keysharp's Run does NOT hand the target
;   to a shell: it splits the executable at the first space and lets
;   .NET's Unix argument tokenizer split the rest - which honors
;   DOUBLE quotes only, never single quotes. The old
;   "/bin/sh -c '<cmd> > <file>'" form therefore arrived as separate
;   argv words ("-c", "'<first token>", "<second token>", ...); sh
;   parsed the fragment "'<first token>" (unterminated quote -> EOF
;   error) and used the NEXT word as its $0 - which is exactly the
;   user-visible "5: -c: line 1: unexpected EOF", "3: -c: ..." and
;   "-t: -c: ..." noise from the timeout-5/timeout-3/test -t probes.
;   A script file carries quotes and redirects verbatim: nothing in
;   the Run target needs parsing beyond one space-free path.
RunCapture(cmd) {
#if LINUX
    out := ""
    sf := ""
    of := ""
    try {
        static seq := 0
        seq++
        tag := A_TickCount "_" seq
        sf := A_Temp "/zxcmc_probe_" tag ".sh"
        of := A_Temp "/zxcmc_probe_" tag ".txt"
        f := FileOpen(sf, "w")
        f.Write(cmd " > '" of "' 2>/dev/null`n")
        f.Close()
        RunWait('/bin/sh "' sf '"', , "Hide")
        out := FileRead(of, "UTF-8")
    } catch {
        out := ""
    }
    if (sf != "")
        try FileDelete(sf)
    if (of != "")
        try FileDelete(of)
    return out
#else
    return ""
#endif
}

; --- Hotkey variant DISPATCHER architecture (runtime round 3) ---
; * One hotkey VARIANT per unique Key+Scope carries ONE dispatcher
; callback that is installed a single time and NEVER swapped. At
; fire time the dispatcher resolves the effective binding: the
; highest-Seq ENABLED binding with that Key+Scope ("later
; registration wins", matching the documented conflict semantics).
; Consequences: adding / deleting / toggling a binding never
; re-registers the variant (one portal interaction per unique key
; - critical under Hyprland, where every Hotkey() call emits GLib
; -CRITICAL warnings), and deleting the later of two same-trigger
; bindings instantly falls back to the earlier one (user report:
; the old off/re-register dance left the survivor dead).

; Store/update a binding in the ACTIVE profile and ensure its
; variant exists. The variant's On/Off state is reconciled from the
; bindings, and the criterion is set explicitly and reset after
; (facts 3f thread gotcha).
RegHotkey(type, keyText, scope, action, enabled, icp := "", sendMode := "") {
    ; The trigger may be a hotkey, "hs:..." (hotstring) or "px:..."
    ; (pixel watch) - the last two skip the hotkey grammar.
    key := ""
    trimmed := Trim(keyText)
    if (SubStr(trimmed, 1, 3) = "hs:" || SubStr(trimmed, 1, 3) = "px:")
        key := trimmed
    else {
        key := NormalizeKey(keyText)
        if (key = "")
            return ""
    }
    id := type "|" key "|" scope
    profile := ActiveProfileMap()
    if !profile.Has(id)
        profile[id] := Map()
    b := profile[id]
    b["Type"] := type
    b["Key"] := key
    b["Scope"] := scope
    b["Action"] := action
    b["Enabled"] := enabled ? true : false
    b["Icp"] := icp
    b["SendMode"] := sendMode
    App.Seq++
    b["Seq"] := App.Seq
    if (SubStr(key, 1, 3) = "hs:") {
        if (enabled)
            RegisterHotstringBinding(id, key, scope)
        return id
    }
    if (SubStr(key, 1, 3) = "px:") {
        RebuildPixelWatchers()   ; picks the new watcher up
        return id
    }
    EnsureVariant(key, scope)
    ReconcileVariant(key, scope)
    return id
}

; Register one hotstring binding. The callback is per-binding, so a
; later binding for the same text replaces the earlier one - the
; same "later wins" rule as hotkey variants.
; ? under Linux the trigger only fires when the keysharp input hook
;   is active AND an ending character is typed
; ? the typed trigger is NOT auto-erased (callback hotstrings never
;   backspace) - see the round-113 report, auto-erase is the follow-up
RegisterHotstringBinding(id, key, scope) {
    ; * v0.2.10 fence: same reason as EnsureVariant - a Hotstring()
    ;   call while input is unauthorized escalates on the GUI thread.
    if LinuxHotkeysBlocked() {
        SetStatus("Global hotkeys are disabled - input not authorized (see error log)")
        return
    }
    text := SubStr(key, 4)
    fn := HsDispatch.Bind(id)
    App.Hotstrings[id] := fn
    if (scope != "")
        HotIfWinActive(scope)
    else
        HotIf()
    try Hotstring(text, fn)
    catch as ErrS {
        LogError("register hotstring '" text "': " ErrS.Message)
        SetStatus("Hotstring registration failed - see error log")
        App.Hotstrings.Delete(id)
    }
    HotIf()
}

; Hotstring/pixel-trigger dispatch: run the binding's action by type.
HsDispatch(id, *) {
    b := GetBinding(id)
    if !IsObject(b) || !b["Enabled"]
        return
    if (b["Type"] = "cmd")
        BindCmd(id)
    else
        BindKey(id)
}

; Create the variant + dispatcher exactly once per Key+Scope.
; * v0.2.10 fence: user actions (add binding, toggle, undo, import,
;   apply) reach this WITHOUT the startup gate - a Hotkey() call here
;   would escalate to the invisible polkit prompt exactly like the
;   startup freeze did (first input operation, prompt allowed; see
;   docs/KNOWN-ISSUES.md #28/#29). Cached check, so free at runtime.
EnsureVariant(key, scope) {
    if LinuxHotkeysBlocked() {
        SetStatus("Global hotkeys are disabled - input not authorized (see error log)")
        return
    }
    vkey := key "|" scope
    if App.ActiveHotkeys.Has(vkey)
        return
    fn := BindingDispatch.Bind(key, scope)
    App.ActiveHotkeys[vkey] := fn
    ; * the interception type comes from the effective binding
    icp := EffectiveBindingIcp(key, scope)
    App.VariantIcp[vkey] := icp
    ; ! the HotIf criterion is set explicitly and reset after: a
    ;   leaked criterion would register the NEXT variant under the
    ;   wrong window rule (facts 3f thread gotcha) - same pattern at
    ;   every other Hotkey()/Hotstring() registration site
    if (scope != "")
        HotIfWinActive(scope)
    else
        HotIf()
    try Hotkey(HkVariantName(key, icp), fn, "On")
    catch as Err {
        LogError("register hotkey " key ": " Err.Message)
        SetStatus("Hotkey registration failed for " key " - see error log")
    }
    HotIf()
    EnsureUpVariant(key, scope, icp)
}

; Variant On/Off follows whether ANY enabled binding exists for the
; Key+Scope. The dispatcher itself re-checks at fire time, so a
; missed transition degrades to a no-op instead of a wrong fire.
; Blank action keeps the dispatcher callback untouched (facts 3e).
ReconcileVariant(key, scope) {
    vkey := key "|" scope
    if !App.ActiveHotkeys.Has(vkey)
        return
    anyEnabled := false
    for , b in ActiveProfileMap() {
        if (b["Key"] = key && b["Scope"] = scope && b["Enabled"]) {
            anyEnabled := true
            break
        }
    }
    effIcp := EffectiveBindingIcp(key, scope)
    curIcp := App.VariantIcp.Has(vkey) ? App.VariantIcp[vkey] : ""
    if (scope != "")
        HotIfWinActive(scope)
    else
        HotIf()
    if (curIcp != effIcp) {
        ; * the interception type follows the effective binding - a
        ;   change is the ONE case that re-registers the variant name
        if (curIcp != "") {
            try Hotkey(HkVariantName(key, curIcp), , "Off")
            catch as ErrO {
                LogError("retire variant " key " (" curIcp "): " ErrO.Message)
            }
        }
        try Hotkey(HkVariantName(key, effIcp), App.ActiveHotkeys[vkey], anyEnabled ? "On" : "Off")
        catch as Err {
            LogError("re-register variant " key ": " Err.Message)
        }
        App.VariantIcp[vkey] := effIcp
    } else {
        try Hotkey(HkVariantName(key, curIcp), , anyEnabled ? "On" : "Off")
        catch as Err {
            LogError((anyEnabled ? "enable" : "disable") " hotkey " key ": " Err.Message)
        }
    }
    HotIf()
    EnsureUpVariant(key, scope, effIcp)
}

; The dispatcher: resolve the effective binding and invoke its
; worker. Called by the hotkey variant on every trigger.
BindingDispatch(key, scope, *) {
    id := EffectiveBindingId(key, scope)
    if (id = "")
        return
    b := GetBinding(id)
    if !IsObject(b)
        return
    if (b["Type"] = "cmd")
        BindCmd(id)
    else
        BindKey(id)
}

; * Highest-Seq enabled binding for a Key+Scope ("later wins") -
;   resolved at FIRE time, so add/delete/toggle never needs to
;   re-register the variant.
EffectiveBindingId(key, scope) {
    best := "", bestSeq := -1
    for id, b in ActiveProfileMap() {
        if (b["Key"] = key && b["Scope"] = scope && b["Enabled"] && b["Seq"] > bestSeq) {
            best := id
            bestSeq := b["Seq"]
        }
    }
    return best
}

; Interception type of a binding ("" for legacy maps without the field).
BindingIcp(b) {
    return (IsObject(b) && b.Has("Icp")) ? b["Icp"] : ""
}

; Per-remap Send mode ("" when absent or Advanced mode never used).
BindingSendMode(b) {
    return (IsObject(b) && b.Has("SendMode")) ? b["SendMode"] : ""
}

; Effective interception type = the effective ("later wins") binding's.
EffectiveBindingIcp(key, scope) {
    id := EffectiveBindingId(key, scope)
    if (id = "")
        return ""
    return BindingIcp(GetBinding(id))
}

; Turn off every registered variant of the active profile.
; ! Keys are snapshotted before iterating: deleting from a Map
;   while enumerating it skips entries (BUG-05). TargetError is
;   expected and logged only (facts 3b). Exception-safe by design.
UnregisterAllHotkeys() {
    vkeys := []
    for vkey, fn in App.ActiveHotkeys
        vkeys.Push(vkey)
    for , vkey in vkeys {
        parts := StrSplit(vkey, "|", , 2)
        key := parts[1]
        scope := parts.Length > 1 ? parts[2] : ""
        if (scope != "")
            HotIfWinActive(scope)
        else
            HotIf()
        try Hotkey(HkVariantName(key, App.VariantIcp.Has(vkey) ? App.VariantIcp[vkey] : ""), , "Off")
        catch TargetError {
            LogError("unregister: no variant for " key)
        }
        catch as Err {
            LogError("unregister " key ": " Err.Message)
        }
        HotIf()
    }
    App.ActiveHotkeys.Clear()
    ; "key up" variants (release-trigger macros)
    ukeys := []
    for vkey, fn in App.UpHotkeys
        ukeys.Push(vkey)
    for , vkey in ukeys {
        parts := StrSplit(vkey, "|", , 2)
        key := parts[1]
        scope := parts.Length > 1 ? parts[2] : ""
        if (scope != "")
            HotIfWinActive(scope)
        else
            HotIf()
        try Hotkey(HkVariantName(key, App.VariantIcp.Has(vkey) ? App.VariantIcp[vkey] : "") " up", , "Off")
        catch TargetError {
        }
        catch as Err {
            LogError("unregister up " key ": " Err.Message)
        }
        HotIf()
    }
    App.UpHotkeys.Clear()
    App.VariantIcp.Clear()
    ; hotstring triggers
    hids := []
    for id, fn in App.Hotstrings
        hids.Push(id)
    for , id in hids {
        b := GetBinding(id)
        if !IsObject(b)
            continue
        if (b["Scope"] != "")
            HotIfWinActive(b["Scope"])
        else
            HotIf()
        try Hotstring(SubStr(b["Key"], 4), , "Off")
        catch as ErrH {
            LogError("unregister hotstring: " ErrH.Message)
        }
        HotIf()
    }
    App.Hotstrings.Clear()
}

; Register one variant per unique Key+Scope present in the active
; profile; On/Off reconciled from the bindings afterwards.
RegisterAllHotkeys() {
    if (App.Suspended)
        return   ; * suspended: triggers stay down; UnsuspendTriggers() re-registers
    if LinuxHotkeysBlocked()
        return   ; ! no keysharp-input: global registration would deadlock/warn (see probe above)
    App.ActiveHotkeys.Clear()
    App.Hotstrings.Clear()
    for id, b in ActiveProfileMap() {
        if (SubStr(b["Key"], 1, 3) = "hs:") {
            if (b["Enabled"])
                RegisterHotstringBinding(id, b["Key"], b["Scope"])
        } else if (SubStr(b["Key"], 1, 3) != "px:") {
            EnsureVariant(b["Key"], b["Scope"])
        }
    }
    for , b in ActiveProfileMap() {
        if (SubStr(b["Key"], 1, 3) != "hs:" && SubStr(b["Key"], 1, 3) != "px:")
            ReconcileVariant(b["Key"], b["Scope"])
    }
}

; Flip a binding's Enabled flag and reconcile the variant.
SetBindingEnabled(id, on) {
    b := GetBinding(id)
    if !IsObject(b)
        return
    b["Enabled"] := on ? true : false
    if (SubStr(b["Key"], 1, 3) = "hs:") {
        if (on && !App.Hotstrings.Has(id))
            RegisterHotstringBinding(id, b["Key"], b["Scope"])
        else if (App.Hotstrings.Has(id)) {
            if (b["Scope"] != "")
                HotIfWinActive(b["Scope"])
            else
                HotIf()
            try Hotstring(SubStr(b["Key"], 4), , on ? "On" : "Off")
            catch as ErrH {
                LogError("toggle hotstring: " ErrH.Message)
            }
            HotIf()
        }
    } else if (SubStr(b["Key"], 1, 3) = "px:") {
        RebuildPixelWatchers()   ; watcher list respects Enabled
    } else {
        ReconcileVariant(b["Key"], b["Scope"])
    }
    SetDirty()
}

; Delete a binding; the variant is reconciled - if an enabled
; survivor with the same Key+Scope remains, the dispatcher falls
; back to it IMMEDIATELY (no callback swap, no portal round-trip).
RemoveBinding(id) {
    profile := ActiveProfileMap()
    if !profile.Has(id)
        return
    b := profile[id]
    profile.Delete(id)
    if (SubStr(b["Key"], 1, 3) = "hs:") {
        if (b["Scope"] != "")
            HotIfWinActive(b["Scope"])
        else
            HotIf()
        try Hotstring(SubStr(b["Key"], 4), , "Off")
        catch as ErrH {
            LogError("unregister hotstring: " ErrH.Message)
        }
        HotIf()
        if App.Hotstrings.Has(id)
            App.Hotstrings.Delete(id)
    } else if (SubStr(b["Key"], 1, 3) = "px:") {
        RebuildPixelWatchers()
    }
    ReconcileVariant(b["Key"], b["Scope"])
}

; Translate a key-binding action into its Send string (design
; section 3 output grammar; fixes the "!Tab 2" defect):
; 1. repeat form  "mods KEY count"  ->  "mods{KEY count}"
; 2. single-key   "modsKEY"         ->  "mods{KEY}"
; 3. anything else is a macro string, sent as-is.
; Braces around a repeat-form base key are stripped first so both
; "Tab 2" and "{Tab} 2" produce "{Tab 2}". Modifiers always stay
; inside the SAME Send string (facts R3).
; * True when an output base names a real key: a single character or
; * a known multi-char key name (KEY_LIST). Anything else ("zx",
; * "hello") is MACRO TEXT - brace-wrapping it produced "{zx}", which
; * Send rejects behind the catch (user report: 1:N remaps and
; * single-word macros parsed but never executed).
ValidOutputKey(base) {
    if (StrLen(base) = 1)
        return true
    return App.ValidKeys.Has(StrUpper(base))
}

BuildKeyOutput(action) {
    if RegExMatch(action, "^([\^!+#]*)(\{[^}]+\}|[A-Za-z0-9_]+)[ ]+(\d+)$", &m) {
        base := RegExReplace(m[2], "^\{|\}$", "")
        if ValidOutputKey(base)
            return m[1] "{" base " " m[3] "}"
        return action   ; repeat form over macro text: send literally
    }
    if RegExMatch(action, "^([\^!+#]*)(\w+)$", &m) {
        if ValidOutputKey(m[2])
            return m[1] "{" m[2] "}"
    }
    return action   ; macro string ("zx"): sent as-is, key by key
}

; Command dispatch (feature 7). "&" runs via the shell selected in
; Settings from the detected list (bash commands are syntax-checked
; first - see RunViaShell); ">" sends; "@" runs a temporary AHK
; script (guarded by A_IsCompiled per facts 19a); doubled prefixes
; escape; anything else runs hidden through the selected shell
; (Keysharp divergence - cmd.exe is not assumed off-Windows).
BindCmd(id, *) {
    b := GetBinding(id)
    if !IsObject(b)
        return
    payload := b["Action"]
    if (payload = "")
        return
    if (SubStr(payload, 1, 6) = "macro:") {
        ; macro-library references on command-surface triggers
        ; (hotstrings / pixel bindings) replay through the key path
        BindKey(id)
        return
    }
    try {
        if (SubStr(payload, 1, 2) = "&&" || SubStr(payload, 1, 2) = ">>" || SubStr(payload, 1, 2) = "@@") {
            ; doubled prefix: strip one char and run through the
            ; selected shell - the default handler off-Windows (final
            ; review F2: the old hardcoded A_ComSpec broke the
            ; documented escape hatch wherever cmd.exe is absent)
            RunViaShell(GetShellById(App.Settings["ShellCmd"]), SubStr(payload, 2), "Hide")
            return
        }
        p := SubStr(payload, 1, 1)
        rest := SubStr(payload, 2)
        if (p = "&") {
            hidden := App.Settings["ShellHidden"] ? "Hide" : ""
            RunViaShell(GetShellById(App.Settings["ShellCmd"]), rest, hidden)
            return
        }
        if (p = ">") {
            Send(rest)
            return
        }
        if (p = "@") {
            if (A_IsCompiled) {
                LogError("@ prefix unavailable in a compiled build")
                SetStatus("@ expressions are not available in compiled builds")
                return
            }
            ahkPath := ""
            try ahkPath := A_AhkPath
            if (ahkPath = "") {
                ; uncompiled Keysharp runtimes may not expose A_AhkPath
                LogError("@ prefix unavailable: no interpreter path (A_AhkPath is empty)")
                SetStatus("@ expressions are unavailable - no interpreter path")
                return
            }
            ; per-process filename: no cross-process swap race, and the
            ; startup sweep below clears leftovers (security review F4).
            ; A_ScriptHwnd is unique per process and valid on every
            ; platform (unlike a PID variable, which v2.0 lacks).
            file := JoinPath(A_Temp, "ZxCMC_expr_" A_ScriptHwnd ".ahk")
            if FileExist(file)
                FileDelete(file)
            FileAppend(rest "`n", file, "UTF-8-RAW")

            ; per-process filename: no cross-process swap race, and the
            ; startup sweep below clears leftovers (security review F4).
            ; A_ScriptHwnd is unique per process and valid on every
            ; platform (unlike a PID variable, which v2.0 lacks).
            file := JoinPath(A_Temp, "ZxCMC_expr_" A_ScriptHwnd ".ahk")
            if FileExist(file)
                FileDelete(file)
            FileAppend(rest "`n", file, "UTF-8-RAW")
            Run('"' ahkPath '" "' file '"', , "Hide")
            return
        }
        ; Keysharp divergence: cmd.exe is not assumed to exist off
        ; Windows, so no-prefix commands run hidden through the
        ; selected shell (the GetShellById fallback is /bin/sh
        ; off-Windows).
        RunViaShell(GetShellById(App.Settings["ShellCmd"]), payload, "Hide")
    } catch as Err {
        LogError("command failed (" payload "): " Err.Message)
        SetStatus("Command failed - see error log")
    }
}

; Key-output dispatch with repeat-while-held support applied to
; all three grammar forms. The "$" prefix on every registered
; hotkey prevents our own Send from re-triggering (facts 3d).
; Resolve a key-binding action to its effective Send input.
; "macro:Name" references the global macro library (Macros tab):
; editing a macro updates every binding that references it.
; Returns "" when the reference is broken (reported, not fired).
ResolveKeyAction(action) {
    if (SubStr(action, 1, 6) = "macro:") {
        mname := SubStr(action, 7)
        if !App.MacroLib.Has(mname) {
            LogError("macro not found: '" mname "'")
            SetStatus("Macro '" mname "' not found - see error log")
            return ""
        }
        return App.MacroLib[mname]
    }
    return action
}

BindKey(id, *) {
    b := GetBinding(id)
    if !IsObject(b)
        return
    action := ResolveKeyAction(b["Action"])
    if (action = "")
        return
    if IsStructuredMacro(action) {
        ; structured (builder) macro: executor handles waits, loops,
        ; shell runs and mouse moves; trg:release fires via BindKeyUp
        hdr := ParseMacroHeader(action)
        if (hdr.Mode = "release" || hdr.Mode = "pixel")
            return   ; release fires via BindKeyUp; pixel via the watcher
        ; * advanced: the remap's Send mode wraps the whole macro
        smPrev := ApplySendMode(BindingSendMode(b))
        RunMacroSequence(action)
        if (hdr.Mode = "repeat") {
            if (hdr.Buf != 0)
                Sleep(hdr.Buf)
            baseBoundKey := RegExReplace(b["Key"], "[\^!+#*~\$]")
            while (baseBoundKey != "" && GetKeyState(baseBoundKey, "P")) {
                RunMacroSequence(action)
                if (hdr.Del != 0)
                    Sleep(hdr.Del)
            }
        }
        RestoreSendMode(smPrev)
        return
    }
    ; * advanced: the remap's Send mode wraps the output
    smPrev := ApplySendMode(BindingSendMode(b))
    sendStr := BuildKeyOutput(action)
    try Send(sendStr)
    catch as Err {
        LogError("send failed (" action "): " Err.Message)
        RestoreSendMode(smPrev)
        return
    }
    if (App.Settings["DoRepeatOutputs"]) {
        try {
            if (App.Settings["RepeatBuffer"] != 0)
                Sleep(App.Settings["RepeatBuffer"])
            baseBoundKey := RegExReplace(b["Key"], "[\^!+#*~\$]")
            if (baseBoundKey != "") {
                while GetKeyState(baseBoundKey, "P") {
                    Send(sendStr)
                    if (App.Settings["RepeatDelay"] != 0)
                        Sleep(App.Settings["RepeatDelay"])
                }
            }
        } catch as Err {
            LogError("repeat failed (" action "): " Err.Message)
        }
    }
    RestoreSendMode(smPrev)
}

; F1 global toggle + Del / Ctrl+Z scoped to the main window.
; Registered ONCE at startup, never inside UnregisterAllHotkeys
; (that function only manages App.ActiveHotkeys binding callbacks).
RegisterAppHotkeys() {
    if LinuxHotkeysBlocked()
        return
    HotIf()
    try Hotkey(HkName("F1"), ToggleGui)
    catch as Err {
        LogError("F1 hotkey: " Err.Message)
    }
    RegisterUiKeybinds()
    HotIfWinActive(App.Title)
    try Hotkey(HkName("Del"), LvDelete)
    catch as Err {
        LogError("Del hotkey: " Err.Message)
    }
    try Hotkey(HkName("^z"), LvUndo)
    catch as Err {
        LogError("^z hotkey: " Err.Message)
    }
    HotIf()
}

; =============================================================
; 7d. UI-function keybinds + capability gate (userbase requests)
;
; - Settings tab can assign GLOBAL hotkeys to basic UI functions:
;   Suspend/unsuspend, hide/show UI, record macro, profile switcher
;   popup and Exit. On apply, conflicts against existing profile
;   bindings are resolved explicitly: a warning lists the affected
;   profiles and on confirmation the UI bind WINS - conflicting
;   bindings are disabled (even enabled ones) in EVERY profile.
; - Optional per-function SoundBeep feedback (UiSounds toggle): every
;   function has its own pitch, and hide/show beep DIFFERENTLY even
;   though they share one keybind (the sound tells you which half
;   fired without looking at the screen).
; - No capability probe here: the UI-keybind variants are registered
;   through RegisterAppHotkeys, which is gated by
;   LinuxHotkeysBlocked() - the deterministic RequestCapabilities
;   gate (see that function and the header import note) keeps every
;   interactive-authorization escalation off the GUI thread.
; =============================================================

; The five bindable UI functions: [settingsKey, caption]. Single
; source for the Settings rows, the dispatcher and the docs.
UiKeyFuncs() {
    ; per entry: setting name, long caption (status messages), short
    ; caption (Settings-tab label - must fit the 195px label column)
    return [
        ["UiKeySuspend", "Suspend / unsuspend triggers", "Suspend / unsuspend"],
        ["UiKeyHideShow", "Hide / show the main window", "Hide / show window"],
        ["UiKeyRecord", "Start / stop macro recording", "Record macro"],
        ["UiKeyProfiles", "Open the profile switcher", "Profile switcher"],
        ["UiKeyExit", "Exit ZxCMC", "Exit"]
    ]
}

; Short Settings-tab caption for a UI-function keybind row.
UiKeyShort(setting) {
    for , def in UiKeyFuncs() {
        if (def[1] = setting)
            return def[3]
    }
    return setting
}

UiKeyCaption(setting) {
    for , def in UiKeyFuncs() {
        if (def[1] = setting)
            return "Keybind: " def[2]
    }
    return setting
}

; One Settings row (single column of the Settings tab, v0.2.6):
; short caption + hotkey Edit (applies live on change) + Clear
; button. Called from BuildMainGui (Settings tab).
UiKeySettingsRow(g, setting, row) {
    g.Add("Text", XC(10) YC(row) " w195 h24 " TransOpt() "", UiKeyShort(setting))
    App.Ui[setting] := g.Add("Edit", XC(210) YC(row + 2) " w110 h22 " EditColors(), App.Settings[setting])
    ; * v0.2.8 (user report: End/Tab/Home could not be typed, and a
    ;   test "D" bind was never freed): the field committed on EVERY
    ;   keystroke. Typing a multi-character key name was impossible -
    ;   "E" applied as the hotkey E, then "EN" was invalid and the
    ;   handler RESET the field text, eating the N. Commit on
    ;   LoseFocus instead: type freely (End, Tab, Home, ^!s, ...),
    ;   the value is normalized and applied when the field loses
    ;   focus (including when Clear is clicked). Keysharp 0.0.0.19
    ;   supports the LoseFocus event on Edit controls.
    App.Ui[setting].OnEvent("LoseFocus", OnUiKeyCommit)
    App.Ui[setting "Clr"] := g.Add("Button", XC(326) YC(row) " w66 h28" BtnBg(), "Clear")
    App.Ui[setting "Clr"].OnEvent("Click", OnUiKeyClear)
}

; Register every configured UI-function hotkey (global scope).
; Called from RegisterAppHotkeys() so the binds survive every
; re-registration pass (startup, profile switch, undo, load).
; * v0.2.8 (user report): Hotkey() creates or updates a hotkey but
;   NEVER removes one - a cleared or changed UI keybind kept its old
;   hook alive (a test "D" bind kept intercepting D after Clear).
;   The names registered by the previous pass are tracked in a
;   static Map; every name that is no longer configured is disabled
;   with Hotkey(name, , "Off") - a disabled hook hotkey passes the
;   key through. Must run even when the current set is empty.
RegisterUiKeybinds() {
    static registered := ""
    desired := Map()
    for , def in UiKeyFuncs() {
        key := Trim(App.Settings[def[1]])
        if (key = "")
            continue
        desired[HkName(key)] := true
    }
    if IsObject(registered) {
        for name, _ in registered {
            if !desired.Has(name)
                try Hotkey(name, , "Off")
        }
    }
    for name, _ in desired {
        try Hotkey(name, UiKeyDispatch)
        catch as Err {
            LogError("UI keybind '" name "': " Err.Message)
            SetStatus("UI keybind '" name "' is not a valid hotkey")
        }
    }
    registered := desired
}

; One shared dispatcher: match A_ThisHotkey against the configured
; names. (Per-key closures over loop variables are a classic trap -
; the explicit table walk is boring and correct.)
UiKeyDispatch(*) {
    hk := A_ThisHotkey
    for , def in UiKeyFuncs() {
        key := Trim(App.Settings[def[1]])
        if (key != "" && (hk = key || hk = HkName(key))) {
            UiKeyRun(def[1])
            return
        }
    }
}

; Execute one UI function: sound first, then the action.
UiKeyRun(setting) {
    switch setting {
        case "UiKeySuspend":
            ; ! suspend and unsuspend beep differently ON PURPOSE (same
            ;   keybind, two sounds - low = suspending, high = unsuspending),
            ;   mirroring the hide/show convention (v0.2.10 user request:
            ;   one pitch for both halves made the state unrecognizable).
            UiSound(App.Suspended ? 1000 : 400, 150)
            ToggleSuspendBtn()
        case "UiKeyHideShow":
            ; ! hide and show beep differently ON PURPOSE (same keybind,
            ;   two sounds - low = hiding, high = showing).
            if (App.Settings["GuiVisible"]) {
                UiSound(400, 150)
                HideGui()
            } else {
                UiSound(1000, 150)
                ToggleGui()
            }
        case "UiKeyRecord":
            UiSound(1200, 90)
            RecordMacroFlow()
        case "UiKeyProfiles":
            UiSound(820, 110)
            ShowProfilePopup()
        case "UiKeyExit":
            UiSound(300, 280)
            DoExit()
    }
}

; One gated beep helper: SoundBeep is a Windows console API; off-
; Windows the runtime may not implement it, so every call is swallowed.
UiSound(freq, dur) {
    if (!App.Settings["UiSounds"])
        return
    try SoundBeep(freq, dur)
}

; Settings row: UI keybind sound effects toggle (row-7 pattern).
ToggleUiSounds(*) {
    App.Settings["UiSounds"] := App.Settings["UiSounds"] ? 0 : 1
    if App.Ui.Has("UiSoundsBtn")
        App.Ui["UiSoundsBtn"].Text := App.Settings["UiSounds"] ? "Disable" : "Enable"
    SaveSettings()
    SetStatus(App.Settings["UiSounds"] ? "UI keybind sounds: on" : "UI keybind sounds: off")
}

; Settings keybind Edit committed (lost focus): normalize,
; conflict-check, apply. Only acts when the text differs from the
; stored setting, so merely tabbing through the fields is a no-op.
OnUiKeyCommit(ctrl, *) {
    for , def in UiKeyFuncs() {
        if (App.Ui.Has(def[1]) && App.Ui[def[1]] = ctrl) {
            raw := ""
            try raw := Trim(ctrl.Text)
            if (raw != Trim(App.Settings[def[1]]))
                ApplyUiKey(def[1])
            return
        }
    }
}

OnUiKeyClear(btn, *) {
    for , def in UiKeyFuncs() {
        if (App.Ui.Has(def[1] "Clr") && App.Ui[def[1] "Clr"] = btn) {
            try App.Ui[def[1]].Text := ""
            ApplyUiKey(def[1])
            return
        }
    }
}

ApplyUiKey(setting) {
    if !App.Ui.Has(setting)
        return
    raw := Trim(App.Ui[setting].Text)
    if (raw = "") {
        App.Settings[setting] := ""
        SaveSettings()
        RegisterAppHotkeys()   ; re-registers the remaining UI binds
        SetStatus("UI keybind cleared: " UiKeyCaption(setting))
        return
    }
    key := NormalizeKey(raw)
    if (key = "") {
        SetStatus("'" raw "' is not a valid hotkey - not applied")
        try App.Ui[setting].Text := App.Settings[setting]
        return
    }
    ; conflict check: same normalized key, global scope (UI binds are
    ; global), ANY profile, regardless of Enabled - the UI bind wins
    ; and the losers are disabled so they cannot resurface silently.
    conflicts := UiKeyConflicts(key)
    if (conflicts.Count > 0) {
        plist := ""
        total := 0
        for pname, n in conflicts {
            plist .= (plist = "" ? "" : ", ") pname " (" n ")"
            total += n
        }
        ans := MsgBox("The hotkey " key " is already used by " total " binding(s) in profile(s): " plist ".`n`nApplying this UI keybind will DISABLE those binding(s) in every profile - the UI function takes precedence.`n`nApply anyway?", App.Name, "YesNo Icon! Default2")
        if (ans != "Yes") {
            try App.Ui[setting].Text := App.Settings[setting]
            SetStatus("UI keybind not applied")
            return
        }
        UiKeyDisableConflicts(key)
    }
    App.Settings[setting] := key
    SaveSettings()
    RegisterAppHotkeys()
    try App.Ui[setting].Text := key   ; show the canonical normalized form
    SetStatus("UI keybind " key " applied" (conflicts.Count > 0 ? " - conflicting bindings disabled" : ""))
}

; Profile bindings conflicting with a proposed UI keybind: same
; normalized key at global scope, hotkey-triggered only (hotstring/
; pixel triggers never sit on a global hotkey). Returns
; Map(profileName -> matching binding count).
UiKeyConflicts(key) {
    hits := Map()
    for pname, profile in App.Profiles {
        n := 0
        for id, b in profile {
            k := b["Key"]
            if (SubStr(k, 1, 3) = "hs:" || SubStr(k, 1, 3) = "px:")
                continue
            if (k = key && b["Scope"] = "")
                n++
        }
        if (n > 0)
            hits[pname] := n
    }
    return hits
}

; The override half of the conflict resolution: disable every
; conflicting binding in EVERY profile (not just the active one) so
; a later profile switch cannot resurrect the collision.
UiKeyDisableConflicts(key) {
    for pname, profile in App.Profiles {
        for id, b in profile {
            k := b["Key"]
            if (SubStr(k, 1, 3) = "hs:" || SubStr(k, 1, 3) = "px:")
                continue
            if (k = key && b["Scope"] = "")
                b["Enabled"] := false
        }
    }
    RegisterAllHotkeys()   ; reconcile the active profile immediately
    SetDirty()
    RefreshGuiData()
}

; Profile quick-switch popup (UI-keybind feature): a small
; always-on-top window with one button per profile - click and the
; profile hotswaps. Rebuilt on every show so the button list always
; matches the current profile set.
ShowProfilePopup() {
    ; * toggle (v0.2.10 user request): pressing the hotkey while the
    ;   popup is already open CLOSES it instead of rebuilding it -
    ;   ProfilePopHide resets App.ProfilePop, so a closed popup never
    ;   blocks the next open.
    if IsObject(App.ProfilePop) {
        ProfilePopHide()
        return
    }
    names := []
    for name, profile in App.Profiles
        names.Push(name)
    g := Gui("+AlwaysOnTop -MaximizeBox +OwnDialogs", App.Name " - Switch profile")
    App.ProfilePop := g
    SetWinBg(g)
    ThemedFont(g, "s10 c" App.Theme["Text"])
    g.Add("Text", "x12 y10 w216 h22 " TransOpt() "", "Active: " App.ActiveProfile)
    y := 40
    for , name in names {
        b := g.Add("Button", "x12 y" y " w216 h30" (name = App.ActiveProfile ? " Default" : "") BtnBg(), name)
        b.OnEvent("Click", ProfilePopSwitch)
        y += 36
    }
    g.OnEvent("Escape", (*) => ProfilePopHide())
    g.OnEvent("Close", (*) => ProfilePopHide())
    g.Show("w240 h" (y + 4))
}

ProfilePopSwitch(btn, *) {
    name := btn.Text
    ProfilePopHide()
    SwitchProfile(name)
}

ProfilePopHide(*) {
    if IsObject(App.ProfilePop) {
        try App.ProfilePop.Destroy()
        App.ProfilePop := 0
    }
}

; =============================================================
; 7e. TGM import - TGMacro project file interpreter (user request)
;
; Translates TGMacro exported project files (.tgmacroproj / .tgm)
; into ZxCMC remaps and macro-library entries. Two source format
; generations are understood:
;   v2.x (the DataContractJsonSerializer format of the public
;         TGMacro repository): {"FileType":"TGMacro Project",
;         "Macros":[{"Name":..,"Trigger":{...},"Actions":[...]}]}
;   v3.x (the compact format, e.g. FileType "TGM Gaming Macro
;         Project (TGMacro)", Version 3.051):
;         {"Macros":[{"MacroName":..,"TriggerType":..,
;         "TriggerMethod":..,"TriggerKey":..,"Actions":[...]}]}
; Shared TGMacro enum values (TGMacro/Enums + CSInputs):
;   ActionTypes        0=MoveMouse 1=MouseButton 2=KeyboardKey 3=Wait 4=Text
;   KeyPressMethods    0=Press 1=Down 2=Up
;   TriggerTypes       0=Mouse 1=Keyboard 2=Pixel
;   TriggerKeyMethods  0=Press 1=Hold 2=Toggle
;   ColorTriggerMethods 0=ColorMatches 1=ColorNotMatches
;   MouseKeys          1=Left 4=Right 16=Middle 64=XButton1 256=XButton2
; TGMacro fires keyboard/mouse triggers on the SECONDARY key
; (KeyboardKey / MouseKey / v3 TriggerKey), optionally gated by a
; HELD primary key (MasterKey) - a modifier primary maps onto an
; AHK hotkey modifier prefix.
; Translation rules (user-confirmed):
;   - a macro made ONLY of whole-key presses with no waits under a
;     press/toggle trigger becomes a 1:N remap (trigger -> the
;     concatenated output keys)
;   - everything else becomes a structured macro sequence
;     (trg:/kp:/kd:/ku:/w:/mm:/snd: tokens) referenced by a
;     macro:Name remap; pixel-triggered macros become macro-library
;     entries carrying a px: token (the pixel watcher arms them)
;   - Hold triggers -> trg:repeat; Toggle triggers -> press + note
;   - Enable=0 and trigger conflicts import with the binding
;     DISABLED - nothing is silently dropped
; =============================================================

; --- minimal JSON reader (TGMacro project files are plain JSON) ---

TgmJsonParse(s) {
    s := Trim(s)
    if (SubStr(s, 1, 1) = Chr(0xFEFF))
        s := SubStr(s, 2)
    pos := 1
    val := TgmJsonVal(s, &pos)
    n := StrLen(s)
    while (pos <= n) {
        c := SubStr(s, pos, 1)
        if (c = " " || c = "`t" || c = "`r" || c = "`n")
            pos++
        else
            throw Error("unexpected data at offset " pos)
    }
    return val
}

TgmJsonVal(s, &pos) {
    n := StrLen(s)
    while (pos <= n) {
        c := SubStr(s, pos, 1)
        if (c = " " || c = "`t" || c = "`r" || c = "`n") {
            pos++
            continue
        }
        if (c = "{")
            return TgmJsonObj(s, &pos)
        if (c = "[")
            return TgmJsonArr(s, &pos)
        if (c = "`"")
            return TgmJsonStr(s, &pos)
        ca := Ord(c)
        if (c = "-" || (ca >= 48 && ca <= 57))
            return TgmJsonNum(s, &pos)
        if (SubStr(s, pos, 4) = "true") {
            pos += 4
            return true
        }
        if (SubStr(s, pos, 5) = "false") {
            pos += 5
            return false
        }
        if (SubStr(s, pos, 4) = "null") {
            pos += 4
            return ""
        }
        throw Error("unexpected character '" c "' at offset " pos)
    }
    throw Error("unexpected end of input")
}

TgmJsonObj(s, &pos) {
    obj := Map()
    pos++                       ; consume {
    n := StrLen(s)
    TgmJsonSkipWs(s, &pos)
    if (pos <= n && SubStr(s, pos, 1) = "}") {
        pos++
        return obj
    }
    Loop {
        TgmJsonSkipWs(s, &pos)
        if (pos > n || SubStr(s, pos, 1) != "`"")
            throw Error("expected key at offset " pos)
        key := TgmJsonStr(s, &pos)
        TgmJsonSkipWs(s, &pos)
        if (pos > n || SubStr(s, pos, 1) != ":")
            throw Error("expected ':' at offset " pos)
        pos++
        obj[key] := TgmJsonVal(s, &pos)
        TgmJsonSkipWs(s, &pos)
        if (pos > n)
            throw Error("unterminated object")
        c := SubStr(s, pos, 1)
        pos++
        if (c = "}")
            return obj
        if (c != ",")
            throw Error("expected ',' or '}' at offset " (pos - 1))
    }
}

TgmJsonArr(s, &pos) {
    arr := []
    pos++                       ; consume [
    n := StrLen(s)
    TgmJsonSkipWs(s, &pos)
    if (pos <= n && SubStr(s, pos, 1) = "]") {
        pos++
        return arr
    }
    Loop {
        arr.Push(TgmJsonVal(s, &pos))
        TgmJsonSkipWs(s, &pos)
        if (pos > n)
            throw Error("unterminated array")
        c := SubStr(s, pos, 1)
        pos++
        if (c = "]")
            return arr
        if (c != ",")
            throw Error("expected ',' or ']' at offset " (pos - 1))
    }
}

TgmJsonSkipWs(s, &pos) {
    n := StrLen(s)
    while (pos <= n) {
        c := SubStr(s, pos, 1)
        if (c = " " || c = "`t" || c = "`r" || c = "`n")
            pos++
        else
            break
    }
}

TgmJsonStr(s, &pos) {
    pos++                       ; consume the opening quote
    out := ""
    n := StrLen(s)
    Loop {
        if (pos > n)
            throw Error("unterminated string")
        c := SubStr(s, pos, 1)
        pos++
        if (c = "`"")
            return out
        if (c != "`"") {
            out .= c
            continue
        }
        if (pos > n)
            throw Error("unterminated escape")
        e := SubStr(s, pos, 1)
        pos++
        switch e {
            case "`"":
                out .= "`""
            case "\":
                out .= "\"
            case "/":
                out .= "/"
            case "b":
                out .= Chr(8)
            case "f":
                out .= Chr(12)
            case "n":
                out .= "`n"
            case "r":
                out .= "`r"
            case "t":
                out .= "`t"
            case "u":
                if (pos + 3 > n)
                    throw Error("bad unicode escape")
                code := Integer("0x" SubStr(s, pos, 4))
                pos += 4
                ; surrogate pair -> one code point
                if (code >= 0xD800 && code <= 0xDBFF && pos + 5 <= n && SubStr(s, pos, 1) = "\" && SubStr(s, pos + 1, 1) = "u") {
                    lo := Integer("0x" SubStr(s, pos + 2, 4))
                    if (lo >= 0xDC00 && lo <= 0xDFFF) {
                        code := 0x10000 + ((code - 0xD800) << 10) + (lo - 0xDC00)
                        pos += 6
                    }
                }
                out .= Chr(code)
            default:
                throw Error("bad escape character '" e "'")
        }
    }
}

TgmJsonNum(s, &pos) {
    n := StrLen(s)
    start := pos
    if (SubStr(s, pos, 1) = "-")
        pos++
    dot := false
    exp := false
    while (pos <= n) {
        c := SubStr(s, pos, 1)
        ca := Ord(c)
        if (ca >= 48 && ca <= 57) {
            pos++
        } else if (c = "." && !dot) {
            dot := true
            pos++
        } else if ((c = "e" || c = "E") && !exp) {
            exp := true
            pos++
            if (pos <= n && (SubStr(s, pos, 1) = "-" || SubStr(s, pos, 1) = "+"))
                pos++
        } else {
            break
        }
    }
    lit := SubStr(s, start, pos - start)
    if (lit = "" || lit = "-")
        throw Error("bad number at offset " start)
    return (dot || exp) ? Number(lit) : Integer(lit)
}

; --- key-code translation tables ---

; Virtual-key / CSInputs keyboard code -> AHK key name. Letters and
; digits are computed; everything else is a table. OEM punctuation
; follows the US layout (TGMacro records virtual keys, so punctuation
; names are layout-dependent - documented in docs/USAGE.md).
TgmVkName(vk) {
    static m := 0
    if !IsObject(m) {
        m := Map(
            8, "Backspace", 9, "Tab", 12, "Clear", 13, "Enter",
            19, "Pause", 20, "CapsLock", 27, "Escape", 32, "Space",
            33, "PgUp", 34, "PgDn", 35, "End", 36, "Home",
            37, "Left", 38, "Up", 39, "Right", 40, "Down",
            44, "PrintScreen", 45, "Insert", 46, "Delete",
            91, "LWin", 92, "RWin", 93, "AppsKey",
            96, "Numpad0", 97, "Numpad1", 98, "Numpad2", 99, "Numpad3",
            100, "Numpad4", 101, "Numpad5", 102, "Numpad6", 103, "Numpad7",
            104, "Numpad8", 105, "Numpad9",
            106, "NumpadMult", 107, "NumpadAdd", 109, "NumpadSub",
            110, "NumpadDot", 111, "NumpadDiv",
            144, "NumLock", 145, "ScrollLock",
            160, "LShift", 161, "RShift", 162, "LControl", 163, "RControl",
            164, "LAlt", 165, "RAlt",
            186, ";", 187, "=", 188, ",", 189, "-", 190, ".", 191, "/",
            192, "``", 219, "[", 220, "\", 221, "]", 222, "'"
        )
        Loop 24
            m[111 + A_Index] := "F" A_Index    ; 0x70..0x87 = F1..F24
    }
    if (vk >= 48 && vk <= 57)
        return Chr(vk)
    if (vk >= 65 && vk <= 90)
        return Chr(vk)
    if m.Has(vk)
        return m[vk]
    return ""
}

; CSInputs MouseKeys -> AHK mouse button names. The wheel codes can
; only be SENT (kp:WheelUp etc.), never bound as triggers.
TgmMouseName(mk) {
    static m := 0
    if !IsObject(m) {
        m := Map(1, "LButton", 4, "RButton", 16, "MButton", 64, "XButton1"
            , 256, "XButton2", 3931, "WheelUp", 3932, "WheelDown"
            , 3921, "WheelLeft", 3922, "WheelRight")
    }
    if m.Has(mk)
        return m[mk]
    return ""
}

; VK -> AHK modifier symbol when the code IS a modifier (TGMacro's
; "primary key must be held" gate maps onto hotkey modifiers).
TgmVkModifier(vk) {
    static m := 0
    if !IsObject(m) {
        m := Map(16, "+", 160, "+", 161, "+", 17, "^", 162, "^", 163, "^"
            , 18, "!", 164, "!", 165, "!", 91, "#", 92, "#")
    }
    if m.Has(vk)
        return m[vk]
    return ""
}

TgmAsText(v) {
    return IsObject(v) ? "" : "" v
}

TgmAsBool(v) {
    return (v = true || v = 1)
}

; --- file -> normalized records ---

; Read a TGMacro project and normalize BOTH format generations into
; one internal record shape:
;   {Name, TrigKind: "keyboard"|"mouse"|"pixel", TrigKey, TrigPrimary,
;    TrigMethod, Enabled, Pixel: {X,Y,Color,Mode}, Actions: [...]}
; Each action: {At, KeyMethod, Key, MouseKey, MousePos, MouseRel,
;               WaitMs, Text}
TgmParseProject(text) {
    obj := TgmJsonParse(text)
    if !IsObject(obj) || !obj.Has("Macros")
        throw Error("no Macros array found - not a TGMacro project file")
    macros := obj["Macros"]
    if !IsObject(macros)
        throw Error("the Macros member is not an array")
    res := {Ok: true, FileType: "?", Version: "?", Macros: []}
    if obj.Has("FileType")
        res.FileType := TgmAsText(obj["FileType"])
    if obj.Has("Version")
        res.Version := TgmAsText(obj["Version"])
    for , m in macros {
        if !IsObject(m)
            continue
        rec := {Name: "", TrigKind: "keyboard", TrigKey: 0, TrigPrimary: 0
            , TrigMethod: 0, Enabled: true, Pixel: 0, Actions: []}
        if (m.Has("MacroName")) {
            ; ---- v3.x compact format ----
            rec.Name := TgmAsText(m["MacroName"])
            tt := m.Has("TriggerType") ? m["TriggerType"] : 0
            rec.TrigMethod := m.Has("TriggerMethod") ? m["TriggerMethod"] : 0
            en := m.Has("Enable") ? m["Enable"] : (m.Has("MacroSettings") && IsObject(m["MacroSettings"]) && m["MacroSettings"].Has("Enable") ? m["MacroSettings"]["Enable"] : true)
            rec.Enabled := TgmAsBool(en)
            tk := m.Has("TriggerKey") ? m["TriggerKey"] : 0
            if (tt = 2) {
                rec.TrigKind := "pixel"
                rec.Pixel := TgmReadPixel(m)
            } else if (tt = 0) {
                rec.TrigKind := "mouse"
                rec.TrigKey := tk
            } else {
                rec.TrigKind := "keyboard"
                rec.TrigKey := tk
            }
            rec.Actions := TgmReadActions(m.Has("Actions") ? m["Actions"] : [], false)
        } else if (m.Has("Name")) {
            ; ---- v2.x DataContract format ----
            rec.Name := TgmAsText(m["Name"])
            trig := m.Has("Trigger") ? m["Trigger"] : 0
            tt := (IsObject(trig) && trig.Has("TriggerType")) ? trig["TriggerType"] : 1
            rec.TrigMethod := (IsObject(trig) && trig.Has("KeyPressMethod")) ? trig["KeyPressMethod"] : 0
            rec.Enabled := (IsObject(trig) && trig.Has("IsEnable")) ? TgmAsBool(trig["IsEnable"]) : true
            if (tt = 2) {
                rec.TrigKind := "pixel"
                rec.Pixel := TgmReadPixel(trig)
            } else if (tt = 0) {
                rec.TrigKind := "mouse"
                rec.TrigKey := (IsObject(trig) && trig.Has("MouseKey")) ? trig["MouseKey"] : 0
                rec.TrigPrimary := (IsObject(trig) && trig.Has("MasterKey")) ? trig["MasterKey"] : 0
            } else {
                rec.TrigKind := "keyboard"
                rec.TrigKey := (IsObject(trig) && trig.Has("KeyboardKey")) ? trig["KeyboardKey"] : 0
                rec.TrigPrimary := (IsObject(trig) && trig.Has("MasterKey")) ? trig["MasterKey"] : 0
            }
            rec.Actions := TgmReadActions(m.Has("Actions") ? m["Actions"] : [], true)
        } else {
            throw Error("unrecognized macro record (neither MacroName nor Name present)")
        }
        res.Macros.Push(rec)
    }
    return res
}

; Pixel trigger fields: v2.x carries PixelPosition {X,Y} and
; PixelColor {R,G,B} on the Trigger object; the v3.x pixel field
; names are not publicly documented, so the same names (plus the
; MousePos alias) are accepted there too.
TgmReadPixel(src) {
    px := {X: 0, Y: 0, Color: "000000", Mode: "to"}
    if !IsObject(src)
        return px
    pp := 0
    if (src.Has("PixelPosition") && IsObject(src["PixelPosition"]))
        pp := src["PixelPosition"]
    else if (src.Has("MousePos") && IsObject(src["MousePos"]))
        pp := src["MousePos"]
    if IsObject(pp) {
        if (pp.Has("X"))
            px.X := Integer(pp["X"])
        if (pp.Has("Y"))
            px.Y := Integer(pp["Y"])
    }
    pc := 0
    if (src.Has("PixelColor") && IsObject(src["PixelColor"]))
        pc := src["PixelColor"]
    if IsObject(pc) {
        r := pc.Has("R") ? Integer(pc["R"]) : 0
        g := pc.Has("G") ? Integer(pc["G"]) : 0
        b := pc.Has("B") ? Integer(pc["B"]) : 0
        px.Color := Format("{:02X}{:02X}{:02X}", r & 0xFF, g & 0xFF, b & 0xFF)
    }
    if (src.Has("IfMatches"))
        px.Mode := (src["IfMatches"] = 1) ? "from" : "to"
    return px
}

; Action records: v2.x uses KeyboardKeyCode / MouseKeyCode /
; MousePositioning / WaitFor / Text; v3.x uses Key / KeyMethod (the
; v3 wait/mouse/text field names are not publicly documented, so the
; v2 names plus the most plausible compact aliases are accepted).
TgmReadActions(arr, legacy) {
    acts := []
    if !IsObject(arr)
        return acts
    for , a in arr {
        if !IsObject(a)
            continue
        at := a.Has("ActionType") ? a["ActionType"] : -1
        rec := {At: at, KeyMethod: 0, Key: 0, MouseKey: 0, MousePos: 0, MouseRel: false, WaitMs: 0, Text: ""}
        kmKey := legacy ? "KeyPressMethod" : "KeyMethod"
        if (a.Has(kmKey))
            rec.KeyMethod := a[kmKey]
        if (at = 2) {
            if (legacy) {
                rec.Key := a.Has("KeyboardKeyCode") ? a["KeyboardKeyCode"] : 0
            } else if (a.Has("Key")) {
                rec.Key := a["Key"]
            } else if (a.Has("KeyboardKeyCode")) {
                rec.Key := a["KeyboardKeyCode"]
            }
        } else if (at = 1 || at = 0) {
            if (at = 1) {
                mk := 0
                if (legacy) {
                    mk := a.Has("MouseKeyCode") ? a["MouseKeyCode"] : 0
                } else if (a.Has("MouseKey")) {
                    mk := a["MouseKey"]
                } else if (a.Has("Key")) {
                    mk := a["Key"]
                } else if (a.Has("MouseKeyCode")) {
                    mk := a["MouseKeyCode"]
                }
                rec.MouseKey := mk
            }
            pp := 0
            if (a.Has("PixelPosition") && IsObject(a["PixelPosition"]))
                pp := a["PixelPosition"]
            else if (a.Has("MousePos") && IsObject(a["MousePos"]))
                pp := a["MousePos"]
            if IsObject(pp)
                rec.MousePos := {X: pp.Has("X") ? Integer(pp["X"]) : 0, Y: pp.Has("Y") ? Integer(pp["Y"]) : 0}
            mp := a.Has("MousePositioning") ? a["MousePositioning"] : (a.Has("Positioning") ? a["Positioning"] : 0)
            rec.MouseRel := (mp = 1)   ; 0=Absolute 1=Relative
        } else if (at = 3) {
            ms := 0
            for , k in ["WaitFor", "Wait", "WaitMs", "SleepAmount", "Duration", "Ms"] {
                if (a.Has(k)) {
                    ms := a[k]
                    break
                }
            }
            rec.WaitMs := Integer(ms)
        } else if (at = 4) {
            rec.Text := a.Has("Text") ? TgmAsText(a["Text"]) : ""
        }
        acts.Push(rec)
    }
    return acts
}

; --- translation ---

; Decide the target form for one normalized macro and build it:
; a 1:N remap when the actions are pure whole-key presses with no
; waits under a press/toggle trigger; otherwise a structured token
; sequence. Pure-press macros under HOLD triggers become repeat-mode
; macro sequences instead (remaps cannot express hold repetition).
TgmTranslateRow(m) {
    row := {Name: m.Name, Kind: "", Trig: "", ModeTxt: "", Seq: "", Steps: ""
        , Notes: "", Enabled: m.Enabled, CanImport: true, Conflict: ""}
    if (m.TrigKind = "pixel") {
        row.Kind := "pixel-macro"
        row.Trig := "px:" m.Pixel.X "," m.Pixel.Y "," m.Pixel.Color "," m.Pixel.Mode
        row.ModeTxt := "pixel watch"
        if (m.Actions.Length = 0) {
            row.CanImport := false
            row.Notes := "macro has no actions"
            return row
        }
        if (m.Enabled) {
            row.Seq := TgmBuildSeq(m, true)
            row.Notes := "fires once per color transition (TGMacro replays while the color matches)"
        } else {
            ; a disabled source must not arm a live watcher: the px:
            ; token is dropped and the note explains it
            row.Seq := TgmBuildSeq(m, false)
            row.Notes := "imported without the pixel trigger (source macro was disabled)"
        }
        row.Steps := TgmStepsText(m)
        return row
    }
    kname := (m.TrigKind = "mouse") ? TgmMouseName(m.TrigKey) : TgmVkName(m.TrigKey)
    if (kname = "") {
        row.CanImport := false
        row.Notes := "unrecognized trigger code " m.TrigKey
        return row
    }
    modSym := TgmVkModifier(m.TrigPrimary)
    if (modSym = "" && m.TrigPrimary != 0) {
        pn := TgmVkName(m.TrigPrimary)
        row.Notes .= "trigger chord '" (pn = "" ? m.TrigPrimary : pn) "+key' approximated (secondary key only); "
    }
    row.Trig := modSym kname
    if (m.TrigMethod = 1) {
        row.ModeTxt := "repeat while held"
    } else if (m.TrigMethod = 2) {
        row.ModeTxt := "press (source: toggle)"
        row.Notes .= "toggle trigger imported as press; "
    } else {
        row.ModeTxt := "press"
    }
    if (m.Actions.Length = 0) {
        row.CanImport := false
        row.Notes .= "macro has no actions"
        return row
    }
    if (TgmIsPurePress(m) && m.TrigMethod != 1) {
        row.Kind := "remap"
        row.Seq := TgmRemapAction(m)
        if (row.Seq = "") {
            row.CanImport := false
            row.Notes .= "actions contain unrecognized key codes"
            return row
        }
    } else {
        row.Kind := "macro"
        row.Seq := TgmBuildSeq(m, false)
    }
    row.Steps := TgmStepsText(m)
    return row
}

; 1:N remap condition: every action is a keyboard key PRESS (whole
; key: down+up) with no waits, no mouse and no text steps.
TgmIsPurePress(m) {
    for , a in m.Actions {
        if (a.At != 2 || a.KeyMethod != 0)
            return false
    }
    return true
}

; Concatenated output keys: single characters as-is, multi-character
; names braced (BuildKeyOutput sends the result key by key).
TgmRemapAction(m) {
    out := ""
    for , a in m.Actions {
        kname := TgmVkName(a.Key)
        if (kname = "")
            continue
        out .= (StrLen(kname) = 1) ? kname : "{" kname "}"
    }
    return out
}

; Structured token sequence mirroring the recorded actions exactly.
; Header: trg:repeat for Hold triggers; px:... for pixel triggers.
TgmBuildSeq(m, isPixel) {
    toks := []
    if (isPixel)
        toks.Push("px:" m.Pixel.X "," m.Pixel.Y "," m.Pixel.Color "," m.Pixel.Mode)
    if (m.TrigMethod = 1 && !isPixel)
        toks.Push("trg:repeat")
    for , a in m.Actions {
        if (a.At = 2) {
            kname := TgmVkName(a.Key)
            if (kname = "")
                continue
            if (a.KeyMethod = 1)
                toks.Push("kd:" kname)
            else if (a.KeyMethod = 2)
                toks.Push("ku:" kname)
            else
                toks.Push("kp:" kname)
        } else if (a.At = 3) {
            toks.Push("w:" a.WaitMs)
        } else if (a.At = 0) {
            if (a.MousePos != 0)
                toks.Push("mm:" a.MousePos.X "," a.MousePos.Y "," (a.MouseRel ? "rel" : "abs"))
        } else if (a.At = 1) {
            if (a.MousePos != 0)
                toks.Push("mm:" a.MousePos.X "," a.MousePos.Y "," (a.MouseRel ? "rel" : "abs"))
            mname := TgmMouseName(a.MouseKey)
            if (mname = "")
                continue
            if (a.KeyMethod = 1)
                toks.Push("kd:" mname)
            else if (a.KeyMethod = 2)
                toks.Push("ku:" mname)
            else
                toks.Push("kp:" mname)
        } else if (a.At = 4) {
            ; literal text: {Text} mode keeps special characters
            ; uninterpreted; a literal | is stored as {PIPE}
            toks.Push("snd:{Text}" StrReplace(a.Text, "|", "{PIPE}"))
        }
    }
    seq := ""
    for , t in toks
        seq .= (seq = "" ? "" : "|") t
    return seq
}

; Human-readable action list for the results window.
TgmStepsText(m) {
    parts := []
    for , a in m.Actions {
        if (a.At = 2) {
            kn := TgmVkName(a.Key)
            if (kn = "")
                parts.Push("key " a.Key "?")
            else if (a.KeyMethod = 1)
                parts.Push(kn " down")
            else if (a.KeyMethod = 2)
                parts.Push(kn " up")
            else
                parts.Push("press " kn)
        } else if (a.At = 3) {
            parts.Push("wait " a.WaitMs "ms")
        } else if (a.At = 0) {
            if (a.MousePos != 0)
                parts.Push("move " a.MousePos.X "," a.MousePos.Y (a.MouseRel ? " rel" : " abs"))
            else
                parts.Push("mouse move")
        } else if (a.At = 1) {
            if (a.MousePos != 0)
                parts.Push("move " a.MousePos.X "," a.MousePos.Y (a.MouseRel ? " rel" : " abs"))
            mn := TgmMouseName(a.MouseKey)
            mtxt := (mn = "") ? "mouse " a.MouseKey "?" : mn
            parts.Push(mtxt . (a.KeyMethod = 1 ? " down" : (a.KeyMethod = 2 ? " up" : " press")))
        } else if (a.At = 4) {
            parts.Push("text " Chr(34) a.Text Chr(34))
        } else {
            parts.Push("unknown action " a.At)
        }
    }
    out := ""
    for , p in parts
        out .= (out = "" ? "" : "; ") p
    return out
}

; Trigger conflict check against the CURRENT profile: a shared
; trigger imports the binding DISABLED (the later binding would
; otherwise silently win).
TgmConflictCheck(row) {
    if (!row.CanImport || row.Kind = "pixel-macro")
        return
    norm := NormalizeKey(row.Trig)
    if (norm = "")
        return
    for id, b in ActiveProfileMap() {
        if (b["Key"] = norm && b["Enabled"]) {
            row.Conflict := "trigger already bound ('" b["Key"] "')"
            return
        }
    }
}

; ---- Tab 8 handlers: TGM import ----

TgmSelectFile(*) {
    if (App.TgmBusy)
        return
    file := FileSelect(3, , "Select a TGMacro project file", "TGMacro Projects (*.tgmacroproj; *.tgm; *.json; *.txt)")
    if (file = "")
        return
    App.Ui["TgmPath"].Text := file
    TgmRunImport(file)
}

TgmSpinTick(*) {
    ; * timer callback: fully guarded (v0.2.4 audit) - the spinner must
    ;   never be able to kill the import.
    try {
        frames := ["|", "/", "-", "\\"]
        App.TgmSpin := Mod(App.TgmSpin + 1, 4)
        App.TgmSpinLbl.Text := "Interpreting " frames[App.TgmSpin + 1] "  " App.TgmDone "/" App.TgmTotal
    } catch as Err {
        LogError("tgm spinner: " Err.Message)
    }
}

TgmRunImport(file) {
    App.TgmBusy := true
    ; Loading animation: a modeless spinner window. The timer only
    ; fires while the import thread sleeps between macros, so the
    ; interpreter yields per macro to keep it spinning.
    spin := Gui("-MinimizeBox +OwnDialogs", App.Name " - TGM import")
    SetWinBg(spin)
    ThemedFont(spin, "s10 c" App.Theme["Text"])
    lbl := spin.Add("Text", "x24 y20 w300 h24", "Interpreting |")
    App.TgmSpinLbl := lbl
    App.TgmSpin := 0
    App.TgmDone := 0
    App.TgmTotal := 0
    SetTimer(TgmSpinTick, 90)
    spin.Show("w340 h68")
    ok := false
    parsed := 0
    rows := []
    brief := ""
    errTxt := ""
    try {
        text := FileRead(file, "UTF-8")
        parsed := TgmParseProject(text)
        App.TgmTotal := parsed.Macros.Length
        Sleep(120)
        rows := []
        for i, m in parsed.Macros {
            row := TgmTranslateRow(m)
            TgmConflictCheck(row)
            rows.Push(row)
            App.TgmDone := i
            if (i <= 80)
                Sleep(15)      ; let the spinner tick
        }
        nRemap := 0
        nMacro := 0
        nPixel := 0
        nDead := 0
        nEn := 0
        for , row in rows {
            if (row.Kind = "remap")
                nRemap++
            else if (row.Kind = "macro")
                nMacro++
            else if (row.Kind = "pixel-macro")
                nPixel++
            else
                nDead++
            if (row.Enabled)
                nEn++
        }
        brief := "TGMacro project: " parsed.FileType "`n"
        brief .= "TGMacro version: " parsed.Version "`n"
        brief .= "Macros: " rows.Length " (enabled " nEn ", disabled " (rows.Length - nEn) ")`n"
        brief .= "Translated: " nRemap " 1:N remap(s), " nMacro " macro sequence(s), " nPixel " pixel-triggered, " nDead " untranslatable"
        ok := true
    } catch as Err {
        errTxt := Err.Message
    }
    SetTimer(TgmSpinTick, 0)
    try spin.Destroy()
    App.TgmBusy := false
    App.TgmFile := file
    App.TgmParsed := parsed
    App.TgmBriefTxt := brief
    if (App.Ui.Has("TgmBrief"))
        App.Ui["TgmBrief"].Text := ok ? brief "`n`nFile: " file : "Import failed: " errTxt "`n`nFile: " file
    if !ok {
        App.TgmRows := []
        MsgBox("Could not interpret the file:`n" errTxt, App.Name, "Icon!")
        return
    }
    App.TgmRows := rows
    TgmShowResults()
}

TgmReviewResults(*) {
    if (App.TgmRows.Length = 0) {
        SetStatus("No TGM import has run yet")
        return
    }
    TgmShowResults()
}

; Results window: inspect every translated macro, uncheck the ones
; to skip, then import the checked rows into the CURRENT profile.
TgmShowResults() {
    TgmResClose()               ; single instance
    g := Gui("-MaximizeBox +OwnDialogs", App.Name " - TGM import results")
    App.TgmResGui := g
    SetWinBg(g)
    ThemedFont(g, "s10 c" App.Theme["Text"])
    g.Add("Text", "x12 y10 w856 h64 -Wrap", App.TgmBriefTxt)
    lv := g.Add("ListView", "x12 y82 w856 h264 Checked NoSortHdr +Background" App.Theme["Background"]
        , ["Use", "Name", "Trigger", "Import as", "Steps", "Notes"])
    lv.ModifyCol(1, 46)
    lv.ModifyCol(2, 140)
    lv.ModifyCol(3, 120)
    lv.ModifyCol(4, 130)
    lv.ModifyCol(5, 210)
    lv.ModifyCol(6, 180)
    for , row in App.TgmRows
        lv.Add(, "", row.Name, row.Trig, (row.CanImport ? row.Kind : "-"), row.Steps
            , (row.Conflict != "" ? row.Conflict : row.Notes))
    Loop App.TgmRows.Length {
        if (App.TgmRows[A_Index].CanImport)
            lv.Modify(A_Index, "Check")
    }
    lv.OnEvent("DoubleClick", TgmResDetail)
    App.TgmResLV := lv
    g.Add("Text", "x12 y354 w856 h20", "Sequence preview (double-click a row):")
    App.TgmResDetail := g.Add("Edit", "x12 y376 w856 h96 ReadOnly Multi -Wrap " EditColors(), "")
    pb := g.Add("Button", "x648 y482 w110 h30 Default" BtnBg(), "Proceed")
    pb.OnEvent("Click", TgmResProceed)
    cb := g.Add("Button", "x768 y482 w100 h30" BtnBg(), "Cancel")
    cb.OnEvent("Click", TgmResCancel)
    g.OnEvent("Close", TgmResCancel)
    g.Show("w880 h522")
}

TgmResDetail(lv, row, *) {
    if (row < 1 || row > App.TgmRows.Length)
        return
    r := App.TgmRows[row]
    txt := r.Name "  [" (r.CanImport ? r.Kind : "cannot import") "]`n"
    txt .= "Trigger: " (r.Trig = "" ? "-" : r.Trig) "   Mode: " r.ModeTxt "`n"
    txt .= "Sequence: " r.Seq
    if (r.Conflict != "")
        txt .= "`nConflict: " r.Conflict
    if (r.Notes != "")
        txt .= "`nNotes: " r.Notes
    try App.TgmResDetail.Text := txt
}

TgmResCancel(*) {
    TgmResClose()
}

TgmResClose() {
    if IsObject(App.TgmResGui) {
        try App.TgmResGui.Destroy()
        App.TgmResGui := 0
        App.TgmResLV := 0
        App.TgmResDetail := 0
    }
}

TgmResProceed(*) {
    if !IsObject(App.TgmResGui)
        return
    lv := App.TgmResLV
    picks := []
    r := 0
    Loop {
        r := lv.GetNext(r, "Checked")
        if (r = 0)
            break
        if (r <= App.TgmRows.Length && App.TgmRows[r].CanImport)
            picks.Push(App.TgmRows[r])
    }
    if (picks.Length = 0) {
        MsgBox("No importable macro is checked.", App.Name, "Icon!")
        return
    }
    TgmResClose()
    PushUndo()
    added := 0
    for , row in picks {
        mname := row.Name != "" ? row.Name : "TGM macro"
        if (row.Kind != "remap") {
            base := mname
            n := 1
            while App.MacroLib.Has(mname) {
                n++
                mname := base " (TGM " n ")"
            }
            App.MacroLib[mname] := row.Seq
        }
        if (row.Kind = "remap" || row.Kind = "macro") {
            act := (row.Kind = "macro") ? "macro:" mname : row.Seq
            RegHotkey("key", row.Trig, "", act, row.Enabled && row.Conflict = "")
        }
        added++
    }
    UnregisterAllHotkeys()      ; imported bindings must activate (same flow as profile import)
    RegisterAllHotkeys()
    RefreshGuiData()
    SetDirty()
    SetStatus("TGM import: " added " macro(s) imported into profile '" App.ActiveProfile "'")
}

; =============================================================
; 8. GUI build
; =============================================================

; === Tooltip helper (v2.0-safe; adapted from GuiCtrlTips.ahk
;     2025-03-24, facts section 2). One tooltip control per Gui.
;     Call Tips.Init(GuiObj) once, then AddTip(ctrl, text).
;     Keysharp: the Win32 tooltips_class32 control and its TTM
;     messages are Windows-only; off-Windows Init leaves Hwnd = 0
;     and every AddTip returns early (tooltips absent, never fatal). ===
class Tips {
    static Hwnd := 0, GuiHwnd := 0, Known := Map()
    static Init(GuiObj) {
#if WINDOWS
        try {
            Tips.GuiHwnd := GuiObj.Hwnd
            Tips.Hwnd := DllCall("CreateWindowEx", "UInt", 0, "Str", "tooltips_class32", "Ptr", 0
                , "UInt", 0x80000003, "Int", 0x80000000, "Int", 0x80000000, "Int", 0x80000000
                , "Int", 0x80000000, "Ptr", Tips.GuiHwnd, "Ptr", 0, "Ptr", 0, "Ptr", 0, "UPtr")
            if Tips.Hwnd
                SendMessage(0x0418, 0, A_ScreenWidth, Tips.Hwnd)   ; TTM_SETMAXTIPWIDTH
        } catch as Err {
            Tips.Hwnd := 0
            LogError("tooltip init: " Err.Message)
        }
#endif
    }
    static AddTip(Ctrl, Text) {
        if !Tips.Hwnd || !(Ctrl is Gui.Control)
            return
#if WINDOWS
        try {
            TI := Buffer(24 + A_PtrSize * 6, 0)
            NumPut("UInt", 24 + A_PtrSize * 6, TI)                                        ; cbSize
            NumPut("UInt", 0x11, "UPtr", Tips.GuiHwnd, "UPtr", Ctrl.Hwnd, TI, 4)         ; uFlags|hwnd|uId
            if !Tips.Known.Has(Ctrl.Hwnd) {
                SendMessage(0x0432, 0, TI.Ptr, Tips.Hwnd)                                 ; TTM_ADDTOOLW
                Tips.Known[Ctrl.Hwnd] := true
            }
            NumPut("UPtr", StrPtr(Text), TI, 24 + A_PtrSize * 3)                          ; lpszText
            SendMessage(0x0439, 0, TI.Ptr, Tips.Hwnd)                                      ; TTM_UPDATETIPTEXTW
        } catch as Err {
            LogError("tooltip add: " Err.Message)
        }
#endif
    }
}

; * UI font family, resolved ONCE and cached: passing an EMPTY family
; string to SetFont made Keysharp resolve per call (a slow fontconfig
; path - user report: multi-second freeze of the main window and of
; the editor's later-created controls). Off-Windows the desktop
; interface font is queried a single time; when that fails, the
; family argument is omitted entirely so the GUI keeps its own
; default instead of resolving "" per control.
UiFont() {
    static fam := "", done := false
    global Font   ; Keysharp built-in (unknown to the v2.0-layer parser
                  ; without the declaration - #Warn flagged it)
    if (done)
        return fam
    done := true
#if WINDOWS
    fam := "Segoe UI"
#else
    try fam := Font.UiDefault.Name   ; one-time desktop-interface font
#endif
    return fam
}

; Themed SetFont; omits the family when none resolved.
SetUIThemeFont(g, opts) {
#if WINDOWS
    f := UiFont()
    if (f = "")
        g.SetFont(opts)
    else
        g.SetFont(opts, f)
#else
    ; * strip the font color: GTK ignores the themed window background
    ;   (the page renders native white) while the font color applies -
    ;   the dark preset's white text was invisible on it (user report:
    ;   Settings labels gone). Off-Windows keep the native text color.
    p := InStr(opts, " c")
    if (p)
        opts := SubStr(opts, 1, p - 1)
    f := UiFont()
    if (f = "")
        g.SetFont(opts)
    else
        g.SetFont(opts, f)
#endif
}

; Button/CheckBox face color for theme contrast (a11y P1-1): the GUI
; font color (Text) is white in the dark theme, so Keysharp's toolkit
; buttons would paint white captions on their light native faces
; (~1.14:1). Appending this option sets the control background to
; Theme["Control"]; AutoHotkey ignores background colors on native
; buttons, so the .ahk is visually unchanged there.

BtnBg() {
    ; * Windows-only. Eto's GTK3 backend implements control backgrounds
    ;   as a flat CSS background-color PLUS "background-image: none" -
    ;   which wipes the theme's animated hover/press gradients off
    ;   every button (user report: no hover feedback on Linux; it was
    ;   NOT a GTK issue, it was ours). GTK renders native themed
    ;   buttons fine with our font color, so off-Windows no background
    ;   option is passed at all. FaceBg() keeps its own narrower rule
    ;   for DDL faces.
    return IsWindowsOS() ? " +Background" App.Theme["Control"] : ""
}

; * Runtime OS detection: a compiled .cks may be built on one platform
;   and run on another (#if WINDOWS resolves at COMPILE time, so
;   runtime theming cannot depend on it). Windows sets OS=Windows_NT.
IsWindowsOS() {
    static win := -1
    if (win != -1)
        return win
    win := false
    try {
        if InStr(EnvGet("OS"), "Windows_NT")
            win := true
    } catch as Err {
    }
    return win
}

; * Label transparency: GTK (the hand-tuned platform) keeps it, but
;   Keysharp documents that +BackgroundTrans "might not work properly
;   for controls inside a Tab control that contains a ListView" -
;   exactly our in-tab labels and empty-state hints. On Windows the
;   plain default (the window BackColor - the same dark color) is the
;   reliable choice; visually identical, since no Text sits over a
;   Picture.
TransOpt() {
    ; * was "+BackgroundTrans" off-Windows: on GTK that made themed
    ;   Text labels vanish entirely (white-on-white with the dark
    ;   preset; user report). Plain labels are transparent on GTK
    ;   anyway, so no option is passed on any platform now.
    return ""
}

; * DDL faces: GTK renders them themed and readable as-is, but
;   Keysharp's Windows backend leaves them at the SYSTEM face - with
;   the themed (white) font color their content is invisible (user
;   report: "uncolored"). Paint the dark control face on Windows
;   only; GTK keeps its native look (user requirement).
FaceBg() {
    return IsWindowsOS() ? " +Background" App.Theme["Control"] : ""
}

; Edit-field color options (a11y P1-1 family). Windows: themed font on
; the dark control face. Off-Windows: pass NOTHING - the GTK backend
; honors Edit backgrounds while IGNORING the window BackColor (the
; page renders native white), so the dark preset produced near-black
; edit boxes with invisible white labels on that white page (user
; report: the Settings tab mangled - fields "missing", only the Clear
; buttons forming their own column). GTK's native light controls are
; readable as-is; the same rule BtnBg()/FaceBg() already follow.
EditColors(bg := "Control") {
#if WINDOWS
    return " c" App.Theme["Text"] " +Background" App.Theme[bg]
#else
    return ""
#endif
}

; Window background: Windows paints the themed color. The GTK backend
; ignores Gui.BackColor (the page stays native white), and painting
; dark CONTROLS onto that white page is what mangled the Settings tab
; (user report) - off-Windows keep the fully native look (same rule as
; BtnBg()/FaceBg()).
SetWinBg(g) {
#if WINDOWS
    g.BackColor := App.Theme["Background"]
#endif
}

; Explicit text-color option (Status strip, tab labels, hint texts).
; Off-Windows native text colors only - see EditColors().
TextColorOpt(key := "Text") {
#if WINDOWS
    return " c" App.Theme[key]
#else
    return ""
#endif
}

; Shared themed SetFont wrapper so GUI-building code is byte-identical
; across both files (the .ks routes through its cached UiFont logic).
ThemedFont(g, opts) {
    SetUIThemeFont(g, opts)
}

; Row icons (UI 3, facts section 17): ship our own .ico files,
; check every return value, degrade silently when unavailable.
InitRowIcons() {
    il := 0
    try {
        il := IL_Create(2)
        if !il
            return 0
        if !IL_Add(il, JoinPath(A_ScriptDir, "icons", "gear.ico"))
            return 0
        if !IL_Add(il, JoinPath(A_ScriptDir, "icons", "keyboard.ico"))
            return 0
        App.LV_Cmd.SetImageList(il, 1)   ; 1 = small icons (report view)
        App.LV_Key.SetImageList(il, 1)
    } catch as Err {
        LogError("icons: " Err.Message)
        il := 0
    }
    App.Icons := il
    return il
}

; --- container-relative positioning (XC/YC) ---

; Keysharp positions controls relative to their CONTAINER via the
; xc/yc options ("xc+10 inside a tab = 10px from the tab's left").
; Plain AutoHotkey v2.0 has no xc/yc, so the layout must emit real
; coordinates there. XC()/YC() and the per-tab tracking below keep
; the call sites identical on both engines: on Keysharp they pass
; the xc/yc string straight through; on plain AHK v2 they compute
; the tab's display-area origin once (TCM_ADJUSTRECT, Win32 common
; control) and add the same offsets to it. The .ahk only ever runs
; on Windows, where the message is always available.
SupportsXC() {
    static hit := ""
    if (hit != "")
        return hit
    hit := false
    try {
        pg := Gui()
        pg.Add("Text", "xc+2", "")
        pg.Destroy()
        hit := true
    }
    return hit
}

; Remember the display-area origin of a tab control (plain AHK v2).
RememberTabBase(name, ctrl) {
    if !App.HasXC
        return
    ox := 0, oy := 0, ow := 0, oh := 0
    try {
        ctrl.GetPos(&ox, &oy, &ow, &oh)
        r := Buffer(16, 0)
        NumPut("Int", ox, r, 0)
        NumPut("Int", oy, r, 4)
        NumPut("Int", ox + ow, r, 8)
        NumPut("Int", oy + oh, r, 12)
        SendMessage(0x1328, 1, r.Ptr, ctrl)   ; TCM_ADJUSTRECT fits window rect -> display rect
        App.TabOrigins[name] := [NumGet(r, 0, "Int"), NumGet(r, 4, "Int")]
    } catch as Err {
        ; fallback: typical Win32 tab display-area inset
        App.TabOrigins[name] := [ox + 6, oy + 28]
        LogError("tab origin '" name "': " Err.Message)
    }
}

TabBaseAxis(axis) {
    if App.TabOrigins.Has(App.CurTab)
        return App.TabOrigins[App.CurTab][axis]
    return 0
}

XC(off) {
    if App.HasXC
        return "xc+" off " "
    return "x" (TabBaseAxis(0) + off) " "
}

YC(off) {
    if App.HasXC
        return "yc+" off " "
    return "y" (TabBaseAxis(1) + off) " "
}

BuildMainGui() {
    App.HasXC := SupportsXC()
    ; ---- layout constants (D-06: everything flows from these) ----
    ; Sizing rules for cross-toolkit robustness (AutoHotkey/Win32 vs
    ; Keysharp/WinForms vs Eto/GTK): every control gets an explicit
    ; w/h, row pitch must clear the tallest plausible control of the
    ; row's type (GTK combos/entries render ~30-32px even when h22
    ; is requested), and the tab content area must clear the tallest
    ; tab-header band (GTK notebook ~36-40px vs WinForms ~28px).
    marginX := 14
    marginY := 12
    sideW := 132
    btnW := 130
    btnH := 30
    contentX := marginX + sideW + 14      ; main area left edge (160)
    contentY := 10
    contentW := 726
    tabH := 820                           ; sized by the Usage Guide (see below)
    pad := 12                             ; in-tab padding
    tabX := contentX + pad                ; in-tab content x (172)
    tabY0 := contentY + 46                ; first in-tab row y (56; tab-strip clearance)
    lvW := contentW - pad * 2             ; 702
    lvY := tabY0 + 36                     ; filter row + gap (92; GTK entry min-height)
    lvH := tabH - (lvY - contentY) - pad  ; bottom-aligned in-tab (726)
    lblW := 330
    ctlX := tabX + lblW + 10              ; settings control column (512)
    rowH := 44                            ; settings row pitch (GTK combos ~32px tall)
    ; tabH derivation: the Usage Guide is the tallest tab - an inner
    ; Tab3 with seven word-wrapped Text pages that fit the fixed page
    ; box (no scrolling; +ScrollBars proved invalid on Keysharp,
    ; round 109). 820 keeps every page readable at Win32/Segoe
    ; metrics with headroom for Eto/GTK wide-font rendering; it also
    ; sets the window's lower size bound.
    ; Drift guard: Show() call sites outside this function use
    ; Consts.WinW/WinH; fail loudly (log) if the two ever diverge.
    if (contentX + contentW + marginX != Consts.WinW)
        LogError("layout drift: WinW " (contentX + contentW + marginX) " != Consts.WinW " Consts.WinW)
    if (contentY + tabH + 6 + 24 + marginY != Consts.WinH)
        LogError("layout drift: WinH " (contentY + tabH + 6 + 24 + marginY) " != Consts.WinH " Consts.WinH)

    ; * AutoScroll (v0.2.6, user request): Keysharp has no per-tab
    ;   scroll container, so the whole window content becomes
    ;   scrollable when it exceeds the client area. With everything
    ;   fitting the design height nothing changes visually; on
    ;   shorter windows (InitialWinSize clamp) the fixed-height
    ;   Settings stack scrolls instead of being clipped. Must be set
    ;   at construction - the runtime wraps the content layout in a
    ;   Scrollable container here, before any control is added.
    ; * NO "AutoScroll" (v0.2.7, user report): the option wraps the
    ;   WHOLE form content in one scroll container - mouse-wheel
    ;   scrolling moved the entire GUI (sidebar, tabs and all), and
    ;   the sidebar's flow-stacked buttons ("xs y+m" Section anchors)
    ;   broke inside that container (only Exit/Export survived).
    ;   Settings overflow is solved with inner sub-tabs instead (see
    ;   Tab 6), exactly like the Usage Guide.
    g := Gui("Resize MinSize800x600 +OwnDialogs", App.Title)
    App.MainGui := g
    g.MarginX := marginX
    g.MarginY := marginY
    ; * early background: some backends only honor Gui.BackColor while
    ;   the window is still control-free (WinForms snapshot); the
    ;   verified assignment still happens in ApplyTheme.
    try SetWinBg(g)
    App.Ui := Map()
    SetUIThemeFont(g, "s10 c" App.Theme["Text"])

    ; ---- sidebar (flow-stacked with y+m) ----
    ; * the title's TOP aligns with the tab control (contentY); its
    ;   box ends at y30 and the tagline box spans y30..38 - together
    ;   they end at y38, the OLD title bottom, so the + Add Binding
    ;   button keeps its exact y+m anchor (user requirement: do not
    ;   move or reposition the buttons).
    SetUIThemeFont(g, "s12 bold c" App.Theme["Text"])
    g.Add("Text", "x" marginX " y" contentY " w" sideW " h20 " TransOpt() " Section", App.Name)
    ; the very-small tagline sits between the title and the buttons
    SetUIThemeFont(g, "s7 norm c" App.Theme["Text"])
    g.Add("Text", "x" marginX " y" (contentY + 22) " w" (sideW + 20) " h12 " TransOpt(), "Zx's Crossplatform Macro Client")
    SetUIThemeFont(g, "s10 norm c" App.Theme["Text"])

    App.Ui["AddBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg(), "+ Add Binding")
    App.Ui["AddBtn"].OnEvent("Click", AddBindingClicked)
    App.Ui["DelBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg(), "Delete")
    App.Ui["DelBtn"].OnEvent("Click", DeleteSelectedBindings)
    App.Ui["TglBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg(), "Toggle On/Off")
    App.Ui["TglBtn"].OnEvent("Click", ToggleSelectedBindings)
    App.Ui["ClrBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg(), "Clear Bindings")
    App.Ui["ClrBtn"].OnEvent("Click", ClearBindings)
    App.Ui["UndoBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg(), "Undo")
    App.Ui["UndoBtn"].OnEvent("Click", Undo)
    App.Ui["SuspendBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg()
        , App.Suspended ? "Unsuspend" : "Suspend")
    App.Ui["SuspendBtn"].OnEvent("Click", ToggleSuspendBtn)
    App.Ui["SaveBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg(), "Save")
    App.Ui["SaveBtn"].OnEvent("Click", SaveBindings)
    App.Ui["SaveToBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg(), "Save to...")
    App.Ui["SaveToBtn"].OnEvent("Click", SaveSelectedTo)
    App.Ui["LoadBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg(), "Load")
    App.Ui["LoadBtn"].OnEvent("Click", LoadBindings)
    App.Ui["ImportBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg(), "Import")
    App.Ui["ImportBtn"].OnEvent("Click", ImportConfig)
    App.Ui["ExportBtn"] := g.Add("Button", "xs y+m w" btnW " h" btnH BtnBg(), "Export")
    App.Ui["ExportBtn"].OnEvent("Click", ExportConfig)

    ; Exit pinned at the bottom via layout constants
    exitY := contentY + tabH + 6 - btnH - 10   ; 10px above the status strip
    App.Ui["ExitBtn"] := g.Add("Button", "x" marginX " y" exitY " w" btnW " h" btnH BtnBg(), "Exit")
    App.Ui["ExitBtn"].OnEvent("Click", DoExit)

    ; ---- tabs ----
    tabs := g.Add("Tab3", "x" contentX " y" contentY " w" contentW " h" tabH " AltSubmit" TextColorOpt()
        , ["Command Mapper", "Key Remapper", "Hotstrings", "Macros", "Profiles", "Settings", "Usage Guide", "TGM import"])
    App.Ui["Tab"] := tabs
    RememberTabBase("Top", tabs)
    tabs.OnEvent("Change", TabCh)

    ; -- Tab 1: Command Mapper --
    ; In-tab content is placed through XC()/YC() (10px margins):
    ; container-relative xc/yc on Keysharp (so GTK's own tab-content
    ; inset is not ADDED to our offsets - the cause of the oversized
    ; left gap, user report), display-area-absolute x/y on plain AHK.
    tabs.UseTab(1)
    App.CurTab := "Top"
    inW := contentW - 20                   ; in-tab content width
    g.Add("Text", XC(10) YC(46) " w44 h22 " TransOpt() "", "Filter:")
    App.Ui["FilterCmd"] := g.Add("Edit", XC(60) " yp w240 h22 " EditColors(), "")
    App.Ui["FilterCmd"].OnEvent("Change", OnFilterCmdChange)
    App.LV_Cmd := g.Add("ListView", XC(10) YC(82) " w" inW " h" lvH " NoSortHdr +Background" App.Theme["Background"]
        , ["Key", "Command", "Status", "Window"])
    App.LV_Cmd.ModifyCol(1, 150)
    App.LV_Cmd.ModifyCol(2, lvW - 150 - 64 - 150 - 26)
    App.LV_Cmd.ModifyCol(3, 64)
    App.LV_Cmd.ModifyCol(4, 150)
    App.LV_Cmd.OnEvent("DoubleClick", LvDoubleClick)
    App.LV_Cmd.OnEvent("ContextMenu", LvContextMenu)
    App.Ui["EmptyCmd"] := g.Add("Text", XC(10) YC(82 + (lvH // 2) - 11) " w" inW " h22" TextColorOpt("Hint") " " TransOpt() " Center"
        , "No bindings yet")
    App.Ui["EmptyCmd"].Visible := false

    ; -- Tab 2: Key Remapper --
    tabs.UseTab(2)
    App.CurTab := "Top"
    g.Add("Text", XC(10) YC(46) " w44 h22 " TransOpt() "", "Filter:")
    App.Ui["FilterKey"] := g.Add("Edit", XC(60) " yp w240 h22 " EditColors(), "")
    App.Ui["FilterKey"].OnEvent("Change", OnFilterKeyChange)
    App.LV_Key := g.Add("ListView", XC(10) YC(82) " w" inW " h" lvH " NoSortHdr +Background" App.Theme["Background"]
        , ["Key", "Output", "Status", "Window"])
    App.LV_Key.ModifyCol(1, 150)
    App.LV_Key.ModifyCol(2, lvW - 150 - 64 - 150 - 26)
    App.LV_Key.ModifyCol(3, 64)
    App.LV_Key.ModifyCol(4, 150)
    App.LV_Key.OnEvent("DoubleClick", LvDoubleClick)
    App.LV_Key.OnEvent("ContextMenu", LvContextMenu)
    App.Ui["EmptyKey"] := g.Add("Text", XC(10) YC(82 + (lvH // 2) - 11) " w" inW " h22" TextColorOpt("Hint") " " TransOpt() " Center"
        , "No bindings yet")
    App.Ui["EmptyKey"].Visible := false

    ; -- Tab 5: Profiles --
    tabs.UseTab(5)
    App.CurTab := "Top"
    ; row 1: active profile identity
    g.Add("Text", XC(14) YC(16) " w110 h24 " TransOpt() "", "Active profile:")
    App.Ui["ProfileDDL"] := g.Add("DDL", XC(110) YC(8) " w170 vProfDDL" FaceBg(), [])
    App.Ui["ProfileSwitchBtn"] := g.Add("Button", XC(315) YC(8) " w100 h28" BtnBg(), "Switch")
    App.Ui["ProfileSwitchBtn"].OnEvent("Click", OnProfileSwitchBtn)
    ; row 2: creation and deletion
    App.Ui["PNewBtn"] := g.Add("Button", XC(10) YC(64) " w120 h28" BtnBg(), "New profile...")
    App.Ui["PNewBtn"].OnEvent("Click", ProfileNewDialog)
    App.Ui["PDeleteBtn"] := g.Add("Button", XC(140) YC(64) " w120 h28" BtnBg(), "Delete profile")
    App.Ui["PDeleteBtn"].OnEvent("Click", ProfileDeleteOrClear)
    ; row 3: save / identity ops
    App.Ui["PSaveBtn"] := g.Add("Button", XC(10) YC(120) " w120 h28" BtnBg(), "Save")
    App.Ui["PSaveBtn"].OnEvent("Click", ProfileSave)
    App.Ui["PSaveAsBtn"] := g.Add("Button", XC(140) YC(120) " w120 h28" BtnBg(), "Save As...")
    App.Ui["PSaveAsBtn"].OnEvent("Click", ProfileSaveAs)
    ; row 4: file / profile ops
    App.Ui["PExportBtn"] := g.Add("Button", XC(10) YC(168) " w120 h28" BtnBg(), "Export...")
    App.Ui["PExportBtn"].OnEvent("Click", ProfileExport)
    App.Ui["PImportBtn"] := g.Add("Button", XC(140) YC(168) " w120 h28" BtnBg(), "Import...")
    App.Ui["PImportBtn"].OnEvent("Click", ProfileImport)
    ; row 5: rename target field (Rename uses this name)
    g.Add("Text", XC(10) YC(220) " w460 h20 " TransOpt() "", "Rename target: type the new name for the ACTIVE profile:")
    App.Ui["ProfNameEdit"] := g.Add("Edit", XC(10) YC(260) " w200 h22 vProfName " EditColors(), App.ActiveProfile)
    App.Ui["PRenameBtn"] := g.Add("Button", XC(220) YC(260) " w100 h28" BtnBg(), "Rename")
    App.Ui["PRenameBtn"].OnEvent("Click", ProfileRename)

    ; -- Tab 6: Settings --
    ; * ONE column per page (v0.2.6 redesign, v0.2.7 follow-up): the
    ;   single-column stack was kept, but split into TWO INNER
    ;   SUB-TABS - the same pattern the Usage Guide uses. Reason: the
    ;   stack ran ~770px tall while the tab only offers ~480px at the
    ;   800x600 minimum window (short screens / tiling WMs), and
    ;   Keysharp 0.0.0.19 exposes no per-container scrolling - the
    ;   v0.2.6 "AutoScroll" workaround scrolled the WHOLE window and
    ;   broke the sidebar (user report). Each sub-tab page now fits
    ;   the minimum window: General rows end at ~474px, keybind rows
    ;   at ~274px. No resize-time x anchoring (the v0.2.2 anchoring
    ;   was the original "controls disappeared" defect).
    tabs.UseTab(6)
    App.CurTab := "Top"
    set := g.Add("Tab3", XC(4) YC(10) " w" (contentW - 8) " h" (tabH - 36) TextColorOpt()
        , ["General", "UI function keybinds"])
    App.Ui["SetTabs"] := set
    RememberTabBase("Set", set)

    set.UseTab(1)
    App.CurTab := "Set"
    row1 := 10
    g.Add("Text", XC(10) YC(row1) " w195 h24 " TransOpt() "", "Repeat outputs while held")
    App.Ui["RepeatBtn"] := g.Add("Button", XC(210) YC(row1 - 2) " w100 h28" BtnBg()
        , App.Settings["DoRepeatOutputs"] ? "Disable" : "Enable")   ; caption via Add text, later via .Text only (BUG-02)
    App.Ui["RepeatBtn"].OnEvent("Click", ToggleRepeat)

    row2 := row1 + rowH
    g.Add("Text", XC(10) YC(row2) " w195 h24 " TransOpt() "", "Repeat buffer (ms)")
    ; * plain Edits instead of UpDowns: Keysharp's standalone
    ;   NumericUpDown rendered as a bare number plus tiny spin arrows
    ;   on GTK (user report). An Edit looks identical on both
    ;   runtimes; the Change handler clamps out-of-range/garbage
    ;   input (SafeInt), which the UpDown range check did anyway.
    App.Ui["RepeatBuf"] := g.Add("Edit", XC(210) YC(row2 + 2) " w100 h22 " EditColors(), App.Settings["RepeatBuffer"])
    App.Ui["RepeatBuf"].OnEvent("Change", OnRepeatBufChange)

    row3 := row2 + rowH
    g.Add("Text", XC(10) YC(row3) " w195 h24 " TransOpt() "", "Repeat delay (ms)")
    App.Ui["RepeatDelay"] := g.Add("Edit", XC(210) YC(row3 + 2) " w100 h22 " EditColors(), App.Settings["RepeatDelay"])
    App.Ui["RepeatDelay"].OnEvent("Change", OnRepeatDelayChange)

    row4 := row3 + rowH
    g.Add("Text", XC(10) YC(row4) " w195 h24 " TransOpt() "", "Run at startup")
    App.Ui["StartupBtn"] := g.Add("Button", XC(210) YC(row4 - 2) " w100 h28" BtnBg()
        , App.Settings["DoStartup"] ? "Disable" : "Enable")
    App.Ui["StartupBtn"].OnEvent("Click", ToggleStartup)

    row5 := row4 + rowH
    g.Add("Text", XC(10) YC(row5) " w195 h24 " TransOpt() "", "Shell for & commands")
    shellNames := []
    shellIdx := 1
    for i, sh in App.Shells {
        shellNames.Push(sh["Name"])
        if (sh["Id"] = App.Settings["ShellCmd"])
            shellIdx := i
    }
    if (shellNames.Length = 0)
        shellNames.Push("cmd")   ; defensive: DetectShells guarantees one
    App.Ui["ShellDDL"] := g.Add("DDL", XC(210) YC(row5 - 2) " w110 Choose" shellIdx FaceBg(), shellNames)
    App.Ui["ShellDDL"].OnEvent("Change", OnShellDDLChange)

    row6 := row5 + rowH
    g.Add("Text", XC(10) YC(row6) " w195 h24 " TransOpt() "", "Console window")
    App.Ui["ShellVisBtn"] := g.Add("Button", XC(210) YC(row6 - 2) " w100 h28" BtnBg()
        , App.Settings["ShellHidden"] ? "Hidden" : "Visible")
    App.Ui["ShellVisBtn"].OnEvent("Click", ToggleShellVis)

    row7 := row6 + rowH
    g.Add("Text", XC(10) YC(row7) " w195 h24 " TransOpt() "", "Start as suspended")
    App.Ui["StartSuspBtn"] := g.Add("Button", XC(210) YC(row7 - 2) " w100 h28" BtnBg()
        , App.Settings["StartSuspended"] ? "Disable" : "Enable")
    App.Ui["StartSuspBtn"].OnEvent("Click", ToggleStartSuspended)

    row8 := row7 + rowH
    g.Add("Text", XC(10) YC(row8) " w195 h24 " TransOpt() "", "Autosave")
    App.Ui["AutosaveBtn"] := g.Add("Button", XC(210) YC(row8 - 2) " w100 h28" BtnBg()
        , App.Settings["Autosave"] ? "Disable" : "Enable")
    App.Ui["AutosaveBtn"].OnEvent("Click", ToggleAutosave)

    row9 := row8 + rowH
    g.Add("Text", XC(10) YC(row9) " w195 h24 " TransOpt() "", "Advanced mode")
    App.Ui["AdvBtn"] := g.Add("Button", XC(210) YC(row9 - 2) " w100 h28" BtnBg()
        , App.Settings["AdvancedMode"] ? "Disable" : "Enable")
    App.Ui["AdvBtn"].OnEvent("Click", ToggleAdvancedMode)

    row10 := row9 + rowH
    App.Ui["SendModeLbl"] := g.Add("Text", XC(10) YC(row10) " w195 h24 " TransOpt() "", "Default Send mode (advanced)")
    App.Ui["SendModeDDL"] := g.Add("DDL", XC(210) YC(row10 - 2) " w110 Choose" SmLabelIndex(App.Settings["SendMode"]) FaceBg(), SmLabels())
    App.Ui["SendModeDDL"].OnEvent("Change", OnSendModeChange)
    App.Ui["SendModeLbl"].Visible := App.Settings["AdvancedMode"]
    App.Ui["SendModeDDL"].Visible := App.Settings["AdvancedMode"]

    row11 := row10 + rowH
    g.Add("Text", XC(10) YC(row11) " w195 h24 " TransOpt() "", "UI keybind sound effects")
    App.Ui["UiSoundsBtn"] := g.Add("Button", XC(210) YC(row11 - 2) " w100 h28" BtnBg()
        , App.Settings["UiSounds"] ? "Disable" : "Enable")
    App.Ui["UiSoundsBtn"].OnEvent("Click", ToggleUiSounds)

    ; --- UI-function keybinds (section 7d): second sub-tab page ---
    set.UseTab(2)
    App.CurTab := "Set"
    g.Add("Text", XC(10) YC(10) " w480 h34 " TransOpt() "", "UI function keybinds - type a hotkey (e.g. ^!s).`nEmpty = off; a UI keybind overrides conflicting profile binds.")
    UiKeySettingsRow(g, "UiKeySuspend", 54)
    UiKeySettingsRow(g, "UiKeyHideShow", 98)
    UiKeySettingsRow(g, "UiKeyRecord", 142)
    UiKeySettingsRow(g, "UiKeyProfiles", 186)
    UiKeySettingsRow(g, "UiKeyExit", 230)
    App.CurTab := "Top"

    ; -- Tab 7: Usage Guide - split into INNER sub-tabs (user request:
    ;    the single scrolling stack overflowed the window) --
    tabs.UseTab(7)
    App.CurTab := "Top"
    SetUIThemeFont(g, "s8 c" App.Theme["Text"])
    guide := g.Add("Tab3", XC(4) YC(18) " w" (contentW - 8) " h" (tabH - 36) TextColorOpt()
        , ["Getting Started", "Keys & Remaps", "Commands & Shells", "Macros & Builder", "Hotstrings & Pixel", "Profiles", "Window & Files"])
    App.Ui["GuideTabs"] := guide
    RememberTabBase("Guide", guide)
    App.Ui["GuideTxts"] := []
    gw := contentW - 28
    ; one word-wrapped Text per sub-tab; the per-page content fits
    ; the fixed page box
    guide.UseTab(1)
    App.CurTab := "Guide"
    App.Ui["GuideTxts"].Push(g.Add("Text", XC(10) YC(10) " w" gw " h" (tabH - 76) " " TransOpt() " -Wrap", "GETTING STARTED`n- ZxCMC maps keys to commands and other keys, manages macros, hotstrings, pixel triggers and profiles.`n- Everything lives in keybinds.cfg next to this script`n- Use Save to write it, Load to re-read it, and profile Save/Import for variants.`n`nQUICK START`n- Press + Add Binding, pick a trigger type, enter the action, Save`n- F1 shows/hides this window at any time (you can even rebind F1 itself)`n- Everything is reachable from the tray menu too`n`nTHE FOUR CONCEPTS`n- BINDINGS: a trigger (hotkey, hotstring or pixel) fires an action`n- MACROS: reusable Send sequences, built action-by-action in the Builder`n- PROFILES: independent sets of bindings, macros and settings`n- TRIGGERS: what makes something fire - key press, typed text, or a pixel turning a color`n`nWHERE THINGS LIVE`n- Command Mapper tab: hotkey/hotstring/pixel -> command bindings`n- Key Remapper tab: hotkey -> key/macro output bindings`n- Hotstrings tab: typed-text triggers and their replacements`n- Macros tab: the macro library (New..., Edit..., Builder...)`n- Profiles tab: save/switch/clone/import/export profiles`n- TGM import tab: translate TGMacro project files (.tgmacroproj / .tgm) into remaps and macros"))
    guide.UseTab(2)
    App.CurTab := "Guide"
    App.Ui["GuideTxts"].Push(g.Add("Text", XC(10) YC(10) " w" gw " h" (tabH - 76) " " TransOpt() " -Wrap", "KEY SYNTAX`n- AHK symbols: # = Win, ^ = Ctrl, ! = Alt, + = Shift (example: #^G = Win+Ctrl+G)`n- Text syntax also accepted: WIN+CTRL+ALT+G, with or without plus signs`n- Single characters written as-is: A-Z, 0-9`n`nKEY NAMES`n- Multi-character keys use their full names: Escape, Tab, Enter, Space, Backspace, Delete, Insert, Home, End, PgUp, PgDn, arrows, F1-F24`n- Numpad: Numpad0-9, NumpadEnter, NumpadAdd/Sub/Mult/Div/Dot, NumpadIns/Del/Up/Down/Left/Right/Home/End/PgUp/PgDn`n- System: AppsKey, PrintScreen, Pause, ScrollLock, CapsLock`n- Mouse: LButton, RButton, MButton, XButton1, XButton2`n- Media/Internet: Media_Play_Pause, Media_Next/Prev/Stop, Volume_Mute/Up/Down, Browser_Back/Forward/Refresh/Stop/Search/Favorites/Home`n`nREMAP OUTPUTS`n- Single key: G, !F4, ^c`n- Repeat form: !Tab 2 holds Alt and presses Tab twice`n- Macro string: sent as-is, e.g. {Enter}{Enter}abc`n`nWINDOW SCOPES`n- Append [wintitle] to scope a binding to one program: #Z[ahk_exe chrome.exe];start chrome`n- Works for hotkey AND hotstring triggers`n- The binding only fires while that window is active`n`nCONFIG GRAMMAR`n- key;action  - one binding per line`n- *key;action  - the * prefix saves the binding DISABLED`n- A line of 3+ dashes separates command from key-remap sections`n- [Profile:Name] starts a new profile; [Macros] is the legacy global-macro section (read into Default)`n- macro:Name;sequence and set:Key;Value lines store per-profile macros/settings`n- {SEMICOLON} escapes a literal semicolon inside an action"))
    guide.UseTab(3)
    App.CurTab := "Guide"
    App.Ui["GuideTxts"].Push(g.Add("Text", XC(10) YC(10) " w" gw " h" (tabH - 76) " " TransOpt() " -Wrap", "COMMAND PREFIXES (Command Mapper actions)`n- &command  runs through the shell selected in Settings, hidden or visible per the console setting`n- Bash commands are syntax-checked (bash -n) before running`n- >text  sends text/keys instead of running a program`n- @code  runs AutoHotkey code via a temporary .ahk file (not available in compiled builds)`n- Doubled prefix (&&, >>, @@) passes the character through to the default handler`n- No prefix: hidden cmd.exe (Windows) / selected shell (Keysharp)`n`nSHELLS`n- The Settings tab selects the shell for & commands (cmd.exe or PowerShell on Windows; on Linux/macOS the list is discovered from the system)`n- bash is validated with bash -n before every run - syntax errors are reported and the command is NOT executed`n- rw: runs a command and WAITS for it to finish before the next macro action; run: proceeds immediately`n`nKEY REMAP REPEAT`n- !Tab 2 = press Tab twice with Alt held`n- Repeat-while-held: the Settings tab toggles whether holding the trigger key keeps repeating the output, with buffer/delay values (per-profile)"))
    guide.UseTab(4)
    App.CurTab := "Guide"
    App.Ui["GuideTxts"].Push(g.Add("Text", XC(10) YC(10) " w" gw " h" (tabH - 76) " " TransOpt() " -Wrap", "MACROS`n- A macro is a reusable Send sequence stored in the macro library (Macros tab)`n- Bindings reference macros by name: a Key Remap output of macro:Name replays it`n- Editing a macro instantly updates every binding that uses it`n`nTHE BUILDER (Builder... button)`n- Build macros one action at a time: Key press (with hold duration), Key down, Key up, Wait (ms), Run command (with wait-until-return), Mouse move (X/Y, relative, hold a key while moving), Sequence (raw Send string)`n- Loop start / Loop end wrap a part of the sequence; loops need unique names`n- Endloop must match the innermost open loop, every loop must be closed before saving`n- Clone duplicates the selected action(s) in place; a multi-selection pastes after the last one`n- Test run executes the current sequence once`n`nTRIGGER MODES (per macro)`n- On key press: fires when the assigned key goes down`n- On key release: fires when the assigned key goes up`n- Repeat while held: repeats with per-macro buffer/delay`n- Pixel watch: fires while the pixel at X,Y turns to / turns from a color; the watcher polls while ZxCMC runs`n- Pixel capture may be unavailable on some compositors (watcher disables itself and logs once)`n`nMACRO GRAMMAR (stored per profile)`n- trg:press|release|repeat  trigger mode`n- rbuf:ms / rdel:ms  repeat buffer/delay`n- px:x,y,RRGGBB,to|from  pixel trigger`n- kd:Key / ku:Key / kp:Key[:holdMs]  key actions`n- w:ms  wait`n- run:cmd / rw:cmd  shell (async / wait)`n- mm:x,y,rel|abs[,hold:Key]  mouse move`n- loop:Name:Count ... endloop:Name  repetition`n- sq:string  raw Send sequence`n- snd:string  full AHK Send() syntax ({Raw}/{Blind}/{Text}, {VK}/{SC}/{U+}/{ASC nnnnn}, DownR/DownTemp; advanced mode only)`n- A literal | inside a parameter is stored as {PIPE}"))
    guide.UseTab(5)
    App.CurTab := "Guide"
    App.Ui["GuideTxts"].Push(g.Add("Text", XC(10) YC(10) " w" gw " h" (tabH - 76) " " TransOpt() " -Wrap", "HOTSTRINGS`n- A hotstring fires when you TYPE its trigger text anywhere, then an ending character (space, Enter, etc.)`n- Set the Trigger type to Hotstring in the binding editor and type the trigger text`n- Replacement actions follow the binding grammar: >text sends text/keys, no prefix runs a command, & runs via the selected shell, macro:Name replays a library macro`n- The Hotstrings tab lists every hotstring binding with New/Edit/Delete/Toggle`n- Scope works for hotstrings too: [wintitle] limits where the text triggers`n`nPIXEL TRIGGERS`n- Trigger type Pixel: the binding fires when the screen pixel at X,Y turns to (or turns from) a color RRGGBB`n- Polls continuously while ZxCMC runs; fires once per transition and re-arms when the color clears`n- A pixel watcher disables itself (with one log entry) on platforms where pixel capture is unavailable`n`nHOTKEY TRIGGERS`n- The classic form: a hotkey (e.g. #^G) fires the action on key press`n- Multiple bindings may share a hotkey: the LATEST enabled binding wins`n- Per-app scoping via [wintitle]`n- Interception (editor dropdown): ~ passthrough, $ force hook, * wildcard; combinable - the keybind field shows the prefix (~#F), the cfg stores it as a suffix (B~$)`n- Output Send mode (advanced, Key Remap only): a per-remap override, right of Intercept"))
    guide.UseTab(6)
    App.CurTab := "Guide"
    App.Ui["GuideTxts"].Push(g.Add("Text", XC(10) YC(10) " w" gw " h" (tabH - 76) " " TransOpt() " -Wrap", "PROFILES`n- A profile bundles bindings, macros AND the three repeat settings`n- Active profile: pick from the dropdown and press Switch (or use the tray menu)`n- New profile...: create from current settings, clone an existing profile, or start empty`n- Save: writes the active profile (one-time warning before saving into Default)`n- Save As...: copy the active profile under a new name and switch to it`n- Rename: type a new name for the ACTIVE profile (disabled for Default)`n- Export... / Import...: single-profile config files, merge-on-import`n- Delete / Clear: removes a non-Default profile (Default is cleared instead)`n- Save to... (sidebar): copies the SELECTED bindings/macros/hotstrings into any profile without switching`n`nSTORAGE`n- Profiles live as [Profile:Name] sections in keybinds.cfg`n- The Default profile is the headerless section at the top`n- macro:Name and set:Key lines inside a section carry its macros and settings`n- Profiles also carry the shell selection, console visibility and (advanced) default Send mode`n- Undo (Ctrl+Z) covers profile operations"))
    guide.UseTab(7)
    App.CurTab := "Guide"
    App.Ui["GuideTxts"].Push(g.Add("Text", XC(10) YC(10) " w" gw " h" (tabH - 76) " " TransOpt() " -Wrap", "USING THE WINDOW`n- F1 hides/shows this window (rebindable)`n- Click a row to select; Ctrl+click or Shift+click selects several`n- Double-click a row, or press Enter, to edit; Del deletes the selected rows`n- Right-click a row to toggle/edit/delete that one binding`n- Suspend (sidebar) pauses all trigger interception until unsuspended - F1, the window and the tray stay live`n- Ctrl+Z undoes the last change (10 levels)`n- The Filter box above each list narrows rows as you type`n- Resize the window freely; the lists follow (the Usage Guide content sets the lower limit)`n`nSETTINGS TAB`n- Repeat outputs/buffer/delay: per-profile remap repeat behavior`n- Run at startup: creates the per-user Startup shortcut (no admin needed)`n- Shell for & commands + console visibility (both per profile)`n- Start as suspended and Autosave: trigger/persistence defaults`n- Advanced mode: reveals the default Send mode (per profile); per-remap and per-action Send modes and the builder AHK Send action are advanced too`n`nFILES`n- keybinds.cfg: bindings, remaps, macros, profiles (UTF-8)`n- zxcmcsettings.ini: settings (BOM-less UTF-8 in this port; the .ahk uses UTF-16)`n- theme.cfg: optional colors; Auto=1 follows Windows dark/light mode`n- errors: error.log inside the ZxCMC folder of the OS application-data directory`n- icons\gear.ico / keyboard.ico: list icons (missing icons degrade silently)"))
    guide.UseTab()
    App.CurTab := "Guide"
    SetUIThemeFont(g, "s10 c" App.Theme["Text"])

    ; -- Tab 3: Hotstrings (triggers typed as text) --
    tabs.UseTab(3)
    App.CurTab := "Top"
    App.Ui["HsNewBtn"] := g.Add("Button", XC(10) YC(46) " w110 h28" BtnBg(), "New...")
    App.Ui["HsNewBtn"].OnEvent("Click", HsNew)
    App.Ui["HsEditBtn"] := g.Add("Button", XC(134) YC(46) " w110 h28" BtnBg(), "Edit...")
    App.Ui["HsEditBtn"].OnEvent("Click", HsEditSelected)
    App.Ui["HsDelBtn"] := g.Add("Button", XC(258) YC(46) " w110 h28" BtnBg(), "Delete")
    App.Ui["HsDelBtn"].OnEvent("Click", HsDeleteSelected)
    App.Ui["HsTglBtn"] := g.Add("Button", XC(382) YC(46) " w110 h28" BtnBg(), "Toggle")
    App.Ui["HsTglBtn"].OnEvent("Click", HsToggleSelected)
    App.LV_Hotstrings := g.Add("ListView", XC(10) YC(82) " w" inW " h" lvH " NoSortHdr +Background" App.Theme["Background"]
        , ["Trigger", "Output", "Status"])
    App.LV_Hotstrings.ModifyCol(1, 200)
    App.LV_Hotstrings.ModifyCol(2, lvW - 200 - 90 - 26)
    App.LV_Hotstrings.ModifyCol(3, 90)
    App.LV_Hotstrings.OnEvent("DoubleClick", HsDoubleClick)
    App.Ui["EmptyHs"] := g.Add("Text", XC(10) YC(82 + (lvH // 2) - 11) " w" inW " h22" TextColorOpt("Hint") " " TransOpt() " Center"
        , "No hotstrings yet - press New...")
    App.Ui["EmptyHs"].Visible := false

    ; -- Tab 4: Macros (user request) - the global macro library --
    tabs.UseTab(4)
    App.CurTab := "Top"
    ; ONE row, compact (user request), Builder first; the row ends at
    ; ~510px so the tab can still shrink below the default window size
    App.Ui["MacroBuilderBtn"] := g.Add("Button", XC(10) YC(46) " w110 h28" BtnBg(), "Builder...")
    App.Ui["MacroBuilderBtn"].OnEvent("Click", MacroNewStructured)
    App.Ui["MacroEditBtn"] := g.Add("Button", XC(134) YC(46) " w110 h28" BtnBg(), "Edit...")
    App.Ui["MacroEditBtn"].OnEvent("Click", MacroEditSelected)
    App.Ui["MacroDelBtn"] := g.Add("Button", XC(258) YC(46) " w110 h28" BtnBg(), "Delete")
    App.Ui["MacroDelBtn"].OnEvent("Click", MacroDeleteSelected)
    App.Ui["MacroRunBtn"] := g.Add("Button", XC(382) YC(46) " w110 h28" BtnBg(), "Run once")
    App.Ui["MacroRunBtn"].OnEvent("Click", MacroRunSelected)
    App.Ui["MacroAssignBtn"] := g.Add("Button", XC(506) YC(46) " w110 h28" BtnBg(), "Assign...")
    App.Ui["MacroAssignBtn"].OnEvent("Click", MacroAssignSelected)
    App.LV_Macros := g.Add("ListView", XC(10) YC(82) " w" inW " h" lvH " NoSortHdr +Background" App.Theme["Background"]
        , ["Name", "Chars", "Preview"])
    App.LV_Macros.ModifyCol(1, 170)
    App.LV_Macros.ModifyCol(2, 60)
    App.LV_Macros.ModifyCol(3, lvW - 170 - 60 - 26)
    App.LV_Macros.OnEvent("DoubleClick", MacroDoubleClick)
    App.Ui["EmptyMac"] := g.Add("Text", XC(10) YC(82 + (lvH // 2) - 11) " w" inW " h22" TextColorOpt("Hint") " " TransOpt() " Center"
        , "No macros yet - press Builder...")
    App.Ui["EmptyMac"].Visible := false
    tabs.UseTab()
    App.CurTab := "Top"

    ; -- Tab 8: TGM import (TGMacro project interpreter) --
    tabs.UseTab(8)
    App.CurTab := "Top"
    g.Add("Text", XC(10) YC(16) " w" inW " h44 " TransOpt() " -Wrap"
        , "Imports TGMacro project files (.tgmacroproj / .tgm). Pure key-press macros become 1:N remaps,`nthe rest become structured macro sequences; triggers, waits, mouse moves and text are mirrored.")
    App.Ui["TgmFileBtn"] := g.Add("Button", XC(10) YC(70) " w190 h28" BtnBg(), "Select TGMacro file...")
    App.Ui["TgmFileBtn"].OnEvent("Click", TgmSelectFile)
    App.Ui["TgmReviewBtn"] := g.Add("Button", XC(210) YC(70) " w140 h28" BtnBg(), "Review results...")
    App.Ui["TgmReviewBtn"].OnEvent("Click", TgmReviewResults)
    App.Ui["TgmPath"] := g.Add("Edit", XC(360) YC(73) " w" (inW - 370) " h22 ReadOnly " EditColors(), "")
    App.Ui["TgmBrief"] := g.Add("Edit", XC(10) YC(112) " w" inW " h" (lvH - 122) " ReadOnly Multi -Wrap " EditColors("Background")
        , "No TGMacro file imported yet.`n`n1. Select a TGMacro project file (.tgmacroproj / .tgm)`n2. The briefing shows what the file contains`n3. The results window lists every macro - uncheck what to skip, then Proceed imports into the CURRENT profile")
    tabs.UseTab()
    App.CurTab := "Top"

    ; ---- bottom status strip (UI 2) ----
    statusY := contentY + tabH + 6
    statusW := contentX + contentW - marginX
    App.Ui["Status"] := g.Add("Text", "x" marginX " y" statusY " w" statusW " h24 " TransOpt() TextColorOpt(), "")

    ; ---- window events + hidden Default button for Enter (UI 4) ----
    g.OnEvent("Close", HideGui)
    g.OnEvent("Escape", HideGui)
    g.OnEvent("Size", GuiSize)
    g.Add("Button", "Hidden Default", "OK").OnEvent("Click", LvEnter)
}

; Initial window size, capped to the screen (user request: automatic
; sizing for smaller screens). The floor matches the MinSize option.
InitialWinSize() {
    w := Max(800, Min(Consts.WinW, A_ScreenWidth - 80))
    h := Max(600, Min(Consts.WinH, A_ScreenHeight - 120))
    return "w" w " h" h
}

; Dynamic layout on window resize (user request): the tab control,
; both ListViews with their filter edits and empty-state hints, the
; guide sub-tabs, the pinned Exit button and the status strip follow
; the actual client size. The sidebar and the Settings rows keep
; their fixed geometry. The numeric constants MUST mirror the
; BuildMainGui layout constants (D-06) - they are repeated here
; because build-time locals do not survive into the event callback.
GuiSize(g, minMax, w, h) {
    ; minMax is deliberately NOT used as a guard: the Win32 mapping
    ; (1 = minimized) does not necessarily hold on other toolkits, and
    ; an early return on minMax=1 left the layout fully static while
    ; resizing (user report: shrinking cut the bottom off). Guard on
    ; the actual client size instead. Omitted x/y in Move() preserve
    ; the xc/yc container-relative anchors used by the .ks tab content.
    ; * empty-hint centering is no longer coordinate-based: the hints
    ;   are full-LV-width Center-aligned Texts; GuiSize follows only
    ;   their width + y (explicit Move x proved frame-ambiguous on
    ;   the Windows backend - user report, round 123).
    if (!IsObject(App.MainGui) || g != App.MainGui)
        return
    if (w < 420 || h < 480)
        return
    try {
        pad := 12
        contentX := 160
        contentY := 10
        marginX := 14
        bandH := 42                       ; status strip band
        tabW := w - contentX - marginX
        tabsH := h - contentY - bandH
        lvW := tabW - 24                   ; 10-12px in-tab margins
        lvY := 82                          ; in-tab y of the ListViews
        lvH := tabsH - lvY - pad
        ; FIXED-POSITION children move FIRST: GTK clamps a container's
        ; shrink to its children's CURRENT extents, so anything pinned
        ; low must be out of the way before the tall content shrinks.
        if App.Ui.Has("ExitBtn")
            App.Ui["ExitBtn"].Move(marginX, h - 74)   ; 10px above the status strip
        if App.Ui.Has("Status")
            App.Ui["Status"].Move(marginX, h - 34, w - marginX * 2, 24)
        ; * NO Settings anchoring anymore (v0.2.6, user request): the
        ;   v0.2.2 right-border delta-anchoring (dx := tabW - 726)
        ;   moved every Settings control by that delta whenever the
        ;   real window width differed from the 900px design width -
        ;   tiling WMs, maximized starts, HiDPI-reported sizes - which
        ;   pushed the buttons/edits/dropdowns clean off the tab and
        ;   left only the (unanchored) labels visible. The single-
        ;   column Settings stack keeps its fixed design x, and the
        ;   new AutoScroll gui option absorbs any vertical overflow.
        ; CONTENT FIRST, tab control LAST: on GTK the tab control's
        ; shrink gets clamped by its current content, so resizing
        ; the lists before the tab lets both shrink (user report:
        ; past a certain height the lists resized but the tab did not).
        ; Omitted x in every Move preserves the xc anchors; the empty
        ; hints are full-LV-width Center-aligned Texts now - their
        ; centering follows the LV with NO coordinate math (frame-proof
        ; on every backend - round 123).
        try {
            if App.Ui.Has("FilterCmd") {
                App.Ui["FilterCmd"].Move(, , lvW - 60)
                App.LV_Cmd.Move(, , lvW, lvH)
                if App.Ui.Has("EmptyCmd")
                    App.Ui["EmptyCmd"].Move(, contentY + lvY + (lvH // 2) - 11, lvW, 22)
            }
        } catch as ErrC {
            LogError("resize cmd list: " ErrC.Message)
        }
        try {
            if App.Ui.Has("FilterKey") {
                App.Ui["FilterKey"].Move(, , lvW - 60)
                App.LV_Key.Move(, , lvW, lvH)
                if App.Ui.Has("EmptyKey")
                    App.Ui["EmptyKey"].Move(, contentY + lvY + (lvH // 2) - 11, lvW, 22)
            }
        } catch as ErrK {
            LogError("resize key list: " ErrK.Message)
        }
        try {
            if App.Ui.Has("SetTabs")
                App.Ui["SetTabs"].Move(, , tabW - 8, tabsH - 36)
            if App.Ui.Has("GuideTabs")
                App.Ui["GuideTabs"].Move(, , tabW - 8, tabsH - 36)
            if App.Ui.Has("GuideTxts") {
                gw := lvW - 14
                for , gt in App.Ui["GuideTxts"]
                    gt.Move(, , gw)
            }
        } catch as ErrG {
            LogError("resize guide: " ErrG.Message)
        }
        try {
            if IsObject(App.LV_Hotstrings) {
                App.LV_Hotstrings.Move(, , lvW, lvH)
                App.LV_Hotstrings.ModifyCol(2, lvW - 200 - 90 - 26)
                if App.Ui.Has("EmptyHs")
                    App.Ui["EmptyHs"].Move(, contentY + lvY + (lvH // 2) - 11, lvW, 22)
            }
        } catch as ErrHs {
            LogError("resize hotstrings list: " ErrHs.Message)
        }
        try {
            if IsObject(App.LV_Macros) {
                App.LV_Macros.Move(, , lvW, lvH)
                App.LV_Macros.ModifyCol(3, lvW - 170 - 60 - 26)
                if App.Ui.Has("EmptyMac")
                    App.Ui["EmptyMac"].Move(, contentY + lvY + (lvH // 2) - 11, lvW, 22)
            }
        } catch as ErrM {
            LogError("resize macros list: " ErrM.Message)
        }
        try App.LV_Cmd.ModifyCol(2, lvW - 150 - 64 - 150 - 26)
        try App.LV_Key.ModifyCol(2, lvW - 150 - 64 - 150 - 26)
        ; Tab control: Move first, Opt fallback second - if both fail,
        ; say so visibly (user report: vertical shrink never applied)
        try App.Ui["Tab"].Move(contentX, contentY, tabW, tabsH)
        catch as ErrT {
            try App.Ui["Tab"].Opt("w" tabW " h" tabsH)
            catch as ErrT2 {
                LogError("tab resize: " ErrT.Message " / " ErrT2.Message)
                SetStatus("Tab resize unsupported on this build")
            }
        }
    } catch as Err {
        LogError("resize: " Err.Message)
    }
}

; Tooltips (UI 5): Tips class from the facts file, applied to the
; Repeat/Startup buttons, the shell controls and the filter boxes.
InstallTips() {
    Tips.Init(App.MainGui)
    Tips.AddTip(App.Ui["RepeatBtn"], "While held, a remapped key keeps repeating its output (remaps only; uses the buffer/delay settings).")
    Tips.AddTip(App.Ui["StartupBtn"], "Create or remove the per-user Startup shortcut (no admin privileges needed).")
    Tips.AddTip(App.Ui["ShellDDL"], "Shell used for & command actions; the list shows the shells detected on this device.")
    Tips.AddTip(App.Ui["ShellVisBtn"], "Show or hide the console window when & commands run.")
    Tips.AddTip(App.Ui["StartSuspBtn"], "Start with all trigger interception paused; unsuspend manually to arm the triggers.")
    Tips.AddTip(App.Ui["AutosaveBtn"], "Save keybinds.cfg automatically after every change, silently.")
    Tips.AddTip(App.Ui["AdvBtn"], "Reveals the default Send mode (per profile) and the advanced output options.")
    Tips.AddTip(App.Ui["UiSoundsBtn"], "Play a distinct confirmation beep for every UI-function keybind.")
    Tips.AddTip(App.Ui["FilterCmd"], "Type to filter the command list by key, command or window scope.")
    Tips.AddTip(App.Ui["FilterKey"], "Type to filter the remap list by key, output or window scope.")
}

; * Single bulk refresh for every list surface (BUG-01: callers
;   never refresh mid-batch; this is the only fill path).
RefreshGuiData() {
    if !IsObject(App.MainGui)
        return
    profile := ActiveProfileMap()
    FillBindingList(App.LV_Cmd, profile, "cmd", App.Filter_Cmd, App.Ui.Has("EmptyCmd") ? App.Ui["EmptyCmd"] : 0)
    FillBindingList(App.LV_Key, profile, "key", App.Filter_Key, App.Ui.Has("EmptyKey") ? App.Ui["EmptyKey"] : 0)
    FillMacroList()
    FillHotstringList()
    FillProfilesTab()
    RebuildPixelWatchers()
    PopulateProfileDDL()
}

FillBindingList(LV, profile, type, filter, emptyCtrl) {
    if !IsObject(LV)
        return
    LV.Opt("-Redraw")
    LV.Delete()
    needle := StrUpper(filter)
    shown := 0
    total := 0
    for , b in profile {
        if (b["Type"] != type)
            continue
        if (SubStr(b["Key"], 1, 3) = "hs:" || SubStr(b["Key"], 1, 3) = "px:")
            continue   ; hotstring/pixel triggers have their own surfaces
        total++
        if (needle != "") {
            hay := StrUpper(b["Key"] . b["Action"] . b["Scope"])
            if !InStr(hay, needle)
                continue
        }
        opt := App.Icons ? "Icon" (type = "cmd" ? 1 : 2) : ""
        LV.Add(opt, b["Key"], b["Action"], b["Enabled"] ? "Enabled" : "Disabled", b["Scope"])
        shown++
    }
    LV.Opt("+Redraw")
    ; empty state (UI 7): centered overlay hint (user-confirmed form)
    if IsObject(emptyCtrl) {
        if (shown = 0) {
            emptyCtrl.Text := (total > 0) ? "No matches for the current filter" : "No bindings yet - press + Add Binding"
            emptyCtrl.Visible := true
        } else {
            emptyCtrl.Visible := false
        }
    }
}

; Row -> binding resolution: Key (col 1) + Window (col 4) text
; plus the tab's type. Bindings always have unique ids.
BindingIdFromRow(LV, row) {
    try {
        key := LV.GetText(row, 1)
        scope := LV.GetText(row, 4)
        type := (LV = App.LV_Cmd) ? "cmd" : "key"
        return type "|" key "|" scope
    } catch as Err {
        LogError("row lookup failed: " Err.Message)
        return ""
    }
}

; ListView of the current tab (0 on Settings / Usage Guide).
CurrentTabLV() {
    if (App.CTab = 1)
        return App.LV_Cmd
    if (App.CTab = 2)
        return App.LV_Key
    return 0
}

; FocusedCtrl guard (facts R6): wrap in try/catch + IsObject.
FocusedCtrlIs(ctrl) {
    try {
        f := App.MainGui.FocusedCtrl
        return IsObject(f) && (f = ctrl)
    } catch as Err {
        return false
    }
}

; Settings-tab profile DDL (re-populated on every profile change).
PopulateProfileDDL() {
    if !App.Ui.Has("ProfileDDL")
        return
    try {
        ddl := App.Ui["ProfileDDL"]
        names := []
        for name, profile in App.Profiles
            names.Push(name)
        ddl.Delete()
        if (names.Length > 0)
            ddl.Add(names)
        idx := 1
        for i, name in names {
            if (name = App.ActiveProfile)
                idx := i
        }
        if (names.Length > 0)
            ddl.Choose(idx)
    } catch as Err {
        LogError("profile DDL: " Err.Message)
    }
}

; =============================================================
; 9. GUI events
; =============================================================

; Tab change: remember the active tab (Add-Binding prefill and the
; Del/Enter scoping). A non-integer value can only mean a broken
; toolkit - fall back to tab 1 instead of crashing.
TabCh(ctrl, *) {
    v := ctrl.Value
    App.CTab := IsInteger(v) ? Integer(v) : 1
}

; Filter text change: remember the needle, then one bulk refresh.
OnFilterCmdChange(ctrl, *) {
    App.Filter_Cmd := ctrl.Value
    RefreshGuiData()
}

; Filter text change: remember the needle, then one bulk refresh.
OnFilterKeyChange(ctrl, *) {
    App.Filter_Key := ctrl.Value
    RefreshGuiData()
}

; Caption updates only through .Text - never .Value (BUG-02).
ToggleRepeat(*) {
    App.Settings["DoRepeatOutputs"] := App.Settings["DoRepeatOutputs"] ? 0 : 1
    SyncProfileSetting("DoRepeatOutputs")
    if App.Ui.Has("RepeatBtn")
        App.Ui["RepeatBtn"].Text := App.Settings["DoRepeatOutputs"] ? "Disable" : "Enable"
    SetStatus(App.Settings["DoRepeatOutputs"] ? "Repeat while held: on" : "Repeat while held: off")
}

; Idempotent integer sync from the UpDown controls (Keysharp: one
; standalone NumericUpDown per row - no buddy Edit - and its Change
; handler is the single sync path; extra-defect fix retained: the
; old Submit(false) result was discarded, values never synced).
SyncEditSetting(settingKey, editName, minV, maxV) {
    if !App.Ui.Has(editName)
        return
    ; the Edit Text may arrive as an Integer, a plain string or
    ; decimal text like "250.0" - parse defensively (garbage reads
    ; as below-range, then clamps to min)
    v := SafeInt(App.Ui[editName].Text, minV - 1)
    if (v < minV)
        v := minV
    if (v > maxV)
        v := maxV
    App.Settings[settingKey] := v
    SyncProfileSetting(settingKey)   ; write-through to the active profile
}

OnRepeatBufChange(*) {
    SyncEditSetting("RepeatBuffer", "RepeatBuf", 0, 1000)
}

OnRepeatDelayChange(*) {
    SyncEditSetting("RepeatDelay", "RepeatDelay", 0, 500)
}

; Startup toggle (BUG-03): the flag flips ONLY after the file op
; succeeds inside try/catch; failures surface via status + log.
ToggleStartup(*) {
    want := App.Settings["DoStartup"] ? 0 : 1
    try {
        if (want && !FileExist(App.StartupLnk))
            FileCreateShortcut(A_ScriptFullPath, App.StartupLnk, A_ScriptDir, "--silent", App.Name " startup entry")
        else if (!want && FileExist(App.StartupLnk))
            FileDelete(App.StartupLnk)
        App.Settings["DoStartup"] := want
        if App.Ui.Has("StartupBtn")
            App.Ui["StartupBtn"].Text := want ? "Disable" : "Enable"
        SetStatus(want ? "Run at startup: enabled" : "Run at startup: disabled")
    } catch as Err {
        LogError("startup toggle failed: " Err.Message)
        SetStatus("Startup toggle failed - see error log")
    }
}

; Shell DDL change: persist the selected shell Id. The index is
; bounds-checked - never trust a toolkit-provided index.
OnShellDDLChange(ctrl, *) {
    idx := ctrl.Value
    if (idx >= 1 && idx <= App.Shells.Length)
        App.Settings["ShellCmd"] := App.Shells[idx]["Id"]
    SyncProfileSetting("ShellCmd")   ; shells are per-profile now
    SetStatus("Shell for & commands: " ctrl.Text)
}

; Console visibility flip for & commands (Hidden/Visible face).
ToggleShellVis(*) {
    App.Settings["ShellHidden"] := App.Settings["ShellHidden"] ? 0 : 1
    SyncProfileSetting("ShellHidden")   ; per-profile now
    if App.Ui.Has("ShellVisBtn")
        App.Ui["ShellVisBtn"].Text := App.Settings["ShellHidden"] ? "Hidden" : "Visible"
    SetStatus("& commands will run " (App.Settings["ShellHidden"] ? "hidden" : "visible"))
}

; * Custom suspend - NOT AHK's Suspend(): F1, the window, the tray and
;   the recorder keep working; only the user's triggers stop
;   intercepting and responding.
SuspendTriggers() {
    if (App.Suspended)
        return
    App.Suspended := true
    UnregisterAllHotkeys()   ; hotkey variants, up-variants, hotstrings
    App.PixelWatchers := []  ; watchers stop re-arming
    if App.Ui.Has("SuspendBtn")
        App.Ui["SuspendBtn"].Text := "Unsuspend"
    SetStatus("Triggers suspended")
}

; Lift the custom suspend: re-register the active profile's triggers.
UnsuspendTriggers() {
    if (!App.Suspended)
        return
    App.Suspended := false
    RegisterAllHotkeys()
    RebuildPixelWatchers()
    if App.Ui.Has("SuspendBtn")
        App.Ui["SuspendBtn"].Text := "Suspend"
    SetStatus("Triggers active")
}

; Suspend button (the old Apply slot): toggle the custom suspend.
ToggleSuspendBtn(*) {
    App.Suspended ? UnsuspendTriggers() : SuspendTriggers()
}

; Settings row 7: launch suspended until manually unsuspended.
ToggleStartSuspended(*) {
    App.Settings["StartSuspended"] := App.Settings["StartSuspended"] ? 0 : 1
    if App.Ui.Has("StartSuspBtn")
        App.Ui["StartSuspBtn"].Text := App.Settings["StartSuspended"] ? "Disable" : "Enable"
    SaveSettings()
    SetStatus(App.Settings["StartSuspended"] ? "Start as suspended: on" : "Start as suspended: off")
}

; Settings row 8: save after changes, silently (no status feedback).
ToggleAutosave(*) {
    App.Settings["Autosave"] := App.Settings["Autosave"] ? 0 : 1
    if App.Ui.Has("AutosaveBtn")
        App.Ui["AutosaveBtn"].Text := App.Settings["Autosave"] ? "Disable" : "Enable"
    SaveSettings()
    if (App.Settings["Autosave"] && App.IsDirty)
        SetTimer(AutosaveFire, -500)
    SetStatus(App.Settings["Autosave"] ? "Autosave: on" : "Autosave: off")
}

; Settings row 9: reveal/hide the advanced settings (INI-persisted).
; * ON re-reads the profile's advanced settings immediately (they
;   were skipped while the mode was off); OFF resets the Send mode
;   to the engine default (Input).
ToggleAdvancedMode(*) {
    App.Settings["AdvancedMode"] := App.Settings["AdvancedMode"] ? 0 : 1
    SaveSettings()
    adv := App.Settings["AdvancedMode"]
    if App.Ui.Has("AdvBtn")
        App.Ui["AdvBtn"].Text := adv ? "Disable" : "Enable"
    if App.Ui.Has("SendModeLbl")
        App.Ui["SendModeLbl"].Visible := adv
    if App.Ui.Has("SendModeDDL")
        App.Ui["SendModeDDL"].Visible := adv
    if (adv) {
        SetProfileView(App.ActiveProfile)
        ApplyDefaultSendMode()
        RefreshSettingsWidgets()
        SetStatus("Advanced mode: on")
    } else {
        try SendMode("Input")
        SetStatus("Advanced mode: off")
    }
}

; Default Send mode DDL (advanced): per-profile via write-through.
OnSendModeChange(ctrl, *) {
    App.Settings["SendMode"] := ctrl.Text
    SyncProfileSetting("SendMode")
    ApplyDefaultSendMode()
    SetStatus("Default Send mode: " ctrl.Text)
}

; * Re-sync the Settings tab widgets with App.Settings - needed on
;   profile switches now that shell, console and Send mode are
;   per-profile. Choose() re-fires the Change handlers with the
;   same values (idempotent write-through).
RefreshSettingsWidgets() {
    if !App.Ui.Has("ShellDDL")
        return
    try {
        idx := 1
        for i, sh in App.Shells {
            if (sh["Id"] = App.Settings["ShellCmd"])
                idx := i
        }
        App.Ui["ShellDDL"].Choose(idx)
        if App.Ui.Has("ShellVisBtn")
            App.Ui["ShellVisBtn"].Text := App.Settings["ShellHidden"] ? "Hidden" : "Visible"
        if App.Ui.Has("RepeatBtn")
            App.Ui["RepeatBtn"].Text := App.Settings["DoRepeatOutputs"] ? "Disable" : "Enable"
        if App.Ui.Has("RepeatBuf")
            App.Ui["RepeatBuf"].Text := String(App.Settings["RepeatBuffer"])
        if App.Ui.Has("RepeatDelay")
            App.Ui["RepeatDelay"].Text := String(App.Settings["RepeatDelay"])
        if App.Ui.Has("SendModeDDL")
            App.Ui["SendModeDDL"].Choose(SmLabelIndex(App.Settings["SendMode"]))
        ; UI-keybind controls are global settings, but keep every tab
        ; honest after a profile switch (same write-through spirit).
        if App.Ui.Has("UiSoundsBtn")
            App.Ui["UiSoundsBtn"].Text := App.Settings["UiSounds"] ? "Disable" : "Enable"
        for , def in UiKeyFuncs() {
            if App.Ui.Has(def[1])
                App.Ui[def[1]].Text := App.Settings[def[1]]
        }
    } catch as Err {
        LogError("settings refresh: " Err.Message)
    }
}

; Profiles tab Switch button: apply the DDL selection ("" = no-op).
OnProfileSwitchBtn(*) {
    if !App.Ui.Has("ProfileDDL")
        return
    SwitchProfile(App.Ui["ProfileDDL"].Text)
}

; F1 hide/show. Never rebuild when the Gui object exists
; (WinExist cannot see hidden windows - extra-defect fix).
ToggleGui(*) {
    if !IsObject(App.MainGui) {
        BuildMainGui()
        ApplyTheme()
        InitRowIcons()
        InstallTips()
        RefreshGuiData()
        App.MainGui.Show(InitialWinSize())
        App.Settings["GuiVisible"] := 1
    } else if (App.Settings["GuiVisible"]) {
        HideGui()
    } else {
        App.MainGui.Show(InitialWinSize())
        App.Settings["GuiVisible"] := 1
    }
}

HideGui(*) {
    if !IsObject(App.MainGui)
        return
    try App.MainGui.Hide()
    catch as Err {
        return   ; hiding failed; leave the visibility flag alone
    }
    App.Settings["GuiVisible"] := 0
    Notify("Running in the background...", App.Name, "Iconi")
}

; --- Keyboard navigation (UI 4) ---

; Enter = hidden Default button; only acts when the current tab's
; ListView has focus, otherwise native behavior applies.
LvEnter(*) {
    lv := CurrentTabLV()
    if !IsObject(lv)
        return
    if !FocusedCtrlIs(lv)
        return
    row := lv.GetNext(0)
    if (row = 0)
        return
    id := BindingIdFromRow(lv, row)
    if (id != "")
        OpenEditor("Edit", id)
}

; Del = delete the selected rows of the focused ListView, else
; pass the keystroke through ($ prefix prevents self-triggering).
LvDelete(*) {
    lv := CurrentTabLV()
    if (IsObject(lv) && FocusedCtrlIs(lv))
        DeleteSelectedBindings()
    else
        Send("{Del}")
}

; Ctrl+Z = undo when a ListView has focus, else passthrough.
LvUndo(*) {
    lv := CurrentTabLV()
    if (IsObject(lv) && FocusedCtrlIs(lv))
        Undo()
    else
        Send("^z")
}

; Double-click a row = open the editor in Edit mode (facts 7a:
; DoubleClick Info carries the row number).
LvDoubleClick(ctrl, info, *) {
    if (info = 0)
        return
    id := BindingIdFromRow(ctrl, info)
    if (id != "")
        OpenEditor("Edit", id)
}

; Right-click a row = popup menu: Toggle / Edit / Delete
; (v2.0 has no ItemClick; ContextMenu gives Item = row, facts 7a).
LvContextMenu(ctrl, item, isRight, x, y, *) {
    if (item = 0)
        return
    id := BindingIdFromRow(ctrl, item)
    if (id = "")
        return
    b := GetBinding(id)
    if !IsObject(b)
        return
    try {
        m := Menu()
        m.Add((b["Enabled"] ? "Disable binding" : "Enable binding"), RowMenuToggle.Bind(id))
        m.Add("Edit...", RowMenuEdit.Bind(id))
        m.Add("Delete", RowMenuDelete.Bind(id))
        m.Show(x, y)
    } catch as Err {
        LogError("row menu: " Err.Message)
    }
}

RowMenuToggle(id, *) {
    b := GetBinding(id)
    if !IsObject(b)
        return
    PushUndo()
    SetBindingEnabled(id, !b["Enabled"])
    RefreshGuiData()
    SetStatus((b["Enabled"] ? "Enabled" : "Disabled") " binding: " b["Key"])
}

RowMenuEdit(id, *) {
    OpenEditor("Edit", id)
}

RowMenuDelete(id, *) {
    PushUndo()
    RemoveBinding(id)
    SetDirty()
    RefreshGuiData()
    SetStatus("Binding deleted")
}

; Sidebar Delete: deletes all SELECTED rows of the current tab
; (multi-select is native in v2.0, facts 7e); confirms only when
; more than one row is selected; one refresh at the end (BUG-01).
DeleteSelectedBindings(*) {
    lv := CurrentTabLV()
    if !IsObject(lv)
        return
    rows := []
    row := lv.GetNext(0)
    while (row != 0) {
        rows.Push(row)
        row := lv.GetNext(row)
    }
    if (rows.Length = 0) {
        SetStatus("No rows selected")
        return
    }
    if (rows.Length > 1) {
        if (MsgBox("Delete " rows.Length " bindings?", App.Name, "YesNo Icon! Default2") != "Yes")
            return
    }
    PushUndo()
    for , r in rows {
        id := BindingIdFromRow(lv, r)
        if (id != "")
            RemoveBinding(id)
    }
    SetDirty()
    RefreshGuiData()
    SetStatus("Deleted " rows.Length " binding(s)")
}

; Sidebar Toggle On/Off: flips every selected row's binding.
ToggleSelectedBindings(*) {
    lv := CurrentTabLV()
    if !IsObject(lv)
        return
    rows := []
    row := lv.GetNext(0)
    while (row != 0) {
        rows.Push(row)
        row := lv.GetNext(row)
    }
    if (rows.Length = 0) {
        SetStatus("No rows selected")
        return
    }
    PushUndo()
    for , r in rows {
        id := BindingIdFromRow(lv, r)
        b := GetBinding(id)
        if IsObject(b)
            SetBindingEnabled(id, !b["Enabled"])
    }
    RefreshGuiData()
    SetStatus("Toggled " rows.Length " binding(s)")
}

; Clear Bindings: clears the ACTIVE profile (confirm kept).
ClearBindings(*) {
    if (MsgBox("Remove all bindings in profile '" App.ActiveProfile "'?", App.Name, "YesNo Icon! Default2") != "Yes")
        return
    PushUndo()
    UnregisterAllHotkeys()
    ActiveProfileMap().Clear()
    SetDirty()
    RefreshGuiData()
    SetStatus("All bindings cleared")
}

; =============================================================
; 9b. Binding editor (features 2 + 5)
; =============================================================

; "+ Add Binding" opens the editor with the CURRENT tab's binding
; type preselected (user request: it always defaulted to Command).
AddBindingClicked(*) {
    pre := Map("Type", (App.CTab = 2) ? "key" : "cmd")
    OpenEditor("Add", "", pre)
}

; Interception-type dropdown entries (Hotkey triggers only). The
; leading ~$* symbol run of each label IS the stored value.
IcpLabels() {
    return ["Unspecified", "~ Passthrough", "$ Force hook", "* Wildcard"
        , "~$ Hook + passthrough", "~* Passthrough + wildcard", "$* Hook + wildcard", "~$* All three"]
}

; Label -> the ~$* symbol run it starts with ("" for Unspecified).
IcpFromLabel(lbl) {
    RegExMatch(lbl, "^[~$*]*", &im)
    return im[0]
}

; Stored ~$* run -> dropdown index (1 = Unspecified for unknowns).
IcpLabelIndex(icp) {
    for i, lbl in IcpLabels() {
        if (IcpFromLabel(lbl) = icp)
            return i
    }
    return 1
}

; Split a leading ~$* interception run off a keybind text; the
; remainder is returned through &key (no prefix -> the whole text).
SplitIcpPrefix(s, &key) {
    if RegExMatch(s, "^[~$*]+", &im) {
        key := SubStr(s, StrLen(im[0]) + 1)
        return im[0]
    }
    key := s
    return ""
}

; * Send-mode labels (doc-verified on BOTH engines): "Unspecified" is
;   NOT a settable SendMode value (v1-only) - it means "plain Send",
;   i.e. never call SendMode (the engine default is Input).
SmLabels() {
    return ["Unspecified", "Input", "Event", "Play", "InputThenPlay"]
}

; "" for anything that is not a real mode (Unspecified included).
SmValid(m) {
    return (m = "Input" || m = "Event" || m = "Play" || m = "InputThenPlay") ? m : ""
}

; Mode -> dropdown index (1 = Unspecified for unknown values).
SmLabelIndex(m) {
    for i, lbl in SmLabels() {
        if (lbl = m)
            return i
    }
    return 1
}

; Split a trailing #SM:Mode (per-token Send mode) off a macro token
; argument. Only ever appended to key-action tokens - a key argument
; can never contain a natural "#SM:" run (keys are \w after modifiers).
SplitTokenSendMode(&arg) {
    if RegExMatch(arg, "#SM:([A-Za-z]+)$", &tmm) {
        m := SmValid(tmm[1])
        arg := SubStr(arg, 1, StrLen(arg) - StrLen(tmm[0]))
        return m
    }
    return ""
}

; * Apply a Send mode for the next output (Advanced mode only).
;   Returns the previous mode for RestoreSendMode - SendMode() itself
;   reports it (doc-verified), so no shadow state is kept.
ApplySendMode(m) {
    if !App.Settings["AdvancedMode"]
        return ""
    m := SmValid(m)
    if (m = "")
        return ""
    try {
        return SendMode(m)
    } catch as Err {
        LogError("SendMode(" m "): " Err.Message)
        return ""
    }
}

; Restore the mode ApplySendMode returned ("" = nothing to restore).
RestoreSendMode(prev) {
    if (prev = "")
        return
    try SendMode(prev)
    catch as Err {
        LogError("SendMode(" prev "): " Err.Message)
    }
}

; * Apply the profile's default Send mode app-wide (Advanced mode
;   only; threads inherit it as their fresh default - doc-verified).
ApplyDefaultSendMode() {
    if !App.Settings["AdvancedMode"]
        return
    try SendMode(SmValid(App.Settings["SendMode"]) != "" ? SmValid(App.Settings["SendMode"]) : "Input")
    catch as Err {
        LogError("SendMode(default): " Err.Message)
    }
}

OpenEditor(mode := "Add", id := "", prefill := 0) {
    st := Map("Mode", mode, "OrigId", "", "Type", "cmd", "Key", "", "Action", "", "Scope", "", "Trig", "hk", "Icp", "", "SendMode", "")
    if (mode = "Edit") {
        b := GetBinding(id)
        if IsObject(b) {
            st["OrigId"] := id
            st["Type"] := b["Type"]
            st["Key"] := b["Key"]
            st["Action"] := b["Action"]
            st["Scope"] := b["Scope"]
            st["Icp"] := BindingIcp(b)
            st["SendMode"] := BindingSendMode(b)
        } else {
            ; diagnostic (user report: edit mode opened empty) - if
            ; this appears in error.log, the row->id lookup failed
            st["Mode"] := "Add"
            LogError("editor: edit-mode binding id not found: '" id "'")
        }
    } else if IsObject(prefill) {
        if prefill.Has("Type")
            st["Type"] := prefill["Type"]
        if prefill.Has("Action")
            st["Action"] := prefill["Action"]
        if prefill.Has("Trig")
            st["Trig"] := prefill["Trig"]
    }
    ; * st stays LOCAL to this dialog. The save handler receives it
    ;   via Bind() so two simultaneously open editors cannot
    ;   cross-contaminate their Mode/OrigId (review finding 4).

    ed := Gui("-MaximizeBox +OwnDialogs", App.Name " - Binding Editor")
    SetWinBg(ed)
    SetUIThemeFont(ed, "s10 c" App.Theme["Text"])

    ed.Add("Text", "x16 y18 w66 h22", "Type:")
    typeDDL := ed.Add("DDL", "x86 y14 w200 vType" FaceBg(), ["Command", "Key Remap"])
    typeDDL.OnEvent("Change", EditorTypeChange)

    ed.Add("Text", "x16 y66 w66 h22 vKeyLbl", "Trigger:")
    trigDDL := ed.Add("DDL", "x86 y60 w200 vTrig Choose1" FaceBg(), ["Hotkey", "Hotstring", "Pixel"])
    trigDDL.OnEvent("Change", EditorTrigChange)
    ed.Add("Text", "x16 y110 w66 h22 vKeyLb2", "Keybind:")
    keyEdit := ed.Add("Edit", "x86 y104 w200 h22 vKeyEdit " EditColors(), st["Key"])
    keyEdit.OnEvent("Change", EditorKeyEditChange)

    ; interception type (Hotkey triggers only): ~ / $ / * prefixes.
    ; * KeyEdit mirrors the dropdown's symbols (two-way sync)
    ed.Add("Text", "x16 y156 w66 h22 vIcpLbl", "Intercept:")
    icpDDL := ed.Add("DDL", "x86 y150 w200 vIcp Choose1" FaceBg(), IcpLabels())
    icpDDL.OnEvent("Change", EditorIcpChange)

    ; per-remap Send mode (advanced): same row, right side
    ed.Add("Text", "x310 y120 w160 h22 vSmLbl", "Send mode (advanced):")
    ed.Add("DDL", "x300 y150 w130 vSm Choose1" FaceBg(), SmLabels())

    ; key picker (feature 2): modifier checkboxes, then the category
    ; and key DDLs stacked VERTICALLY with labels. Spacious layout
    ; (user report: elements stacked over each other): every row gets
    ; a 46-48px pitch so even GTK's taller-than-declared combos
    ; (~30-32px) keep clear separation.
    ed.Add("Text", "x16 y204 w66 h22 vPickerLbl", "Modifiers:")
    ed.Add("CheckBox", "x86 y202 w56 h22 vModCtrl" BtnBg(), "Ctrl")
    ed.Add("CheckBox", "x150 y202 w56 h22 vModAlt" BtnBg(), "Alt")
    ed.Add("CheckBox", "x214 y202 w64 h22 vModShift" BtnBg(), "Shift")
    ed.Add("CheckBox", "x288 y202 w56 h22 vModWin" BtnBg(), "Win")
    for , cbName in ["ModCtrl", "ModAlt", "ModShift", "ModWin"]
        ed[cbName].OnEvent("Click", PickerChange)

    ed.Add("Text", "x16 y252 w66 h22 vCatLbl", "Category:")
    catDDL := ed.Add("DDL", "x86 y246 w200 vKeyCat" FaceBg(), PickerCategoryNames())
    catDDL.OnEvent("Change", EditorCatChange)
    catDDL.Choose(1)
    ed.Add("Text", "x16 y300 w66 h22 vKeyPickLbl", "Key:")
    keyDDL := ed.Add("DDL", "x86 y294 w200 vKeyPick" FaceBg(), PickerKeysForCategory("Letters"))
    keyDDL.OnEvent("Change", PickerChange)

    isCmd := (st["Type"] = "cmd")
    ed.Add("Text", "x16 y346 w400 h22 vActionLabel", isCmd ? "Command to execute:" : "Output key:")
    ; * TWO action edits traded by mapping type (Multi h80 for
    ;   commands, h22 single-line for remap outputs - both at the
    ;   user-tuned y372): a created edit's Multi style cannot be
    ;   toggled at runtime and Opt-based resizing proved unreliable,
    ;   so the type switch trades visibility instead of mutating
    ;   geometry (user report: the build-time height/position never
    ;   followed the type switch).
    ed.Add("Edit", "x86 y372 w320 h80 Multi vActionM " EditColors(), st["Action"])
    ed.Add("Edit", "x86 y372 w320 h22 vActionS " EditColors(), st["Action"])
    ed["ActionM"].Visible := isCmd
    ed["ActionS"].Visible := !isCmd

    ed.Add("Text", "x16 y456 w400 h22 vScopeLbl", "Window scope (optional) - e.g. ahk_exe chrome.exe")
    ed.Add("Edit", "x86 y482 w320 h22 vScopeEdit " EditColors(), st["Scope"])

    ; Pixel trigger fields (visible when Trigger = Pixel) - they trade
    ; places with the Keybind/Intercept rows
    ed.Add("Text", "x16 y110 w60 h22 vPXT", "Pixel X:")
    ed.Add("Edit", "x86 y104 w60 h22 vPX " EditColors(), 0)
    ed.Add("Text", "x156 y110 w20 h22 vPYT", "Y:")
    ed.Add("Edit", "x182 y104 w60 h22 vPY " EditColors(), 0)
    ed.Add("Text", "x250 y110 w44 h22 vPCT", "Color:")
    ed.Add("Edit", "x298 y104 w70 h22 vPC " EditColors(), "FFFFFF")
    ed.Add("Text", "x16 y156 w60 h22 vPA", "Action:")
    ed.Add("DDL", "x86 y152 w80 vPM Choose1" FaceBg(), ["changes to", "changes from"])

    testBtn := ed.Add("Button", "x235 y530 w90 h28" BtnBg(), "Test")
    testBtn.OnEvent("Click", TestRemap)
    saveBtn := ed.Add("Button", "x335 y530 w90 h28" BtnBg(), "Save")
    saveBtn.OnEvent("Click", EditorSave.Bind(st))
    cancelBtn := ed.Add("Button", "x435 y530 w90 h28" BtnBg(), "Cancel")
    cancelBtn.OnEvent("Click", (*) => ed.Destroy())

    typeDDL.Choose(isCmd ? 1 : 2)
    ; Explicit .Value prefill AFTER creation: the Add()-third-parameter
    ; initial text proved unreliable under GTK (user report: Edit mode
    ; opened empty and Save demanded the key be retyped).
    EditorActionSet(ed, st["Action"])
    ed["ScopeEdit"].Value := st["Scope"]
    trigIdx := 1
    dispKey := st["Key"]
    if (SubStr(st["Key"], 1, 3) = "hs:") {
        trigIdx := 2
        dispKey := SubStr(st["Key"], 4)
    } else if (SubStr(st["Key"], 1, 3) = "px:") {
        trigIdx := 3
        dispKey := SubStr(st["Key"], 4)
    }
    if (st["Trig"] = "hs")
        trigIdx := 2
    ed["Trig"].Choose(trigIdx)
    ed["Icp"].Choose(IcpLabelIndex(st["Icp"]))
    ed["Sm"].Choose(SmLabelIndex(st["SendMode"]))
    ed["KeyEdit"].Value := (trigIdx = 1 ? st["Icp"] : "") . dispKey
    if (trigIdx = 3) {
        ; pixel prefill: the PX/PY/PC/PM fields initialize with constant
        ; values, so an Edit-mode dialog MUST restore the binding's real
        ; trigger here or saving would silently rewrite the binding
        pxParts := StrSplit(dispKey, ",")
        if (pxParts.Length >= 4) {
            try ed["PX"].Value := Integer(Trim(pxParts[1]))
            try ed["PY"].Value := Integer(Trim(pxParts[2]))
            try ed["PC"].Value := StrUpper(Trim(pxParts[3]))
            try ed["PM"].Choose((Trim(pxParts[4]) = "from") ? 2 : 1)
        }
    }
    EditorTrigChange(ed["Trig"])
    if (trigIdx = 1 && st["Key"] != "")
        SyncPickerFromKey(ed, st["Key"])
    ed.Show("w535 h582")
}

; Trigger-type switch: the Keybind label text and the key picker
; follow (picker is meaningful only for Hotkey triggers; remaps are
; hotkey-only, so Type=Key Remap forces the Hotkey trigger).
EditorTrigChange(ctrl, *) {
    g := ctrl.Gui
    trig := ctrl.Text
    hk := (trig = "Hotkey")
    try g["KeyLb2"].Text := hk ? "Keybind:" : (trig = "Hotstring") ? "Hotstring:" : "Pixel:"
    for , n in ["PickerLbl", "ModCtrl", "ModAlt", "ModShift", "ModWin", "CatLbl", "KeyCat", "KeyPickLbl", "KeyPick", "IcpLbl", "Icp"]
        try g[n].Visible := hk
    px := (trig = "Pixel")
    ; the pixel fields and the scope row trade places
    for , n in ["PXT", "PX", "PYT", "PY", "PCT", "PC", "PM", "PA"]
        try g[n].Visible := px
    try g["KeyLb2"].Visible := !px
    try g["KeyEdit"].Visible := !px
    try g["ScopeLbl"].Visible := !px
    try g["ScopeEdit"].Visible := !px
    ; * per-remap Send mode (advanced): Key Remap + Hotkey + advanced
    try {
        advSm := App.Settings["AdvancedMode"] && hk && (g["Type"].Text = "Key Remap")
        g["SmLbl"].Visible := advSm
        g["Sm"].Visible := advSm
    }
    ; * KeyEdit mirrors the Intercept dropdown's ~$* prefix: keep it
    ;   present on Hotkey triggers, stripped from the other kinds
    try {
        pfx := SplitIcpPrefix(g["KeyEdit"].Value, &kBase)
        icpWant := hk ? IcpFromLabel(g["Icp"].Text) : ""
        if (icpWant != pfx)
            g["KeyEdit"].Value := icpWant kBase
    }
    ; remember the user's trigger across Command <-> Key Remap switches
    if (!hk && trig != "Pixel")
        App.EditorLastTrig := "hs"
    else if (hk)
        App.EditorLastTrig := ""
}

; The ACTIVE action edit's text (the two edits trade by mapping
; type; the active one follows the Type DDL).
EditorActionGet(g) {
    try {
        if (g["Type"].Text = "Key Remap")
            return g["ActionS"].Value
        return g["ActionM"].Value
    } catch as Err {
        return ""
    }
}

; Write the same text to BOTH action edits (they trade by type).
EditorActionSet(g, txt) {
    try {
        g["ActionM"].Value := txt
        g["ActionS"].Value := txt
    } catch as Err {
        LogError("action field: " Err.Message)
    }
}

; Type switch: relabel the action row and TRADE the two action
; edits (a true Multi for commands, a single-line for remap outputs).
; Type itself is derived from the DDL when saving, so no shared
; state is written here.
EditorTypeChange(ctrl, *) {
    g := ctrl.Gui
    ; * carry the text from the OLD type's edit (the label still names
    ;   the old type) - a same-type re-selection copies nothing
    oldCmd := (g["ActionLabel"].Text = "Command to execute:")
    newCmd := (ctrl.Text != "Key Remap")
    if (newCmd && !oldCmd)
        try g["ActionM"].Value := g["ActionS"].Value
    else if (!newCmd && oldCmd)
        try g["ActionS"].Value := g["ActionM"].Value
    try g["ActionM"].Visible := newCmd
    try g["ActionS"].Visible := !newCmd
    if (!newCmd) {
        g["ActionLabel"].Text := "Output key:"
        g["Trig"].Choose(1)
        EditorTrigChange(g["Trig"])
    } else {
        if (App.EditorLastTrig = "hs") {
            g["Trig"].Choose(2)
            EditorTrigChange(g["Trig"])
        }
        g["ActionLabel"].Text := "Command to execute:"
    }
}

; Intercept dropdown change: mirror the ~$* symbols into KeyEdit
; (a #F hotkey + Passthrough -> ~#F).
EditorIcpChange(ctrl, *) {
    g := ctrl.Gui
    newIcp := IcpFromLabel(ctrl.Text)
    pfx := SplitIcpPrefix(g["KeyEdit"].Value, &kBase)
    if (newIcp != pfx)
        g["KeyEdit"].Value := newIcp kBase
}

; KeyEdit typing: a leading ~$* run moves the Intercept dropdown
; (only for Hotkey triggers - the stored choice of the other
; trigger kinds stays untouched).
EditorKeyEditChange(ctrl, *) {
    g := ctrl.Gui
    if (g["Trig"].Text != "Hotkey")
        return
    pfx := SplitIcpPrefix(ctrl.Value, &kBase)
    if (pfx != IcpFromLabel(g["Icp"].Text))
        g["Icp"].Choose(IcpLabelIndex(pfx))
}

; Category DDL change: refill the key DDL and re-compose the keybind.
EditorCatChange(ctrl, *) {
    PopulateKeyPick(ctrl.Gui, ctrl.Text)
    PickerChange(ctrl)
}

; Any picker interaction writes the composed key (e.g. #^G) into
; the Keybind Edit. Modifier symbols in canonical order #^!+.
PickerChange(ctrl, *) {
    ComposePickerKey(ctrl.Gui)
}

ComposePickerKey(ed) {
    try {
        mods := ""
        if (ed["ModWin"].Value = 1)
            mods .= "#"
        if (ed["ModCtrl"].Value = 1)
            mods .= "^"
        if (ed["ModAlt"].Value = 1)
            mods .= "!"
        if (ed["ModShift"].Value = 1)
            mods .= "+"
        keyName := ed["KeyPick"].Text
        if (keyName = "")
            return
        ed["KeyEdit"].Value := IcpFromLabel(ed["Icp"].Text) mods keyName
    } catch as Err {
        LogError("picker compose: " Err.Message)
    }
}

; Reflect an existing keybind text (e.g. #^F) in the picker row:
; modifier checkboxes + category/key DDLs (user report: edit mode
; showed the key text but the picker stayed unselected).
SyncPickerFromKey(ed, keyText) {
    try {
        SplitIcpPrefix(keyText, &keyText)   ; strip any ~$* interception prefix
        ed["ModCtrl"].Value := InStr(keyText, "^") ? 1 : 0
        ed["ModAlt"].Value := InStr(keyText, "!") ? 1 : 0
        ed["ModShift"].Value := InStr(keyText, "+") ? 1 : 0
        ed["ModWin"].Value := InStr(keyText, "#") ? 1 : 0
        base := RegExReplace(keyText, "[\^!+#]")
        if (base = "")
            return
        cat := (StrLen(base) = 1) ? (RegExMatch(base, "\d") ? "Digits" : "Letters") : KeyCategory(base)
        if (cat = "")
            return
        for i, cname in PickerCategoryNames() {
            if (cname = cat) {
                ed["KeyCat"].Choose(i)
                break
            }
        }
        PopulateKeyPick(ed, cat)
        for i, kname in PickerKeysForCategory(cat) {
            if (StrUpper(kname) = StrUpper(base)) {
                ed["KeyPick"].Choose(i)
                break
            }
        }
    } catch as Err {
        LogError("picker sync: " Err.Message)
    }
}

PopulateKeyPick(ed, cat) {
    try {
        keys := PickerKeysForCategory(cat)
        kp := ed["KeyPick"]
        kp.Delete()
        if (keys.Length > 0) {
            kp.Add(keys)
            kp.Choose(1)
        }
    } catch as Err {
        LogError("key picker: " Err.Message)
    }
}

PickerKeysForCategory(cat) {
    keys := []
    if (cat = "Letters") {
        loop 26
            keys.Push(Chr(64 + A_Index))   ; A..Z
    } else if (cat = "Digits") {
        loop 10
            keys.Push("" (A_Index - 1))    ; "0".."9"
    } else if App.PickerCats.Has(cat) {
        for , name in App.PickerCats[cat]
            keys.Push(name)
    }
    return keys
}

PickerCategoryNames() {
    return ["Letters", "Digits", "Function Keys", "Navigation", "Editing", "Numpad", "Mouse", "Media", "Browser", "System"]
}

; Organizational classifier: assigns a picker category to a
; KEY_LIST name. KEY_LIST stays the single source of validity;
; an uncategorized name simply is not offered in the picker.
KeyCategory(name) {
    if RegExMatch(name, "^F\d\d?$")
        return "Function Keys"
    if RegExMatch(name, "^Numpad\w*$")
        return "Numpad"
    if RegExMatch(name, "Button\d?$")
        return "Mouse"
    if RegExMatch(name, "^(Media_|Volume_)")
        return "Media"
    if RegExMatch(name, "^Browser_")
        return "Browser"
    switch name {
        case "Escape", "AppsKey", "PrintScreen", "Pause", "ScrollLock", "CapsLock":
            return "System"
        case "Tab", "Enter", "Space", "Backspace", "Delete", "Insert":
            return "Editing"
        case "PgUp", "PgDn", "Home", "End", "Up", "Down", "Left", "Right":
            return "Navigation"
    }
    return ""
}

; Test keeps the previous behavior: run the command / send the
; output once (no repeat-while-held), guarded.
TestRemap(ctrl, *) {
    g := ctrl.Gui
    ; trigger composition: Hotkey | Hotstring | Pixel
    trig := g["Trig"].Text
    key := ""
    if (trig = "Hotkey") {
        keyTxt := g["KeyEdit"].Value
        SplitIcpPrefix(keyTxt, &keyBase)
        key := NormalizeKey(keyBase)
        if (key = "") {
            MsgBox("Invalid key format.", "Error", "Icon!")
            return
        }
    } else if (trig = "Hotstring") {
        hsTxt := RegExReplace(Trim(g["KeyEdit"].Value), "i)^hs:")
        ; ; and | cannot survive the cfg grammar, [ and ] would be
        ; parsed back as a window scope on reload - reject all five
        if (hsTxt = "" || InStr(hsTxt, ";") || InStr(hsTxt, "|") || InStr(hsTxt, "[") || InStr(hsTxt, "]")) {
            MsgBox("Hotstring text cannot be empty or contain special characters", "Error", "Icon!")
            return
        }
        key := "hs:" hsTxt
    } else {
        pxX := Trim(g["PX"].Value)
        pxY := Trim(g["PY"].Value)
        pxC := StrUpper(Trim(g["PC"].Value))
        pxM := (g["PM"].Value = 2) ? "from" : "to"
        pxOk := true
        try {
            if (Integer(pxX) < 0 || Integer(pxY) < 0)
                pxOk := false   ; negative coordinates are off-screen
        } catch as ErrP {
            pxOk := false
        }
        if (pxOk && !RegExMatch(pxC, "^[0-9A-F]{6}$"))
            pxOk := false
        if !pxOk {
            MsgBox("Pixel trigger needs non-negative integer X/Y and a 6-digit hex color.", "Error", "Icon!")
            return
        }
        key := "px:" Integer(pxX) "," Integer(pxY) "," pxC "," pxM
    }
    action := Trim(EditorActionGet(g))
    if (action = "")
        return
    isCmd := (g["Type"].Text != "Key Remap")
    if (isCmd)
        ; match EditorSave: one binding per line (security review F10)
        action := StrReplace(StrReplace(action, "`r`n", " "), "`n", " ")
    try {
        if (isCmd)
            ; .ks: run the Test command through the selected shell -
            ; the same dispatcher the binding will use (final review
            ; F2; the .ahk keeps the cmd.exe form)
            RunViaShell(GetShellById(App.Settings["ShellCmd"]), action, "Hide")
        else {
            out := BuildKeyOutput(ResolveKeyAction(NormalizeAction(action)))
            if (out != "") {
                if LinuxHotkeysBlocked() {
                    SetStatus("Playback skipped - input not authorized (see error log)")
                    return
                }
                Send(out)
            }
        }
    } catch as Err {
        LogError("test failed: " Err.Message)
        SetStatus("Test failed - see error log")
    }
}

; Editor Save with conflict detection (feature 5):
; - same id in the active profile (and not the edited one) -> overwrite prompt
; - same Key+Scope in the OTHER type -> "later registration wins" warning
; Edit mode updates the same bindingId (re-register); Add mode
; registers enabled. st is this dialog's own state (Bound in
; OpenEditor - review finding 4).
EditorSave(st, ctrl, *) {
    g := ctrl.Gui
    type := (g["Type"].Text = "Key Remap") ? "key" : "cmd"
    ; trigger composition: Hotkey | Hotstring | Pixel
    trig := g["Trig"].Text
    key := ""
    icp := ""
    if (trig = "Hotkey") {
        keyTxt := g["KeyEdit"].Value
        icp := SplitIcpPrefix(keyTxt, &keyBase)
        key := NormalizeKey(keyBase)
        if (key = "") {
            MsgBox("Invalid key format.", "Error", "Icon!")
            return
        }
    } else if (trig = "Hotstring") {
        hsTxt := RegExReplace(Trim(g["KeyEdit"].Value), "i)^hs:")
        ; ; and | cannot survive the cfg grammar, [ and ] would be
        ; parsed back as a window scope on reload - reject all five
        if (hsTxt = "" || InStr(hsTxt, ";") || InStr(hsTxt, "|") || InStr(hsTxt, "[") || InStr(hsTxt, "]")) {
            MsgBox("Hotstring text cannot be empty or contain special characters", "Error", "Icon!")
            return
        }
        key := "hs:" hsTxt
    } else {
        pxX := Trim(g["PX"].Value)
        pxY := Trim(g["PY"].Value)
        pxC := StrUpper(Trim(g["PC"].Value))
        pxM := (g["PM"].Value = 2) ? "from" : "to"
        pxOk := true
        try {
            if (Integer(pxX) < 0 || Integer(pxY) < 0)
                pxOk := false   ; negative coordinates are off-screen
        } catch as ErrP {
            pxOk := false
        }
        if (pxOk && !RegExMatch(pxC, "^[0-9A-F]{6}$"))
            pxOk := false
        if !pxOk {
            MsgBox("Pixel trigger needs non-negative integer X/Y and a 6-digit hex color.", "Error", "Icon!")
            return
        }
        key := "px:" Integer(pxX) "," Integer(pxY) "," pxC "," pxM
    }
    action := Trim(EditorActionGet(g))
    if (action = "") {
        MsgBox("Action cannot be empty.", "Error", "Icon!")
        return
    }
    if (type = "cmd") {
        ; one binding per line: collapse newlines from the Multi edit
        action := StrReplace(StrReplace(action, "`r`n", " "), "`n", " ")
    } else {
        action := NormalizeAction(action)
    }
    scope := Trim(g["ScopeEdit"].Value)
    ; ! Scope chars that cannot round-trip through keybinds.cfg would
    ;   silently drop the binding on the next load - rejected at edit
    ;   time instead (security review F6).
    if RegExMatch(scope, "[\[\];]") {
        MsgBox("Window scope cannot contain '[', ']' or ';'.`n`nThose characters cannot be stored in keybinds.cfg.", "Error", "Icon!")
        return
    }
    newId := type "|" key "|" scope
    profile := ActiveProfileMap()
    if (profile.Has(newId) && newId != st["OrigId"]) {
        if (MsgBox("This key is already bound in this profile with the same window scope.`nOverwrite the existing binding?"
                , App.Name, "YesNo Icon! Default2") != "Yes")
            return
    }
    otherId := ((type = "cmd") ? "key" : "cmd") "|" key "|" scope
    if (profile.Has(otherId) && otherId != st["OrigId"]) {
        otherLbl := (type = "cmd") ? "key remap" : "command"
        if (MsgBox("Note: this key is also registered as a " otherLbl " binding with the same window scope.`n"
                . "Only the later registration will respond.`n`nContinue anyway?"
                , App.Name, "YesNo Icon! Default2") != "Yes")
            return
    }
    PushUndo()
    if (st["Mode"] = "Edit" && st["OrigId"] != "" && st["OrigId"] != newId)
        RemoveBinding(st["OrigId"])
    enabled := true
    if (st["Mode"] = "Edit" && st["OrigId"] = newId) {
        ob := GetBinding(newId)
        if IsObject(ob)
            enabled := ob["Enabled"]
    }
    sendMode := ""
    if (type = "key" && App.Settings["AdvancedMode"])
        sendMode := SmValid(g["Sm"].Text)
    RegHotkey(type, key, scope, action, enabled, icp, sendMode)
    SetDirty()
    RefreshGuiData()
    g.Destroy()
    SetStatus((st["Mode"] = "Edit" ? "Updated" : "Added") " binding: " key)
}

; =============================================================
; 9c. Macros tab (user request): the macro library.
; Macros are Send-syntax sequences stored PER PROFILE (macro: lines
; inside the profile sections of keybinds.cfg) and referenced by key
; bindings as macro:Name. A legacy [Macros] section is still READ
; into Default on load, but never written back.
; =============================================================

; Name of the selected macro row ("" when none).
MacroSelectedName() {
    row := App.LV_Macros.GetNext(0)
    if (row = 0)
        return ""
    name := ""
    try name := App.LV_Macros.GetText(row, 1)
    return name
}

; Fill the macro library list: name, character count, 60-char preview.
FillMacroList() {
    if !IsObject(App.LV_Macros)
        return
    App.LV_Macros.Opt("-Redraw")
    App.LV_Macros.Delete()
    shownMac := 0
    for name, seq in App.MacroLib {
        App.LV_Macros.Add("", name, StrLen(seq), SubStr(seq, 1, 60))
        shownMac++
    }
    App.LV_Macros.Opt("+Redraw")
    ; empty state: centered overlay hint (mirrors the binding lists)
    if App.Ui.Has("EmptyMac")
        App.Ui["EmptyMac"].Visible := (shownMac = 0)
}

MacroEditSelected(*) {
    name := MacroSelectedName()
    if (name = "") {
        SetStatus("Select a macro first")
        return
    }
    seq := App.MacroLib.Has(name) ? App.MacroLib[name] : ""
    if IsStructuredMacro(seq)
        OpenMacroBuilder(name, seq)
    else
        OpenMacroEditor("Edit", name)
}

MacroDoubleClick(ctrl, info, *) {
    if (info = 0)
        return
    try {
        name := ctrl.GetText(info, 1)
        seq := App.MacroLib.Has(name) ? App.MacroLib[name] : ""
        ; structured (builder) macros open in the builder, plain
        ; Send-string macros in the simple sequence dialog
        if IsStructuredMacro(seq)
            OpenMacroBuilder(name, seq)
        else
            OpenMacroEditor("Edit", name)
    }
}

MacroDeleteSelected(*) {
    name := MacroSelectedName()
    if (name = "") {
        SetStatus("Select a macro first")
        return
    }
    if (MsgBox("Delete macro '" name "'?", App.Name, "YesNo Icon! Default2") != "Yes")
        return
    PushUndo()
    App.MacroLib.Delete(name)
    SetDirty()
    RefreshGuiData()
    SetStatus("Macro '" name "' deleted")
}

; Run once: sends the sequence to the ACTIVE window (like the
; binding editor's Test button).
MacroRunSelected(*) {
    ; * v0.2.10 fence: see RunMacroSequence - the plain Send-string path
    ;   here escalates identically when input is unauthorized.
    if LinuxHotkeysBlocked() {
        SetStatus("Playback skipped - input not authorized (see error log)")
        return
    }
    name := MacroSelectedName()
    if (name = "") {
        SetStatus("Select a macro first")
        return
    }
    if !App.MacroLib.Has(name) {
        SetStatus("Macro not found: " name)
        return
    }
    seq := App.MacroLib[name]
    try {
        if IsStructuredMacro(seq)
            RunMacroSequence(seq)
        else
            Send(BuildKeyOutput(seq))
    } catch as Err {
        LogError("macro run '" name "': " Err.Message)
        SetStatus("Macro run failed - see error log")
    }
}

MacroAssignSelected(*) {
    name := MacroSelectedName()
    if (name = "") {
        SetStatus("Select a macro first")
        return
    }
    OpenEditor("Add", "", Map("Type", "key", "Action", "macro:" name))
}

; Macro edit dialog (New/Edit). The save handler receives the mode
; and original name via Bind (same pattern as the binding editor).
OpenMacroEditor(mode, name) {
    seq := ""
    if (mode = "Edit" && App.MacroLib.Has(name)) {
        seq := App.MacroLib[name]
    } else {
        mode := "New"
        name := ""
    }
    med := Gui("-MaximizeBox +OwnDialogs", App.Name " - Macro")
    SetWinBg(med)
    SetUIThemeFont(med, "s10 c" App.Theme["Text"])
    med.Add("Text", "x16 y18 w66 h22", "Name:")
    med.Add("Edit", "x86 y16 w220 h22 vMName " EditColors(), name)
    med.Add("Text", "x16 y54 w340 h22", "Sequence (Send syntax, e.g. {Enter}hello{Enter}):")
    med.Add("Edit", "x16 y78 w330 h150 Multi vMSeq " EditColors(), seq)
    saveBtn := med.Add("Button", "x86 y248 w90 h28" BtnBg(), "Save")
    saveBtn.OnEvent("Click", MacroSave.Bind(mode, name))
    cancelBtn := med.Add("Button", "x196 y248 w90 h28" BtnBg(), "Cancel")
    cancelBtn.OnEvent("Click", (*) => med.Destroy())
    med.Show("w362 h300")
}

MacroSave(mode, origName, ctrl, *) {
    g := ctrl.Gui
    mname := Trim(g["MName"].Value)
    seq := Trim(g["MSeq"].Value)
    if (mname = "" || InStr(mname, ";") || InStr(mname, "[") || InStr(mname, "]") || InStr(mname, "*") || InStr(mname, "|")) {
        MsgBox("Macro name cannot be empty or contain special characters", "Error", "Icon!")
        return
    }
    if (seq = "") {
        MsgBox("Sequence cannot be empty.", "Error", "Icon!")
        return
    }
    ; ! line breaks cannot round-trip through keybinds.cfg (one line
    ;   = one entry) - point at {Enter} instead of corrupting the file
    if (InStr(seq, "`n") || InStr(seq, "`r")) {
        MsgBox("The sequence cannot contain line breaks.`nUse {Enter} where a newline should be sent.", "Error", "Icon!")
        return
    }
    ; overwrite / rename-target prompt (mode and origName arrive bound)
    if (App.MacroLib.Has(mname) && (mode = "New" || mname != origName)) {
        if (MsgBox("Macro '" mname "' already exists. Overwrite?", App.Name, "YesNo Icon! Default2") != "Yes")
            return
    }
    PushUndo()
    if (mname != origName && App.MacroLib.Has(origName))
        App.MacroLib.Delete(origName)
    App.MacroLib[mname] := seq
    SetDirty()
    RefreshGuiData()
    g.Destroy()
    SetStatus("Macro '" mname "' saved")
}

; =============================================================
; 9d. Structured macro engine + Macro Builder (user request)
;
; A STRUCTURED macro is a "|"-separated token sequence stored in the
; active profile's macro library like any other macro:
;   trg:press|release|repeat  - trigger mode (default press)
;   rbuf:ms / rdel:ms         - repeat-mode buffer/delay
;   px:x,y,RRGGBB,to|from     - PIXEL trigger (watcher fires it)
;   kd:Key / ku:Key / kp:Key  - key down / up / press
;   w:ms                      - wait
;   run:command               - shell command (selected shell, hidden)
;   mm:x,y,rel|abs[,hold:Key] - mouse move, optionally holding a
;                               key or button during the move
;   loop:N ... endloop        - repeat part of the sequence
; A literal "|" inside a parameter is stored as {PIPE}.
; =============================================================

; Structured = contains the token separator AND starts with a token.
IsStructuredMacro(s) {
    return InStr(s, "|") && RegExMatch(s, "i)^[a-z]+:")
}

; Header tokens (trg:/rbuf:/rdel:) -> {Mode, Buf, Del}.
; ! NEVER throws: a hand-edited cfg can carry "rbuf:abcd" / "rdel:-13"
;   / an unknown mode - bad numbers read as 0, negatives clamp to 0,
;   unknown modes fall back to "press" (this also runs inside hotkey
;   registration: WantsKeyUpVariant -> EnsureUpVariant).
ParseMacroHeader(seq) {
    mode := "press", rbuf := 0, rdel := 0
    for , tok in StrSplit(seq, "|") {
        if (SubStr(tok, 1, 4) = "trg:") {
            m := StrLower(SubStr(tok, 5))
            if (m = "release" || m = "repeat" || m = "pixel")
                mode := m
        } else if (SubStr(tok, 1, 5) = "rbuf:")
            rbuf := SafeInt(SubStr(tok, 6), 0)
        else if (SubStr(tok, 1, 5) = "rdel:")
            rdel := SafeInt(SubStr(tok, 6), 0)
    }
    if (rbuf < 0)
        rbuf := 0
    if (rdel < 0)
        rdel := 0
    return {Mode: mode, Buf: rbuf, Del: rdel}
}

; Execute a structured macro sequence: loop-stack interpreter with a
; runaway-loop safety valve. Header tokens are skipped.
RunMacroSequence(seq) {
    ; * v0.2.10 fence: the builder Test run, the macro Run button and
    ;   pixel-triggered macros reach Send() WITHOUT any hotkey
    ;   registration - Send escalates to the same invisible polkit
    ;   prompt (EnsureOperations prompts on the first input operation),
    ;   so playback must not run while input is unauthorized. Cached
    ;   check; hotkey-fired playback is unaffected (hotkeys only exist
    ;   when the gate allowed registration).
    if LinuxHotkeysBlocked() {
        LogError("macro playback skipped: input not authorized (Send would block on an invisible polkit prompt)")
        SetStatus("Playback skipped - input not authorized (see error log)")
        return
    }
    toks := StrSplit(seq, "|")
    pos := 1
    stack := []
    actions := 0
    Loop {
        if (pos > toks.Length)
            break
        tok := toks[pos]
        pos++
        if (SubStr(tok, 1, 4) = "trg:" || SubStr(tok, 1, 5) = "rbuf:" || SubStr(tok, 1, 5) = "rdel:" || SubStr(tok, 1, 3) = "px:")
            continue
        if (SubStr(tok, 1, 7) = "endloop") {
            ; endloop or endloop:Name (named loops; save validates
            ; that the name matches the innermost open loop)
            if (stack.Length > 0) {
                top := stack[stack.Length]
                top.Count--
                if (top.Count > 0)
                    pos := top.Start
                else
                    stack.Pop()
            }
            continue
        }
        if (SubStr(tok, 1, 5) = "loop:") {
            ; loop:Name:Count (builder) or loop:Count (legacy)
            lp := StrSplit(tok, ":")
            cnt := 1
            if (lp.Length >= 3) {
                try cnt := Integer(lp[3])
            } else {
                try cnt := Integer(lp[2])
            }
            if (cnt < 1)
                cnt := 1
            stack.Push({Count: cnt, Start: pos})
            continue
        }
        try ExecuteMacroToken(tok)
        catch as Err {
            LogError("macro token '" tok "': " Err.Message)
            SetStatus("Macro action failed - see error log")
        }
        actions++
        ; * runaway-loop safety valve: a hand-edited loop count can
        ;   never hang the script
        if (actions > 100000) {
            LogError("macro aborted after 100000 actions (runaway loop?)")
            SetStatus("Macro aborted - see error log")
            break
        }
    }
}

; One action token -> its side effect.
ExecuteMacroToken(tok) {
    c := InStr(tok, ":")
    if (c = 0)
        return
    op := StrLower(SubStr(tok, 1, c - 1))
    arg := StrReplace(SubStr(tok, c + 1), "{PIPE}", "|")
    switch op {
        case "kp":
            ; kp:Key[:holdMs][#SM:Mode] - a hold duration inserts the
            ; wait between the key-down and the key-up; * a trailing
            ; #SM:Mode (advanced) wraps this token's send.
            ; ! the KEY is the part BEFORE the hold colon: arg carries
            ;   "Key:holdMs" as one string - using arg directly sent
            ;   "{z:1 down}" for kp:z:1 and Send rejected it (user
            ;   report round 126; latent since the hold path was
            ;   written - the dialog's Hold ms defaults to 1, so every
            ;   dialog-made key press carried a hold and hit it)
            tm := SplitTokenSendMode(&arg)
            prev := ApplySendMode(tm)
            colonAt := InStr(arg, ":")
            if (colonAt > 0) {
                keyName := SubStr(arg, 1, colonAt - 1)
                holdMs := SafeInt(SubStr(arg, colonAt + 1), 0)
            } else {
                keyName := arg
                holdMs := 0
            }
            if (keyName != "") {
                if (holdMs > 0) {
                    Send("{" keyName " down}")
                    Sleep(holdMs)
                    Send("{" keyName " up}")
                } else if (InStr(keyName, "{") || RegExMatch(keyName, "[\^!+#]"))
                    Send(keyName)
                else
                    Send("{" keyName "}")
            }
            RestoreSendMode(prev)
        case "kd":
            tm := SplitTokenSendMode(&arg)
            prev := ApplySendMode(tm)
            Send("{" arg " down}")
            RestoreSendMode(prev)
        case "ku":
            tm := SplitTokenSendMode(&arg)
            prev := ApplySendMode(tm)
            Send("{" arg " up}")
            RestoreSendMode(prev)
        case "snd":
            ; AHK Send: any Send()-compliant string - {Raw}/{Blind}/{Text},
            ; {VK}/{SC}/{U+}/{ASC nnnnn}, DownR/DownTemp, repeat counts
            Send(arg)
        case "w":
            ms := SafeInt(arg, 0)   ; hand-edited token: "abcd" waits 0
            if (ms < 0)
                ms := 0
            Sleep(ms)
        case "run":
            RunViaShell(GetShellById(App.Settings["ShellCmd"]), arg, "Hide")
        case "rw":
            ; run and WAIT for the command to finish before the next
            ; action (action-dialog "Wait until return" toggle)
            sh := GetShellById(App.Settings["ShellCmd"])
            if (sh["Family"] = "ps")
                RunWait('"' sh["Path"] '" -NoProfile -Command ' arg, , "Hide")
            else if (sh["Family"] = "posix")
                RunWait('"' sh["Path"] '" -c "' EscapePosixQuotes(arg) '"', , "Hide")
            else
                RunWait(ComSpecPath() " /c " arg, , "Hide")
        case "sq":
            ; inline Send-syntax sequence (the old plain-macro editor,
            ; now a builder action - user request)
            Send(arg)
        case "mm":
            p := StrSplit(arg, ",")
            if (p.Length < 2)
                return
            hold := ""
            if (p.Length >= 4 && SubStr(p[4], 1, 5) = "hold:")
                hold := SubStr(p[4], 6)
            rel := (p.Length >= 3 && StrLower(p[3]) = "rel") ? "R" : ""
            if (hold != "")
                Send("{" hold " down}")
            MouseMove(Integer(p[1]), Integer(p[2]), , rel)
            if (hold != "")
                Send("{" hold " up}")
    }
}

; ---- key-up variants (release-trigger macros) ----

; Worker for the "key up" hotkey variant: fires release-mode
; structured macros only.
BindKeyUp(id, *) {
    b := GetBinding(id)
    if !IsObject(b)
        return
    action := ResolveKeyAction(b["Action"])
    if (action = "" || !IsStructuredMacro(action))
        return
    if (ParseMacroHeader(action).Mode != "release")
        return
    smPrev := ApplySendMode(BindingSendMode(b))
    RunMacroSequence(action)
    RestoreSendMode(smPrev)
}

; Dispatcher for the up-variant (parallel to BindingDispatch).
UpDispatch(key, scope, *) {
    id := EffectiveBindingId(key, scope)
    if (id != "")
        BindKeyUp(id)
}

; Does any enabled binding for this Key+Scope resolve to a
; release-mode structured macro?
WantsKeyUpVariant(key, scope) {
    for , b in ActiveProfileMap() {
        if (b["Key"] != key || b["Scope"] != scope || !b["Enabled"])
            continue
        resolved := ResolveKeyAction(b["Action"])
        if (resolved = "" || !IsStructuredMacro(resolved))
            continue
        if (ParseMacroHeader(resolved).Mode = "release")
            return true
    }
    return false
}

; Register/reconcile the "key up" variant: created only when a
; release-trigger macro is (effectively) bound to this key+scope.
EnsureUpVariant(key, scope, icp) {
    vkey := key "|" scope
    want := WantsKeyUpVariant(key, scope)
    if (want && !App.UpHotkeys.Has(vkey)) {
        fn := UpDispatch.Bind(key, scope)
        App.UpHotkeys[vkey] := fn
        if (scope != "")
            HotIfWinActive(scope)
        else
            HotIf()
        try Hotkey(HkVariantName(key, icp) " up", fn, "On")
        catch as Err {
            LogError("register key-up " key ": " Err.Message)
            App.UpHotkeys.Delete(vkey)
        }
        HotIf()
    } else if (App.UpHotkeys.Has(vkey)) {
        if (scope != "")
            HotIfWinActive(scope)
        else
            HotIf()
        try Hotkey(HkVariantName(key, icp) " up", , want ? "On" : "Off")
        catch as Err {
            LogError("toggle key-up " key ": " Err.Message)
        }
        HotIf()
    }
}

; ---- pixel triggers ----

; Rebuild the watcher list from px: headers in the macro library.
; Called from RefreshGuiData; a single shared timer polls the set.
RebuildPixelWatchers() {
    static coordDone := false
    if !coordDone {
        coordDone := true
        try CoordMode("Pixel", "Screen")
    }
    if (App.Suspended) {
        App.PixelWatchers := []   ; suspended: no polling until unsuspended
        return
    }
    prev := App.PixelWatchers   ; fire/dead state carried across the rebuild
    App.PixelWatchers := []
    for name, seq in App.MacroLib {
        for , tok in StrSplit(seq, "|") {
            if (SubStr(tok, 1, 3) != "px:")
                continue
            p := StrSplit(SubStr(tok, 4), ",")
            if (p.Length < 4)
                continue
            try {
                App.PixelWatchers.Push({Name: name, Kind: "macro", X: Integer(p[1]), Y: Integer(p[2])
                    , Color: StrUpper(p[3]), Mode: StrLower(p[4]), Seq: seq
                    , Fired: false, Dead: false})
            } catch as Err {
                LogError("pixel trigger '" name "': " Err.Message)
            }
        }
    }
    ; px: command bindings are watchers too
    for id, b in ActiveProfileMap() {
        if (SubStr(b["Key"], 1, 3) != "px:" || !b["Enabled"])
            continue
        p := StrSplit(SubStr(b["Key"], 4), ",")
        if (p.Length < 4)
            continue
        try {
            App.PixelWatchers.Push({Name: id, Kind: "binding", Id: id, X: Integer(p[1]), Y: Integer(p[2])
                , Color: StrUpper(p[3]), Mode: StrLower(p[4])
                , Scope: b.Has("Scope") ? b["Scope"] : ""
                , Fired: false, Dead: false})
        } catch as Err {
            LogError("pixel binding trigger: " Err.Message)
        }
    }
    ; * carry the fire/dead state of identical watchers: a plain UI
    ;   refresh (filter typing, toggles) must not re-trigger a watcher
    ;   that already fired - "fires once per transition" must hold
    for , nw in App.PixelWatchers {
        for , ow in prev {
            if (nw.Kind = ow.Kind && nw.Name = ow.Name && nw.X = ow.X && nw.Y = ow.Y
                    && nw.Color = ow.Color && nw.Mode = ow.Mode) {
                nw.Fired := ow.Fired
                nw.Dead := ow.Dead
                break
            }
        }
    }
    if (App.PixelWatchers.Length > 0)
        SetTimer(PixelWatchTick, -200)
}

; Poll every live watcher; fire its macro on the color transition.
; A watcher whose PixelGetColor fails (e.g. unsupported platform)
; disables itself after logging once.
; ? pixel capture is unavailable on some Wayland compositors - the
;   self-disable is the documented degradation, not an error
PixelWatchTick() {
    live := 0
    for , w in App.PixelWatchers {
        if w.Dead
            continue
        live++
        ; scoped pixel triggers only fire while their window is active;
        ; transitions elsewhere are ignored and the watcher re-arms
        if (w.Kind = "binding" && w.Scope != "" && !WinActive(w.Scope)) {
            w.Fired := false
            continue
        }
        try {
            got := StrUpper(StrReplace(PixelGetColor(w.X, w.Y), "0x", ""))
            hit := (w.Mode = "to") ? (got = w.Color) : (got != w.Color)
            if (hit && !w.Fired) {
                w.Fired := true
                if (w.Kind = "binding")
                    HsDispatch(w.Id)
                else
                    RunMacroSequence(w.Seq)
            } else if (!hit) {
                w.Fired := false
            }
        } catch as Err {
            w.Dead := true
            LogError("pixel trigger '" w.Name "' disabled: " Err.Message)
        }
    }
    if (live > 0)
        SetTimer(PixelWatchTick, -200)
}

; ---- Macro Builder GUI (single-instance, destroy-on-close, ----
;      rebuilt on demand) ----

; Close the builder: destroy it AND its action dialog so no orphaned
; child window survives (user report); App.BuilderGui is cleared so
; the next open rebuilds fresh.
BuilderWinClose(bd, *) {
    CloseActionDialog()
    try bd.Destroy()
    App.BuilderGui := 0
}

CloseActionDialog() {
    if IsObject(App.ActionDlgGui) {
        try App.ActionDlgGui.Destroy()
    }
    App.ActionDlgGui := 0
}

; Show/hide a set of controls in the action dialog (per-type groups).
AShowVis(g, on, names) {
    for , n in names {
        try g[n].Visible := on
    }
}

; Fill the builder ListView from App.BuilderRows.
FillBuilderList() {
    if !IsObject(App.BuilderGui)
        return
    lv := App.BuilderGui["BLV"]
    lv.Opt("-Redraw")
    lv.Delete()
    for i, r in App.BuilderRows {
        d := TokenDisplay(r.Tok)
        lv.Add("", i, d[1], d[2], d[3])
    }
    lv.Opt("+Redraw")
    ; empty state: centered overlay hint (mirrors the main lists)
    try App.BuilderGui["EmptyBld"].Visible := (App.BuilderRows.Length = 0)
    catch as Err {
        LogError("builder empty hint: " Err.Message)
    }
}

; Token -> [Action, Value, Detail] display columns.
TokenDisplay(tok) {
    parts := StrSplit(tok, ":")
    op := StrLower(parts[1])
    arg := ""
    if (parts.Length >= 2)
        arg := StrReplace(parts[2], "{PIPE}", "|")
    switch op {
        case "kp": {
            SplitTokenSendMode(&arg)
            hv := ""
            if (parts.Length >= 3) {
                hv := parts[3]
                hcut := InStr(hv, "#")   ; colon-spanning #SM marker tail
                if (hcut > 0)
                    hv := SubStr(hv, 1, hcut - 1)
                hv := "hold " hv " ms"
            }
            return ["Key press", arg, hv]
        }
        case "kd": {
            SplitTokenSendMode(&arg)
            return ["Key down", arg, ""]
        }
        case "ku": {
            SplitTokenSendMode(&arg)
            return ["Key up", arg, ""]
        }
        case "w": return ["Wait", arg " ms", ""]
        case "run": return ["Run command", SubStr(arg, 1, 50), ""]
        case "sq": return ["Sequence", SubStr(arg, 1, 50), ""]
        case "snd": return ["AHK Send", SubStr(arg, 1, 50), ""]
        case "rw": return ["Run command", SubStr(arg, 1, 50), "waits for return"]
        case "mm":
            p := StrSplit(StrReplace(SubStr(tok, 4), "{PIPE}", "|"), ",")
            if (p.Length < 2)   ; hand-edited "mm:5" must not crash the list
                return ["Mouse move", "(malformed)", ""]
            d := (p.Length >= 3 && StrLower(p[3]) = "rel") ? "relative" : "absolute"
            if (p.Length >= 4 && SubStr(p[4], 1, 5) = "hold:")
                d .= ", holding " SubStr(p[4], 6)
            return ["Mouse move", p[1] "," p[2], d]
        case "loop":
            nm := (parts.Length >= 3) ? parts[2] : ""
            cnt := (parts.Length >= 3) ? parts[3] : (parts.Length >= 2 ? parts[2] : "?")
            return ["Loop start", nm, cnt " times"]
        case "endloop":
            nm := (parts.Length >= 2) ? parts[2] : ""
            return ["Loop end", nm, ""]
    }
    return [tok, "", ""]
}

BuilderSelRow() {
    if !IsObject(App.BuilderGui)
        return 0
    return App.BuilderGui["BLV"].GetNext(0)
}

; "Builder..." on the Macros tab: create a new structured macro.
MacroNewStructured(*) {
    OpenMacroBuilder("", "")
}

; Open the single-instance builder (rebuilt after a close). seq = "" starts empty.
OpenMacroBuilder(name, seq) {
    if !IsObject(App.BuilderGui)
        BuildBuilderWindow()
    bd := App.BuilderGui
    App.BuilderRows := []
    hdr := ParseMacroHeader(seq)
    pxX := "", pxY := "", pxColor := "", pxModeIdx := 1
    if (seq != "") {
        for , tok in StrSplit(seq, "|") {
            if (SubStr(tok, 1, 4) = "trg:")
                continue
            if (SubStr(tok, 1, 5) = "rbuf:" || SubStr(tok, 1, 5) = "rdel:")
                continue
            if (SubStr(tok, 1, 3) = "px:") {
                p := StrSplit(SubStr(tok, 4), ",")
                if (p.Length >= 3) {
                    pxX := p[1]
                    pxY := p[2]
                    pxColor := p[3]
                }
                if (p.Length >= 4 && StrLower(p[4]) = "from")
                    pxModeIdx := 2
                continue
            }
            if (tok != "")
                App.BuilderRows.Push({Tok: tok})
        }
    }
    if (name = "") {
        mn := 1
        Loop {
            cand := "Macro" mn
            taken := false
            for k, v in App.MacroLib {
                if (k = cand)
                    taken := true
            }
            if !taken {
                name := cand
                break
            }
            mn++
        }
    }
    bd["BName"].Value := name
    trigIdx := (hdr.Mode = "release") ? 2 : (hdr.Mode = "repeat") ? 3 : (hdr.Mode = "pixel") ? 4 : 1
    bd["BTrig"].Choose(trigIdx)
    bd["BBuf"].Value := hdr.Buf
    bd["BDelay"].Value := hdr.Del
    bd["BPX"].Value := (pxX = "") ? 0 : pxX
    bd["BPY"].Value := (pxY = "") ? 0 : pxY
    bd["BPColor"].Value := (pxColor = "") ? "FFFFFF" : pxColor
    bd["BPMode"].Choose(pxModeIdx)
    FillBuilderList()
    bd.Show("w820 h536")
}

; Build the builder window (once per open; BuilderWinClose destroys it).
BuildBuilderWindow() {
    bd := Gui("-MaximizeBox +OwnDialogs", App.Name " - Macro Builder")
    App.BuilderGui := bd
    SetWinBg(bd)
    ThemedFont(bd, "s10 c" App.Theme["Text"])
    bd.Add("Text", "x16 y22 w50 h22", "Name:")
    bd.Add("Edit", "x70 y20 w200 h22 vBName " EditColors(), "")
    bd.Add("Text", "x286 y22 w60 h22", "Trigger:")
    bd.Add("DDL", "x352 y20 w170 vBTrig Choose1" FaceBg(), ["On key press", "On key release", "Repeat while held", "Pixel watch"])
    bd.Add("Text", "x16 y72 w60 h22", "Buf ms:")
    bd.Add("Edit", "x80 y70 w60 h22 vBBuf " EditColors(), 0)
    bd.Add("Text", "x150 y72 w60 h22", "Delay ms:")
    bd.Add("Edit", "x214 y70 w60 h22 vBDelay " EditColors(), 0)
    bd.Add("Text", "x16 y116 w60 h22", "Pixel X:")
    bd.Add("Edit", "x80 y114 w60 h22 vBPX " EditColors(), "")
    bd.Add("Text", "x146 y116 w20 h22", "Y:")
    bd.Add("Edit", "x170 y114 w60 h22 vBPY " EditColors(), "")
    bd.Add("Text", "x236 y116 w46 h22", "Color:")
    bd.Add("Edit", "x284 y114 w70 h22 vBPColor " EditColors(), "")
    bd.Add("DDL", "x360 y114 w130 vBPMode Choose1" FaceBg(), ["turns to", "turns from"])
    ; Test run lives on the header row now (right side margin, wider
    ; than the old bottom-row button, which is Clone)
    hdrTestBtn := bd.Add("Button", "x704 y110 w100 h28 vBTest" BtnBg(), "Test run")
    hdrTestBtn.OnEvent("Click", BuilderTest)
    bd.Add("ListView", "x16 y164 w788 h278 vBLV NoSortHdr +Background" App.Theme["Background"]
        , ["#", "Action", "Value", "Detail"])
    lvb := bd["BLV"]
    lvb.ModifyCol(1, 44)
    lvb.ModifyCol(2, 120)
    lvb.ModifyCol(3, 300)
    lvb.ModifyCol(4, 788 - 44 - 120 - 300 - 8)
    lvb.OnEvent("DoubleClick", BuilderRowDouble)
    ; empty-state hint, centered over the action list (16+(788-220)/2, 164+278/2-11)
    bd.Add("Text", "x" (16 + (788 - 220) // 2) " y" (164 + (278 // 2) - 11) " w220 h22 vEmptyBld" TextColorOpt("Hint") " " TransOpt() " Center"
        , "No actions yet - press Add action...")
    bd["EmptyBld"].Visible := false
    addBtn := bd.Add("Button", "x16 y502 w110 h28 vBAdd" BtnBg(), "Add action...")
    addBtn.OnEvent("Click", (*) => OpenActionDialog(0))
    editBtn := bd.Add("Button", "x136 y502 w110 h28 vBEdit" BtnBg(), "Edit action...")
    editBtn.OnEvent("Click", BuilderEditAction)
    delBtn := bd.Add("Button", "x256 y502 w88 h28 vBDelBtn" BtnBg(), "Delete")
    delBtn.OnEvent("Click", BuilderDeleteAction)
    upBtn := bd.Add("Button", "x354 y502 w60 h28 vBUp" BtnBg(), "Up")
    upBtn.OnEvent("Click", BuilderMove.Bind(-1))
    downBtn := bd.Add("Button", "x444 y502 w60 h28 vBDown" BtnBg(), "Down")
    downBtn.OnEvent("Click", BuilderMove.Bind(1))
    cloneBtn := bd.Add("Button", "x534 y502 w84 h28 vBClone" BtnBg(), "Clone")
    cloneBtn.OnEvent("Click", BuilderCloneAction)
    saveBtn := bd.Add("Button", "x628 y502 w84 h28 vBSave" BtnBg(), "Save")
    saveBtn.OnEvent("Click", BuilderSave)
    cancelBtn := bd.Add("Button", "x722 y502 w72 h28 vBCancel" BtnBg(), "Cancel")
    cancelBtn.OnEvent("Click", BuilderWinClose.Bind(bd))
    bd.OnEvent("Close", BuilderWinClose.Bind(bd))
    bd.OnEvent("Escape", BuilderWinClose.Bind(bd))
    bd.OnEvent("Size", BuilderSize)
    bd.Show("w820 h536")
}

; Builder resize - VERBATIM pattern from the main window's GuiSize
; (the proven mechanism): event-driven, Ctrl.Move with omitted
; params, per-section try/catch. LV anchored top-left expanding
; right/down like the main LVs; the button row rides the bottom
; margin like the main Exit button.
; doesn't work as of now - you can try to rewrite this function 
; and make it work. However if you fail to make it work, please 
; increase this counter to the future devs.
; total_hours_wasted_here: 16
BuilderSize(bd, minMax, w, h) {
    if (minMax = 1)
        return
    if (w < 340 || h < 250)
        return
    try {
        lvH2 := h - 28 - 6 - 164 - 20
        bd["BLV"].Move(, , w - 32, lvH2)
        bd["EmptyBld"].Move(16 + ((w - 32) - 220) // 2, 164 + (lvH2 // 2) - 11, 220, 22)
    } catch as ErrL {
        LogError("builder list resize: " ErrL.Message)
    }
    try {
        btnY := h - 28 - 16
        for , n in ["BAdd", "BEdit", "BDelBtn", "BUp", "BDown", "BClone", "BSave", "BCancel"]
            bd[n].Move(, btnY)
    } catch as ErrB {
        LogError("builder buttons resize: " ErrB.Message)
    }
}

; Double-click an action row = edit it in the action dialog.
BuilderRowDouble(ctrl, info, *) {
    if (info = 0)
        return
    OpenActionDialog(info)
}

BuilderEditAction(*) {
    row := BuilderSelRow()
    if (row = 0) {
        SetStatus("Select an action first")
        return
    }
    OpenActionDialog(row)
}

BuilderDeleteAction(*) {
    row := BuilderSelRow()
    if (row = 0) {
        SetStatus("Select an action first")
        return
    }
    App.BuilderRows.RemoveAt(row)
    FillBuilderList()
}

; Move the selected action up (-1) or down (+1).
BuilderMove(delta, *) {
    row := BuilderSelRow()
    if (row = 0) {
        SetStatus("Select an action first")
        return
    }
    target := row + delta
    if (target < 1 || target > App.BuilderRows.Length)
        return
    moved := App.BuilderRows[row]
    App.BuilderRows.RemoveAt(row)
    App.BuilderRows.InsertAt(target, moved)
    FillBuilderList()
}

; Clone the SELECTED action(s): one row duplicates right after
; itself; a multi-selection pastes (in order) after the LAST
; selected row - one function covers both cases. The selection
; moves onto the clones so repeated presses compound.
BuilderCloneAction(*) {
    if !IsObject(App.BuilderGui)
        return
    lv := App.BuilderGui["BLV"]
    rows := []
    row := lv.GetNext(0)
    while (row != 0) {
        rows.Push(row)
        row := lv.GetNext(row)
    }
    if (rows.Length = 0) {
        SetStatus("Select an action first")
        return
    }
    ; snapshot the tokens BEFORE any insert shifts the indices
    toks := []
    for , r in rows
        toks.Push(App.BuilderRows[r].Tok)
    pos := rows[rows.Length]
    for , tok in toks {
        App.BuilderRows.InsertAt(pos + 1, {Tok: tok})
        pos++
    }
    FillBuilderList()
    ; move the selection onto the clones (guarded: a Keysharp LV
    ; Modify quirk must never break the clone itself)
    try {
        lv.Modify(0, "-Select")
        i := rows[rows.Length] + 1
        while (i <= rows[rows.Length] + toks.Length) {
            lv.Modify(i, "Select")
            i++
        }
    }
    catch as Err {
        LogError("clone selection: " Err.Message)
    }
    SetStatus("Cloned " toks.Length " action(s)")
}

; Test: execute the current rows as a sequence (header ignored).
BuilderTest(*) {
    if (App.BuilderRows.Length = 0) {
        SetStatus("No actions to test")
        return
    }
    seq := ""
    for i, r in App.BuilderRows
        seq .= r.Tok (i < App.BuilderRows.Length ? "|" : "")
    RunMacroSequence(seq)
    SetStatus("Test run finished")
}

BuilderSave(*) {
    g := App.BuilderGui
    if !IsObject(g)
        return
    mname := Trim(g["BName"].Value)
    if (mname = "" || InStr(mname, ";") || InStr(mname, "[") || InStr(mname, "]") || InStr(mname, "*") || InStr(mname, "|")) {
        MsgBox("Macro name cannot be empty or contain special characters", "Error", "Icon!")
        return
    }
    ; * Loop validation (rewritten, backward-scan matching; unit-tested):
    ;   each endloop claims the NEAREST unmatched loop start before it.
    ;   Names must match when both carry one; anonymous ends match any.
    rowsTxt := ""
    for i, r in App.BuilderRows
        rowsTxt .= i ": " r.Tok "`n"
    ; ! Array.Has() returns BLANK in this Keysharp build (proven in
    ;   the harness) - the matched set MUST be a Map, never an Array.
    matched := Map()
    for i, r in App.BuilderRows {
        tok := r.Tok
        if (SubStr(tok, 1, 7) != "endloop")
            continue
        nm := ""
        if (InStr(tok, ":"))
            nm := StrSplit(tok, ":", , 2)[2]
        found := 0
        j := i - 1
        while (j >= 1) {
            if (!matched.Has(j) && SubStr(App.BuilderRows[j].Tok, 1, 5) = "loop:") {
                found := j
                break
            }
            j--
        }
        if (found = 0) {
            MsgBox("endloop at row " i " has no open loop before it.`n`nCurrent actions:`n" rowsTxt, "Error", "Icon!")
            return
        }
        lp := StrSplit(App.BuilderRows[found].Tok, ":")
        openNm := (lp.Length >= 3) ? lp[2] : ""
        if (nm != "" && openNm != "" && nm != openNm) {
            MsgBox("endloop '" nm "' does not match the open loop '" openNm "' at row " found ".`n`nCurrent actions:`n" rowsTxt, "Error", "Icon!")
            return
        }
        matched[found] := true
    }
    unclosed := ""
    for i, r in App.BuilderRows {
        if (SubStr(r.Tok, 1, 5) = "loop:" && !matched.Has(i))
            unclosed .= i " "
    }
    if (unclosed != "") {
        MsgBox("Every loop must be closed before saving. Unclosed loop at row(s): " unclosed "`n`nCurrent actions:`n" rowsTxt, "Error", "Icon!")
        return
    }
    trigIdx := g["BTrig"].Value
    hdrToks := ""
    if (trigIdx = 2) {
        hdrToks := "trg:release|"
    } else if (trigIdx = 3) {
        ; buffer/delay are free-typed: require clean non-negative
        ; integers so the stored header always parses (ParseMacroHeader)
        bufV := SafeInt(Trim(g["BBuf"].Value), -1)
        delV := SafeInt(Trim(g["BDel"].Value), -1)
        if (bufV < 0 || delV < 0) {
            MsgBox("Repeat buffer and delay must be integers >= 0.", "Error", "Icon!")
            return
        }
        hdrToks := "trg:repeat|rbuf:" bufV "|rdel:" delV "|"
    } else if (trigIdx = 4) {
        px := Trim(g["BPX"].Value)
        py := Trim(g["BPY"].Value)
        pc := StrUpper(Trim(g["BPColor"].Value))
        pm := (g["BPMode"].Value = 2) ? "from" : "to"
        okXY := false
        try {
            okXY := (Integer(px) >= 0 && Integer(py) >= 0)   ; negatives are off-screen
        }
        if (!okXY || !RegExMatch(pc, "^[0-9A-F]{6}$")) {
            MsgBox("Pixel trigger needs non-negative integer X, Y and a 6-digit hex color (RRGGBB).", "Error", "Icon!")
            return
        }
        hdrToks := "trg:pixel|px:" px "," py "," pc "," pm "|"
    }
    seq := hdrToks
    for i, r in App.BuilderRows
        seq .= StrReplace(r.Tok, "|", "{PIPE}") (i < App.BuilderRows.Length ? "|" : "")
    PushUndo()
    App.MacroLib[mname] := seq
    SetDirty()
    RefreshGuiData()
    CloseActionDialog()
    try g.Destroy()
    App.BuilderGui := 0
    SetStatus("Macro '" mname "' saved (builder)")
}

; ---- action dialog (rebuilt on demand; fields shown per type) ----

; Open for append (rowIndex = 0) or edit (rowIndex > 0).
OpenActionDialog(rowIndex) {
    if !IsObject(App.ActionDlgGui)
        BuildActionDialog()
    g := App.ActionDlgGui
    App.ActionDlgRow := rowIndex
    ; default name for a new loop start: Loop1, Loop2, ...
    defaultName := ""
    if (rowIndex = 0) {
        ; Loop end defaults to the INNERMOST open loop's name
        st := []
        for , r in App.BuilderRows {
            lp := StrSplit(r.Tok, ":")
            if (lp[1] = "loop" && lp.Length >= 3)
                st.Push(lp[2])
            else if (lp[1] = "endloop" && st.Length > 0)
                st.Pop()
        }
        n := 1
        Loop {
            candidate := "Loop" n
            taken := false
            for , r in App.BuilderRows {
                lp := StrSplit(r.Tok, ":")
                if (lp.Length >= 3 && lp[2] = candidate)
                    taken := true
            }
            if !taken {
                defaultName := candidate
                break
            }
            n++
        }
        g["ALoopName"].Value := defaultName
        g["ALoopCount"].Value := 1
        g["AKey"].Value := ""
        g["AHoldMs"].Value := 1
        g["AWait"].Value := 100
        g["ACmd"].Value := ""
        g["ASeq"].Value := ""
        g["ARunWait"].Value := 0
        g["AMX"].Value := 0
        g["AMY"].Value := 0
        g["ARel"].Value := 0
        g["AHold"].Value := ""
        g["AS"].Value := ""
        g["ASm"].Choose(1)
        g["AType"].Choose(1)
        ActionDlgTypeChange(g["AType"])
    } else {
        ; a stale row number (list shrank since the click) must not crash
        if (rowIndex < 1 || rowIndex > App.BuilderRows.Length) {
            SetStatus("Action row not found")
            return
        }
        try PrefillActionDialog(g, App.BuilderRows[rowIndex].Tok)
        catch as Err {
            LogError("action prefill: " Err.Message)
            SetStatus("Action could not be loaded - see error log")
        }
    }
    g.Show()
}

BuildActionDialog() {
    g := Gui("-MaximizeBox +OwnDialogs", App.Name " - Macro Action")
    App.ActionDlgGui := g
    SetWinBg(g)
    ThemedFont(g, "s10 c" App.Theme["Text"])
    g.Add("Text", "x16 y22 w50 h22", "Type:")
    types := ["Key press", "Key down", "Key up", "Wait", "Run command", "Mouse move", "Sequence", "Loop start", "Loop end"]
    ; * the AHK Send action is Advanced-mode-gated (user report, round 125)
    if (App.Settings["AdvancedMode"])
        types.Push("AHK Send")
    tddl := g.Add("DDL", "x90 y16 w180 vAType Choose1" FaceBg(), types)
    tddl.OnEvent("Change", ActionDlgTypeChange)
    ; -- per-type field groups, all sharing the y56 row --
    
    ; Key Press / Key Down / Key Up
    g.Add("Text", "x16 y64 w40 h22 vLKey", "Key:")
    g.Add("Edit", "x90 y58 w195 h22 vAKey " EditColors(), "")
    g.Add("Text", "x300 y64 w62 h22 vLHold", "Hold ms:")
    g.Add("Edit", "x370 y58 w80 h22 vAHoldMs " EditColors(), "")
    
    ; Wait
    g.Add("Text", "x16 y64 w110 h22 vLWait", "Duration (ms):")
    g.Add("Edit", "x185 y58 w100 h22 vAWait " EditColors(), "")
    
    ; Command
    g.Add("Text", "x16 y64 w80 h22 vLCmd", "Command:")
    g.Add("Edit", "x90 y58 w360 h22 vACmd " EditColors(), "")
    g.Add("CheckBox", "x90 y104 w240 h22 vARunWait" BtnBg(), "Wait until return before proceeding")
    
    ; Mouse move
    g.Add("Text", "x16 y64 w20 h22 vLMX", "X:")
    g.Add("Edit", "x90 y58 w60 h22 vAMX " EditColors(), "")
    g.Add("Text", "x166 y64 w20 h22 vLMY", "Y:")
    g.Add("Edit", "x240 y58 w60 h22 vAMY " EditColors(), "")
    g.Add("CheckBox", "x310 y60 w90 h22 vARel" BtnBg(), "Relative")
    g.Add("Text", "x16 y104 w40 h22 vLAHold", "Hold:")
    g.Add("Edit", "x90 y98 w110 h22 vAHold " EditColors(), "")
    
    ; Sequence
    g.Add("Text", "x16 y64 w70 h22 vLSeq", "Sequence:")
    g.Add("Edit", "x90 y58 w360 h22 vASeq " EditColors(), "")
    
    ; Loops
    g.Add("Text", "x16 y64 w50 h22 vLLoopName", "Name:")
    g.Add("Edit", "x90 y58 w140 h22 vALoopName " EditColors(), "")
    g.Add("Text", "x240 y64 w50 h22 vLLoopCount", "Count:")
    g.Add("Edit", "x300 y58 w70 h22 vALoopCount " EditColors(), "")
    
    ; * per-token Send mode (advanced, key actions)
    g.Add("Text", "x16 y104 w40 h22 vLSm", "Mode:")
    g.Add("DDL", "x90 y98 w100 vASm Choose1" FaceBg(), SmLabels())

    ; * AHK Send (advanced)
    g.Add("Text", "x16 y64 w70 h22 vLAS", "AHK Send:")
    g.Add("Edit", "x90 y58 w360 h22 vAS " EditColors(), "")
    
    saveBtn := g.Add("Button", "x335 y158 w90 h28" BtnBg(), "Save")
    saveBtn.OnEvent("Click", ActionDialogSave)
    cancelBtn := g.Add("Button", "x435 y158 w90 h28" BtnBg(), "Cancel")
    cancelBtn.OnEvent("Click", (*) => CloseActionDialog())
    g.OnEvent("Close", (*) => CloseActionDialog())
    g.OnEvent("Escape", (*) => CloseActionDialog())
    g.Show("w535 h204")
}

; Show only the fields belonging to the selected action type
; (user request: the UI must change with the type).
ActionDlgTypeChange(ctrl, *) {
    g := ctrl.Gui
    typ := ctrl.Text
    k := (typ = "Key press" || typ = "Key down" || typ = "Key up")
    AShowVis(g, k, ["LKey", "AKey"])
    AShowVis(g, (typ = "Key press"), ["LHold", "AHoldMs"])
    AShowVis(g, (typ = "Wait"), ["LWait", "AWait"])
    AShowVis(g, (typ = "Run command"), ["LCmd", "ACmd", "ARunWait"])
    AShowVis(g, (typ = "Mouse move"), ["LMX", "AMX", "LMY", "AMY", "ARel", "LAHold", "AHold"])
    AShowVis(g, (typ = "Sequence"), ["LSeq", "ASeq"])
    AShowVis(g, (typ = "AHK Send"), ["LAS", "AS"])
    AShowVis(g, App.Settings["AdvancedMode"] && k, ["LSm", "ASm"])
    AShowVis(g, (typ = "Loop start" || typ = "Loop end"), ["LLoopName", "ALoopName"])
    AShowVis(g, (typ = "Loop start"), ["LLoopCount", "ALoopCount"])
    ; per-type defaults (user request): loop end -> innermost open loop,
    ; loop start -> next free LoopN, wait/mouse/hold prefilled once
    try {
        if (typ = "Loop end") {
            st := []
            for , r in App.BuilderRows {
                lp := StrSplit(r.Tok, ":")
                if (lp[1] = "loop" && lp.Length >= 3)
                    st.Push(lp[2])
                else if (lp[1] = "endloop" && st.Length > 0)
                    st.Pop()
            }
            if (st.Length > 0)
                g["ALoopName"].Value := st[st.Length]
        } else if (typ = "Loop start") {
            cur := Trim(g["ALoopName"].Value)
            if (cur = "") {
                n := 1
                Loop {
                    cand := "Loop" n
                    taken := false
                    for , r in App.BuilderRows {
                        lp := StrSplit(r.Tok, ":")
                        if (lp.Length >= 3 && lp[2] = cand)
                            taken := true
                    }
                    if !taken {
                        g["ALoopName"].Value := cand
                        break
                    }
                    n++
                }
            }
        }
    } catch as ErrD {
    }
}

; Set the dialog fields from an existing token.
PrefillActionDialog(g, tok) {
    parts := StrSplit(tok, ":")
    op := StrLower(parts[1])
    arg := (parts.Length >= 2) ? StrReplace(parts[2], "{PIPE}", "|") : ""
    which := 1
    if (op = "kd")
        which := 2
    else if (op = "ku")
        which := 3
    else if (op = "w") {
        which := 4
        g["AWait"].Value := arg
    } else if (op = "run" || op = "rw") {
        which := 5
        g["ACmd"].Value := arg
        g["ARunWait"].Value := (op = "rw") ? 1 : 0
    } else if (op = "sq") {
        which := 7
        g["ASeq"].Value := arg
    } else if (op = "snd") {
        ; * advanced-gated: without Advanced mode the AHK Send type is
        ;   not offered - a stored snd: token edits as Sequence (their
        ;   runtime behavior is identical: both are plain Send)
        if (App.Settings["AdvancedMode"]) {
            which := 10
            g["AS"].Value := arg
        } else {
            which := 7
            g["ASeq"].Value := arg
        }
    } else if (op = "mm") {
        which := 6
        p := StrSplit(StrReplace(SubStr(tok, 4), "{PIPE}", "|"), ",")
        if (p.Length >= 2) {
            g["AMX"].Value := p[1]
            g["AMY"].Value := p[2]
        }
        if (p.Length >= 3 && StrLower(p[3]) = "rel")
            g["ARel"].Value := 1
        if (p.Length >= 4 && SubStr(p[4], 1, 5) = "hold:")
            g["AHold"].Value := SubStr(p[4], 6)
    } else if (op = "loop") {
        which := 8
        if (parts.Length >= 3) {
            g["ALoopName"].Value := parts[2]
            g["ALoopCount"].Value := parts[3]
        } else {
            g["ALoopName"].Value := ""
            g["ALoopCount"].Value := (parts.Length >= 2) ? parts[2] : ""   ; bare "loop"
        }
    } else if (op = "endloop") {
        which := 9
        g["ALoopName"].Value := (parts.Length >= 2) ? parts[2] : ""
    }
    if (which <= 3) {
        ; * the #SM:Mode marker is the tail of the WHOLE token and can
        ;   span colon boundaries (kp:z:1#SM:Play) or sit on the key
        ;   (kp:z#SM:Play) - split it off the token FIRST, then split
        ;   the base so the key and hold parse cleanly (round 126)
        baseTok := tok
        smTxt := ""
        hashAt := InStr(tok, "#SM:")
        if (hashAt > 0) {
            baseTok := SubStr(tok, 1, hashAt - 1)
            smTxt := SubStr(tok, hashAt + 4)
        }
        bparts := StrSplit(baseTok, ":")
        barg := (bparts.Length >= 2) ? StrReplace(bparts[2], "{PIPE}", "|") : ""
        hv := (bparts.Length >= 3) ? bparts[3] : ""
        g["AKey"].Value := barg
        try g["ASm"].Choose(SmLabelIndex(smTxt))
        if (op = "kp" && hv != "")
            g["AHoldMs"].Value := hv
    }
    g["AType"].Choose(which)
    ActionDlgTypeChange(g["AType"])
}

; Read the dialog (only the fields of the selected type matter),
; validate, write the token, hide the dialog, refresh the list.
ActionDialogSave(*) {
    g := App.ActionDlgGui
    if !IsObject(g)
        return
    typ := g["AType"].Text
    tok := ""
    if (typ = "Key press" || typ = "Key down" || typ = "Key up") {
        key := Trim(g["AKey"].Value)
        if (key = "") {
            MsgBox("Key cannot be empty.", "Error", "Icon!")
            return
        }
        op := "kp"
        if (typ = "Key down")
            op := "kd"
        else if (typ = "Key up")
            op := "ku"
        tok := op ":" key
        if (op = "kp") {
            hold := Trim(g["AHoldMs"].Value)
            if (hold != "") {
                ok := false
                try {
                    ok := (Integer(hold) >= 0)
                }
                if (!ok) {
                    MsgBox("Hold duration must be an integer >= 0.", "Error", "Icon!")
                    return
                }
                tok .= ":" hold
            }
        }
        ; * per-token Send mode (advanced): stored in-line as #SM:Mode
        if (App.Settings["AdvancedMode"]) {
            tm := SmValid(g["ASm"].Text)
            if (tm != "")
                tok .= "#SM:" tm
        }
    } else if (typ = "Wait") {
        w := Trim(g["AWait"].Value)
        ok := false
        try {
            ok := (Integer(w) >= 0 && w != "")
        }
        if (!ok) {
            MsgBox("Wait duration must be an integer >= 0.", "Error", "Icon!")
            return
        }
        tok := "w:" w
    } else if (typ = "Run command") {
        cmd := Trim(g["ACmd"].Value)
        if (cmd = "") {
            MsgBox("Command cannot be empty.", "Error", "Icon!")
            return
        }
        tok := (g["ARunWait"].Value = 1) ? "rw:" : "run:"
        tok .= cmd
    } else if (typ = "Sequence") {
        sq := Trim(g["ASeq"].Value)
        if (sq = "") {
            MsgBox("Sequence cannot be empty.", "Error", "Icon!")
            return
        }
        tok := "sq:" sq
    } else if (typ = "AHK Send") {
        if (!App.Settings["AdvancedMode"]) {
            MsgBox("AHK Send is an Advanced-mode action (enable Advanced mode in Settings).", "Error", "Icon!")
            return
        }
        s2 := Trim(g["AS"].Value)
        if (s2 = "") {
            MsgBox("The Send string cannot be empty.", "Error", "Icon!")
            return
        }
        tok := "snd:" s2
    } else if (typ = "Mouse move") {
        mx := Trim(g["AMX"].Value)
        my := Trim(g["AMY"].Value)
        ok := false
        try {
            Integer(mx)
            Integer(my)
            ok := (mx != "" && my != "")
        }
        if (!ok) {
            MsgBox("Mouse move needs integer X and Y.", "Error", "Icon!")
            return
        }
        tok := "mm:" mx "," my
        if (g["ARel"].Value = 1)
            tok .= ",rel"
        hold := Trim(g["AHold"].Value)
        if (hold != "")
            tok .= ",hold:" hold
    } else if (typ = "Loop start") {
        nm := Trim(g["ALoopName"].Value)
        cnt := Trim(g["ALoopCount"].Value)
        if (nm = "" || !RegExMatch(nm, "^[A-Za-z0-9_]+$")) {
            MsgBox("Loop name must be a non-empty word of letters/digits (a single character is fine).", "Error", "Icon!")
            return
        }
        n := 1
        ok := false
        try {
            n := Integer(cnt)
            ok := (n >= 1)
        }
        if (!ok) {
            MsgBox("Loop count must be an integer >= 1.", "Error", "Icon!")
            return
        }
        for ri, r in App.BuilderRows {
            if (ri = App.ActionDlgRow)   ; editing this row: its old name is free to keep
                continue
            lp := StrSplit(r.Tok, ":")
            if (lp.Length >= 3 && lp[2] = nm) {
                MsgBox("Loop name '" nm "' is not unique.", "Error", "Icon!")
                return
            }
        }
        tok := "loop:" nm ":" n
    } else if (typ = "Loop end") {
        nm := Trim(g["ALoopName"].Value)
        if (nm = "") {
            MsgBox("Loop end needs the name of the loop it closes.", "Error", "Icon!")
            return
        }
        ; must match a currently open loop (the row being edited is
        ; REPLACED by this one, so it is excluded from the simulation)
        depthNames := []
        found := false
        for ri, r in App.BuilderRows {
            if (ri = App.ActionDlgRow)
                continue
            rt := r.Tok
            if (SubStr(rt, 1, 5) = "loop:") {
                lp := StrSplit(rt, ":")
                if (lp.Length >= 3)
                    depthNames.Push(lp[2])
                else
                    depthNames.Push("")
            } else if (SubStr(rt, 1, 7) = "endloop") {
                if (depthNames.Length > 0)
                    depthNames.Pop()
            }
        }
        for , dn in depthNames {
            if (dn = nm)
                found := true
        }
        if (!found) {
            rowsTxt := ""
            for i, r in App.BuilderRows
                rowsTxt .= i ": " r.Tok "`n"
            MsgBox("No open loop named '" nm "' to close.`n`nCurrent actions:`n" rowsTxt, "Error", "Icon!")
            return
        }
        tok := "endloop:" nm
    }
    if (tok = "") {
        MsgBox("Fill the fields for the selected action type.", "Error", "Icon!")
        return
    }
    if (App.ActionDlgRow = 0)
        App.BuilderRows.Push({Tok: tok})
    else
        App.BuilderRows[App.ActionDlgRow].Tok := tok
    CloseActionDialog()
    FillBuilderList()
}

; ---- Hotstrings tab logic ----

; Fill the Hotstrings list with every hotstring-triggered binding
; of the active profile (any binding type; typically commands).
FillHotstringList() {
    if !IsObject(App.LV_Hotstrings)
        return
    App.LV_Hotstrings.Opt("-Redraw")
    App.LV_Hotstrings.Delete()
    shownHs := 0
    for , b in ActiveProfileMap() {
        if (SubStr(b["Key"], 1, 3) != "hs:")
            continue
        App.LV_Hotstrings.Add("", SubStr(b["Key"], 4), b["Action"], b["Enabled"] ? "Enabled" : "Disabled")
        shownHs++
    }
    App.LV_Hotstrings.Opt("+Redraw")
    ; empty state: centered overlay hint (mirrors the binding lists)
    if App.Ui.Has("EmptyHs")
        App.Ui["EmptyHs"].Visible := (shownHs = 0)
}

; Binding id for a Hotstrings-tab row (match on the trigger text).
HsRowId(row) {
    trig := ""
    try trig := App.LV_Hotstrings.GetText(row, 1)
    if (trig = "")
        return ""
    want := "hs:" trig
    ; prefer the UNSCOPED binding: several rows can share one trigger
    ; text (different scopes, indistinguishable in this list)
    fallbackId := ""
    for id, b in ActiveProfileMap() {
        if (b["Key"] = want) {
            if (b["Scope"] = "")
                return id
            if (fallbackId = "")
                fallbackId := id
        }
    }
    return fallbackId
}

; New hotstring: binding editor prefilled with the Hotstring trigger.
HsNew(*) {
    pre := Map("Type", "cmd", "Trig", "hs")
    OpenEditor("Add", "", pre)
}

HsEditSelected(*) {
    row := App.LV_Hotstrings.GetNext(0)
    if (row = 0) {
        SetStatus("Select a hotstring first")
        return
    }
    id := HsRowId(row)
    if (id != "")
        OpenEditor("Edit", id)
    else
        SetStatus("Hotstring not found")
}

HsDoubleClick(ctrl, info, *) {
    if (info = 0)
        return
    id := HsRowId(info)
    if (id != "")
        OpenEditor("Edit", id)
}

HsDeleteSelected(*) {
    row := App.LV_Hotstrings.GetNext(0)
    if (row = 0) {
        SetStatus("Select a hotstring first")
        return
    }
    id := HsRowId(row)
    if (id = "") {
        SetStatus("Hotstring not found")
        return
    }
    PushUndo()
    RemoveBinding(id)
    SetDirty()
    RefreshGuiData()
    SetStatus("Hotstring deleted")
}

HsToggleSelected(*) {
    row := App.LV_Hotstrings.GetNext(0)
    if (row = 0) {
        SetStatus("Select a hotstring first")
        return
    }
    id := HsRowId(row)
    if (id = "")
        return
    b := GetBinding(id)
    if !IsObject(b)
        return
    PushUndo()
    SetBindingEnabled(id, !b["Enabled"])
    RefreshGuiData()
}

; ---- Profile management (user request) ----
; * Macros and the three repeat settings are PER-PROFILE now: the
;   active profile's macro map is the App.MacroLib VIEW, and the
;   repeat settings sync between App.Settings and the profile store
;   at save time. Written as macro:/set: lines inside each section.

; Point App.MacroLib and the repeat settings at a profile.
SetProfileView(name) {
    if !App.ProfileMacros.Has(name)
        App.ProfileMacros[name] := Map()
    if !App.ProfileSettings.Has(name)
        App.ProfileSettings[name] := Map()
    App.MacroLib := App.ProfileMacros[name]
    ps := App.ProfileSettings[name]
    for , k in ["DoRepeatOutputs", "RepeatBuffer", "RepeatDelay", "ShellHidden"] {
        if ps.Has(k) {
            ; ! hand-edited set: lines can carry anything ("abcd", "-13");
            ;   sanitize before the values reach Sleep()/the number fields
            v := SafeInt(ps[k], -1)
            if (k = "DoRepeatOutputs" || k = "ShellHidden")
                App.Settings[k] := (v = 1) ? 1 : 0
            else {
                if (v < 0)
                    v := 0
                if (v > 1000)
                    v := 1000
                if (k = "RepeatDelay" && v > 500)
                    v := 500
                App.Settings[k] := v
            }
        } else
            ps[k] := App.Settings[k]
    }
    ; * the shell selection is PER-PROFILE: an unknown Id falls back to
    ;   the first detected shell (LoadSettings' reconcile rule)
    if ps.Has("ShellCmd") {
        found := false
        for , sh in App.Shells {
            if (sh["Id"] = ps["ShellCmd"])
                found := true
        }
        if (found)
            App.Settings["ShellCmd"] := ps["ShellCmd"]
    } else
        ps["ShellCmd"] := App.Settings["ShellCmd"]
    ; * SendMode is an ADVANCED profile setting: only loaded while
    ;   Advanced mode is on; never touched (and never overwritten
    ;   into the store) while it is off
    if (App.Settings["AdvancedMode"]) {
        if ps.Has("SendMode")
            App.Settings["SendMode"] := SmValid(ps["SendMode"]) != "" ? ps["SendMode"] : "Unspecified"
        else
            ps["SendMode"] := App.Settings["SendMode"]
    }
}

; * Write-through for the three per-profile repeat settings: every
;   live change lands in the ACTIVE profile's store immediately, so
;   Save + restart restores them from the profile (the INI value is
;   only the fallback when the profile has no set: line yet).
SyncProfileSetting(k) {
    if !App.ProfileSettings.Has(App.ActiveProfile)
        App.ProfileSettings[App.ActiveProfile] := Map()
    App.ProfileSettings[App.ActiveProfile][k] := App.Settings[k]
}

; Refresh the Profiles tab widgets from the current state.
FillProfilesTab() {
    if !App.Ui.Has("ProfNameEdit")
        return
    try {
        App.Ui["ProfNameEdit"].Value := App.ActiveProfile
        if App.Ui.Has("PDeleteBtn")
            App.Ui["PDeleteBtn"].Text := (App.ActiveProfile = "Default") ? "Clear profile" : "Delete profile"
        ; renaming Default is not allowed - disable the controls
        isDef := (App.ActiveProfile = "Default")
        if App.Ui.Has("PRenameBtn")
            App.Ui["PRenameBtn"].Enabled := !isDef
        App.Ui["ProfNameEdit"].Enabled := !isDef
        if App.Ui.Has("ProfHint")
            App.Ui["ProfHint"].Text := isDef ? "Renaming is disabled for the Default profile." : "Rename target: type the new name for the ACTIVE profile, then press Rename."
        if App.Ui.Has("ProfileDDL")
            PopulateProfileDDL()
    } catch as Err {
        LogError("profiles tab refresh: " Err.Message)
    }
}

ProfileSave(*) {
    ; one-time warning when overriding Default
    if (App.ActiveProfile = "Default" && !App.Settings["WarnedDefaultOverride"]) {
        r := MsgBox("You are about to save into the DEFAULT profile.`nThis is the profile ZxCMC loads at startup.`n`nSave anyway?", App.Name, "YesNo Icon! Default2")
        if (r != "Yes")
            return
        App.Settings["WarnedDefaultOverride"] := 1
        try SaveSettings()
    }
    if SaveConfig(App.ConfigFile)
        SetStatus("Profile '" App.ActiveProfile "' saved")
}

; "New profile...": three creation modes (user request).
ProfileNewDialog(*) {
    pd := Gui("-MaximizeBox +OwnDialogs", App.Name " - New Profile")
    SetWinBg(pd)
    ThemedFont(pd, "s10 c" App.Theme["Text"])
    pd.Add("Text", "x16 y14 w340 h20", "How should the new profile be created?")
    modeDDL := pd.Add("DDL", "x16 y40 w340 vMode Choose1" FaceBg()
        , ["Create from current settings", "Clone an existing profile", "Create new empty profile"])
    modeDDL.OnEvent("Change", NewDlgModeChange)
    pd.Add("Text", "x16 y78 w340 h20", "New profile name:")
    pd.Add("Edit", "x16 y102 w340 h22 vNName " EditColors(), "")
    cloneDDL := pd.Add("DDL", "x16 y138 w340 vClone" FaceBg(), [])
    pd.Add("Text", "x16 y172 w340 h20 vCloneLbl", "(select the profile to copy)")
    cloneDDL.Visible := false
    pd["CloneLbl"].Visible := false
    cloneCount := 0
    for , pn in ProfileNamesSorted() {
        if (pn != "Default") {
            cloneDDL.Add(pn)
            cloneCount++
        }
    }
    ; ! Choose(1) on an EMPTY list throws on both engines - the first
    ;   run (only the Default profile exists) must not crash the dialog
    if (cloneCount > 0)
        cloneDDL.Choose(1)
    okBtn := pd.Add("Button", "x96 y206 w100 h30" BtnBg(), "Create")
    okBtn.OnEvent("Click", ProfileNewCreate.Bind(pd))
    caBtn := pd.Add("Button", "x206 y206 w100 h30" BtnBg(), "Cancel")
    caBtn.OnEvent("Click", (*) => pd.Destroy())
    pd.Show("w390 h250")
}

; Mode DDL: the clone selector is visible only in "Clone" mode (2).
NewDlgModeChange(ctrl, *) {
    g := ctrl.Gui
    show := (ctrl.Value = 2)
    try g["Clone"].Visible := show
    try g["CloneLbl"].Visible := show
}

ProfileNamesSorted() {
    names := []
    for name, profile in App.Profiles
        names.Push(name)
    return names
}

ProfileNewCreate(pd, *) {
    mode := pd["Mode"].Value
    name := Trim(pd["NName"].Value)
    if !ProfileNameOk(name)
        return
    if App.Profiles.Has(name) {
        MsgBox("A profile named '" name "' already exists.", "Error", "Icon!")
        return
    }
    cloneName := pd["Clone"].Text
    pd.Destroy()
    App.Profiles[name] := Map()
    App.ProfileMacros[name] := Map()
    App.ProfileSettings[name] := Map()
    if (mode = 1) {
        dst := App.Profiles[name]
        for id, b in App.Profiles[App.ActiveProfile]
            dst[id] := CloneBinding(b)
        for mn, ms in App.MacroLib
            App.ProfileMacros[name][mn] := ms
        for k, v in App.ProfileSettings[App.ActiveProfile]
            App.ProfileSettings[name][k] := v
    } else if (mode = 2) {
        if (cloneName = "" || !App.Profiles.Has(cloneName)) {
            MsgBox("Select a profile to clone.", "Error", "Icon!")
            return
        }
        dst := App.Profiles[name]
        for id, b in App.Profiles[cloneName]
            dst[id] := CloneBinding(b)
        for mn, ms in App.ProfileMacros[cloneName]
            App.ProfileMacros[name][mn] := ms
        for k, v in App.ProfileSettings[cloneName]
            App.ProfileSettings[name][k] := v
    }
    SwitchProfile(name)
    RebuildProfilesMenu()
    RefreshGuiData()
    SetDirty()
    SetStatus((mode = 1) ? "Profile '" name "' created from current" : (mode = 2) ? "Profile '" name "' cloned from '" cloneName "'" : "Profile '" name "' created (empty)")
}

ProfileSaveAs(*) {
    ib := InputBox("Save the current profile as:", App.Name " - Save As", "w400 h160")
    if (ib.Result != "OK")
        return
    name := Trim(ib.Value)
    if !ProfileNameOk(name)
        return
    if (App.Profiles.Has(name) && name != App.ActiveProfile) {
        if (MsgBox("Profile '" name "' already exists. Overwrite?", App.Name, "YesNo Icon! Default2") != "Yes")
            return
    }
    if !App.Profiles.Has(name)
        App.Profiles[name] := Map()
    ; deep-copy bindings, macros, settings into the new profile
    dst := App.Profiles[name]
    for id, b in App.Profiles[App.ActiveProfile]
        dst[id] := CloneBinding(b)
    App.ProfileMacros[name] := Map()
    for mn, ms in App.MacroLib
        App.ProfileMacros[name][mn] := ms
    App.ProfileSettings[name] := Map()
    for k, v in App.ProfileSettings[App.ActiveProfile]
        App.ProfileSettings[name][k] := v
    SwitchProfile(name)
    if SaveConfig(App.ConfigFile)
        SetStatus("Saved as profile '" name "' (now active)")
}

ProfileNameOk(name) {
    if (name = "" || InStr(name, ";") || InStr(name, "[") || InStr(name, "]") || InStr(name, "*") || InStr(name, "|")) {
        MsgBox("Profile name cannot be empty or contain special characters", "Error", "Icon!")
        return false
    }
    return true
}

ProfileRename(*) {
    if !App.Ui.Has("ProfNameEdit")
        return
    if (App.ActiveProfile = "Default") {
        SetStatus("The Default profile cannot be renamed")
        return
    }
    newName := Trim(App.Ui["ProfNameEdit"].Value)
    oldName := App.ActiveProfile
    if !ProfileNameOk(newName)
        return
    if (newName = oldName)
        return
    if App.Profiles.Has(newName) {
        MsgBox("A profile named '" newName "' already exists.", "Error", "Icon!")
        return
    }
    App.Profiles[newName] := App.Profiles[oldName]
    App.Profiles.Delete(oldName)
    App.ProfileMacros[newName] := App.MacroLib
    if App.ProfileMacros.Has(oldName)
        App.ProfileMacros.Delete(oldName)
    App.ProfileSettings[newName] := App.ProfileSettings.Has(oldName) ? App.ProfileSettings[oldName] : Map()
    if App.ProfileSettings.Has(oldName)
        App.ProfileSettings.Delete(oldName)
    App.ActiveProfile := newName
    App.Settings["ActiveProfile"] := newName
    ; // the old no-op self-assignment of WarnedDefaultOverride removed
    RebuildProfilesMenu()
    RefreshGuiData()
    SetDirty()
    SetStatus("Profile renamed to '" newName "'")
}

ProfileExport(*) {
    ; ? the hard-coded "\" breaks the default path under Unix (JoinPath
    ;   is not used here) - flagged in the round-113 report, fix pending
    file := FileSelect("S24", A_ScriptDir "\profile.cfg", "Export profile", "Config Files (*.cfg)")
    if (file = "")
        return
    SyncProfileSettings()
    text := ""
    name := App.ActiveProfile
    if (name = "Default") {
        ; Default exports with its full section so imports land correctly
        text .= ProfileSectionText("Default", App.Profiles["Default"])
    } else {
        text .= ProfileSectionText(name, App.Profiles[name])
    }
    try {
        if FileExist(file)
            FileDelete(file)
        FileAppend(text, file, "UTF-8-RAW")
        SetStatus("Profile '" name "' exported")
    } catch as Err {
        LogError("profile export: " Err.Message)
        SetStatus("Profile export failed - see error log")
    }
}

ProfileImport(*) {
    file := FileSelect(3, , "Select a profile .cfg to import", "Config Files (*.cfg)")
    if (file = "")
        return
    rejected := []
    tmpProfiles := Map(), tmpMacros := Map(), tmpSettings := Map()
    tmpProfiles["Default"] := Map()
    tmpMacros["Default"] := Map()
    tmpSettings["Default"] := Map()
    curP := tmpProfiles["Default"]
    curM := tmpMacros["Default"]
    curS := tmpSettings["Default"]
    section := "cmd"
    added := 0
    try {
        for , raw in StrSplit(FileRead(file, "UTF-8"), "`n", "`r") {
            line := Trim(raw)
            if (line = "" || SubStr(line, 1, 1) = ";")
                continue
            ; the --- separator switches command -> remap entries, so
            ; remaps from a profile export keep their binding type
            if RegExMatch(line, "^-{3,}$") {
                section := "key"
                continue
            }
            if (SubStr(line, 1, 9) = "[Profile:") {
                pname := Trim(SubStr(line, 10, StrLen(line) - 10))
                if (pname = "") {
                    rejected.Push({Line: 0, Reason: "empty profile name"})
                    continue
                }
                if !tmpProfiles.Has(pname) {
                    tmpProfiles[pname] := Map()
                    tmpMacros[pname] := Map()
                    tmpSettings[pname] := Map()
                }
                curP := tmpProfiles[pname]
                curM := tmpMacros[pname]
                curS := tmpSettings[pname]
                section := "cmd"
                continue
            }
            parts := StrSplit(line, ";", , 2)
            if (parts.Length < 2) {
                rejected.Push({Line: 0, Reason: "malformed line (expected KEY;PAYLOAD)"})
                continue
            }
            keypart := Trim(parts[1])
            payload := StrReplace(Trim(parts[2]), "{SEMICOLON}", ";")
            if (keypart = "" || payload = "") {
                rejected.Push({Line: 0, Reason: "malformed line (expected KEY;PAYLOAD)"})
                continue
            }
            if (SubStr(keypart, 1, 6) = "macro:" && SubStr(keypart, 7) != "") {
                curM[SubStr(keypart, 7)] := payload
                added++
            } else if (SubStr(keypart, 1, 4) = "set:" && SubStr(keypart, 5) != "") {
                curS[SubStr(keypart, 5)] := payload
                added++
            } else {
                enabled := true
                if (SubStr(keypart, 1, 1) = "*") {
                    enabled := false
                    keypart := Trim(SubStr(keypart, 2))
                }
                scope := ""
                if RegExMatch(keypart, "^([^\[\]]*)\[(.*)\]$", &m) {
                    keypart := Trim(m[1])
                    scope := m[2]
                }
                ; hotstring/pixel triggers are always command bindings:
                ; a remap section line must not produce a Type/id mismatch
                type := "cmd"
                id := ""
                icp := ""
                if (SubStr(keypart, 1, 3) = "hs:" || SubStr(keypart, 1, 3) = "px:") {
                    id := "cmd|" keypart "|" scope
                } else {
                    type := (section = "key") ? "key" : "cmd"
                    ; trailing ~/$/* run = the interception type
                    if RegExMatch(keypart, "[~$*]+$", &im2) {
                        icp := im2[0]
                        keypart := SubStr(keypart, 1, StrLen(keypart) - StrLen(icp))
                    }
                    nk := NormalizeKey(keypart)
                    if (nk = "") {
                        rejected.Push({Line: 0, Reason: "invalid key '" keypart "'"})
                        continue
                    }
                    id := type "|" nk "|" scope
                }
                smode := ""
                if (type = "key" && RegExMatch(payload, "\|SM:([A-Za-z]+)$", &smm2)) {
                    smode := SmValid(smm2[1])
                    payload := SubStr(payload, 1, StrLen(payload) - StrLen(smm2[0]))
                }
                act := (type = "key") ? NormalizeAction(payload) : payload
                curP[id] := Map("Type", type, "Key", SubStr(id, InStr(id, "|") + 1, InStr(id, "|", false, InStr(id, "|") + 1) - InStr(id, "|") - 1), "Scope", scope, "Action", act, "Enabled", enabled, "Icp", icp, "SendMode", smode, "Seq", ++App.Seq)
                added++
            }
        }
    } catch as Err {
        LogError("profile import read: " Err.Message)
        SetStatus("Profile import failed - see error log")
        return
    }
    if (added = 0) {
        ShowCfgReport(rejected)
        SetStatus("Nothing to import")
        return
    }
    ; gate: nothing has been applied yet - merge only on Yes
    msg := "Import " added " entries into their profiles?`n"
    msg .= "Rejected/skipped lines: " rejected.Length
    if (MsgBox(msg, App.Name, "YesNo Icon! Default2") != "Yes") {
        SetStatus("Profile import cancelled")
        return
    }
    PushUndo()
    try {
        for pname, prof in tmpProfiles {
            if !App.Profiles.Has(pname) {
                App.Profiles[pname] := Map()
                App.ProfileMacros[pname] := Map()
                App.ProfileSettings[pname] := Map()
            }
            if App.PhantomProfiles.Has(pname)
                App.PhantomProfiles.Delete(pname)   ; now carries real content
            for id, b in prof
                App.Profiles[pname][id] := b
            for mn, mseq in tmpMacros[pname]
                App.ProfileMacros[pname][mn] := mseq
            for sk, sv in tmpSettings[pname]
                App.ProfileSettings[pname][sk] := sv
        }
        UnregisterAllHotkeys()   ; imported enabled bindings must activate
        RegisterAllHotkeys()
        RebuildProfilesMenu()
        RefreshGuiData()
        SetDirty()
        SetStatus("Imported " added " entries into matching profiles")
        if (rejected.Length > 0)
            ShowCfgReport(rejected)
    } catch as Err {
        LogError("profile import: " Err.Message)
        SetStatus("Profile import failed - see error log")
    }
}

ProfileDeleteOrClear(*) {
    name := App.ActiveProfile
    if (name = "Default") {
        if (MsgBox("Clear the Default profile's bindings, macros and settings?", App.Name, "YesNo Icon! Default2") != "Yes")
            return
        PushUndo()
        App.Profiles["Default"] := Map()
        App.ProfileMacros["Default"] := Map()
        App.ProfileSettings["Default"] := Map()
        SetProfileView("Default")
    } else {
        if (MsgBox("Delete profile '" name "'? This cannot be undone after saving.", App.Name, "YesNo Icon! Default2") != "Yes")
            return
        PushUndo()
        ; ! Has()-guarded: Map.Delete throws UnsetItemError on a missing
        ;   key, which would kill the handler mid-way and leave the UI stale
        if App.Profiles.Has(name)
            App.Profiles.Delete(name)
        if App.ProfileMacros.Has(name)
            App.ProfileMacros.Delete(name)
        if App.ProfileSettings.Has(name)
            App.ProfileSettings.Delete(name)
        if (App.ActiveProfile = name)
            App.ActiveProfile := "Default"
        if (App.Settings["ActiveProfile"] = name)
            App.Settings["ActiveProfile"] := "Default"
        SetProfileView("Default")   ; swap macro/settings view + App.MacroLib
    }
    UnregisterAllHotkeys()   ; the deleted/cleared profile's hotkeys must go
    RegisterAllHotkeys()
    RebuildProfilesMenu()
    RefreshGuiData()
    SetDirty()
    SetStatus((name = "Default") ? "Default profile cleared" : "Profile '" name "' deleted")
}

; Sync the live repeat settings into the active profile's store.
SyncProfileSettings() {
    if !App.ProfileSettings.Has(App.ActiveProfile)
        App.ProfileSettings[App.ActiveProfile] := Map()
    ps := App.ProfileSettings[App.ActiveProfile]
    for , k in ["DoRepeatOutputs", "RepeatBuffer", "RepeatDelay", "ShellCmd", "ShellHidden"]
        ps[k] := App.Settings[k]
    if (App.Settings["AdvancedMode"])
        ps["SendMode"] := App.Settings["SendMode"]
}

; Sidebar "Save to...": copy the SELECTED items (bindings / macros /
; hotstrings, per the active tab) into a profile picked from a
; dropdown of every existing profile + "New empty profile...".
SaveSelectedTo(*) {
    names := []
    ids := []
    if (App.CTab = 4) {
        row := App.LV_Macros.GetNext(0)
        while (row != 0) {
            try names.Push(App.LV_Macros.GetText(row, 1))
            row := App.LV_Macros.GetNext(row)
        }
    } else if (App.CTab = 3) {
        row := App.LV_Hotstrings.GetNext(0)
        while (row != 0) {
            id := HsRowId(row)
            if (id != "")
                ids.Push(id)
            row := App.LV_Hotstrings.GetNext(row)
        }
    } else {
        lv := CurrentTabLV()
        if IsObject(lv) {
            row := lv.GetNext(0)
            while (row != 0) {
                id := BindingIdFromRow(lv, row)
                if (id != "")
                    ids.Push(id)
                row := lv.GetNext(row)
            }
        }
    }
    if (names.Length = 0 && ids.Length = 0) {
        SetStatus("Select the item(s) to save first")
        return
    }
    ; profile picker: every existing profile + "New empty profile..."
    ; (replaces the old free-typed InputBox - user request, round 115)
    sd := Gui("-MaximizeBox +OwnDialogs", App.Name " - Save To")
    SetWinBg(sd)
    ThemedFont(sd, "s10 c" App.Theme["Text"])
    sd.Add("Text", "x16 y16 w340 h22", "Save " (names.Length + ids.Length) " selected item(s) to profile:")
    sd.Add("DDL", "x16 y44 w340 vPProf Choose1" FaceBg(), SaveToChoices())
    okBtn := sd.Add("Button", "x96 y92 w100 h30" BtnBg(), "Save")
    okBtn.OnEvent("Click", SaveToPicked.Bind(sd, ids, names))
    caBtn := sd.Add("Button", "x206 y92 w100 h30" BtnBg(), "Cancel")
    caBtn.OnEvent("Click", (*) => sd.Destroy())
    sd.OnEvent("Close", (*) => sd.Destroy())
    sd.OnEvent("Escape", (*) => sd.Destroy())
    sd.Show("w390 h150")
}

; Dropdown entries for Save to...: every profile + the new entry.
SaveToChoices() {
    choices := ProfileNamesSorted()
    choices.Push("New empty profile...")
    return choices
}

; Save to... confirmed: apply the choice. The "New empty profile..."
; entry asks for a name first (validated like every other creation
; path). The choice is read BEFORE Destroy (round-111 lesson).
SaveToPicked(sd, ids, names, *) {
    choice := sd["PProf"].Text
    try sd.Destroy()
    if (choice = "")
        return
    pname := choice
    if (choice = "New empty profile...") {
        ib := InputBox("Name for the new profile:", App.Name " - New Profile", "w400 h160")
        if (ib.Result != "OK")
            return
        pname := Trim(ib.Value)
        if !ProfileNameOk(pname)
            return
        if App.Profiles.Has(pname) {
            MsgBox("A profile named '" pname "' already exists.", "Error", "Icon!")
            return
        }
    }
    if !App.Profiles.Has(pname) {
        App.Profiles[pname] := Map()
        App.ProfileMacros[pname] := Map()
        App.ProfileSettings[pname] := Map()
        RebuildProfilesMenu()
    }
    n := 0
    for , id in ids {
        b := GetBinding(id)
        if IsObject(b) {
            App.Profiles[pname][id] := CloneBinding(b)
            n++
        }
    }
    for , mn in names {
        if App.MacroLib.Has(mn) {
            App.ProfileMacros[pname][mn] := App.MacroLib[mn]
            n++
        }
    }
    SetDirty()
    SetStatus(n " item(s) saved to profile '" pname "'")
}

; =============================================================
; 10. Tray menu, profiles, undo, macro recorder
; =============================================================

BuildTrayMenu() {
    try TraySetIcon(JoinPath(A_ScriptDir, "icons", "gear.ico"))
    tray := A_TrayMenu
    tray.Delete()   ; removes ALL items, standard ones included (facts section 8)
    tray.Add("Show / Hide", TrayShowHide)
    tray.Default := "Show / Hide"   ; double-click... 
    tray.ClickCount := 1            ; ...and single-click show/hide
    tray.Add()
    tray.Add("Save", SaveBindings)
    tray.Add("Load", LoadBindings)
    tray.Add("Import...", ImportConfig)
    tray.Add("Export...", ExportConfig)
    tray.Add()
    RebuildProfilesMenu()   ; adds the "Profiles" submenu
    tray.Add()
    tray.Add("Record Macro...", TrayRecordMacro)
    tray.Add()
    tray.Add("Exit", DoExit)
}

; Profiles submenu: rebuilt whenever the profile set changes.
; Items carry the "Radio" option; the active name is checked and
; the previous one is unchecked by the rebuild itself.
RebuildProfilesMenu() {
    try {
        prof := Menu()
        names := []
        for name, profile in App.Profiles
            names.Push(name)
        for , name in names
            prof.Add(name, TraySwitchProfile, "Radio")
        if App.Profiles.Has(App.ActiveProfile)
            prof.Check(App.ActiveProfile)
        prof.Add()
        prof.Add("New...", TrayNewProfile)
        A_TrayMenu.Add("Profiles", prof)
    } catch as Err {
        LogError("profiles menu: " Err.Message)
    }
    PopulateProfileDDL()
}

; Tray default item (single/double click): toggle the main window.
TrayShowHide(*) {
    ToggleGui()
}

TraySwitchProfile(ItemName, *) {
    SwitchProfile(ItemName)
}

TrayNewProfile(*) {
    name := NewProfileName()
    if (name = "")
        return
    SwitchProfile(name)   ; unknown name -> created empty
}

; InputBox per facts section 16, with cancel handling.
NewProfileName() {
    IB := InputBox("Enter a name for the new profile:", App.Name " - New Profile", "w400 h160")
    if (IB.Result != "OK") {          ; "OK" | "Cancel" | "Timeout"
        SetStatus("Profile creation cancelled")
        return ""
    }
    name := Trim(IB.Value)
    if (name = "") {
        SetStatus("Profile name cannot be empty")
        return ""
    }
    ; ! same character rules as ProfileNameOk (Profiles tab) - a bad
    ;   name here would corrupt keybinds.cfg on the next save
    if (InStr(name, ";") || InStr(name, "[") || InStr(name, "]") || InStr(name, "*") || InStr(name, "|")) {
        SetStatus("Profile name cannot contain special characters.")
        return ""
    }
    return name
}

; Switch (or create) a profile; the tray radio-check and the
; Settings DDL are rebuilt; ActiveProfile is remembered.
SwitchProfile(name) {
    if (name = "")
        return
    PushUndo()
    UnregisterAllHotkeys()
    if !App.Profiles.Has(name)
        App.Profiles[name] := Map()
    App.ActiveProfile := name
    App.Settings["ActiveProfile"] := name   ; persisted at next SaveSettings
    SetProfileView(name)   ; macro/settings view + sanitized settings sync
    FillProfilesTab()
    RefreshSettingsWidgets()   ; shell/console/Send mode are per-profile
    RegisterAllHotkeys()
    RebuildProfilesMenu()
    RefreshGuiData()
    SetDirty()
    SetStatus("Profile: " name)
}

; --- Undo (feature 9; Map.Clone is shallow - manual deep clone) ---

; Deep-clone a single binding Map (all scalar fields).
CloneBinding(b) {
    nb := Map()
    for k, v in b
        nb[k] := v
    return nb
}

CloneBindings(profile) {
    clone := Map()
    for id, b in profile
        clone[id] := CloneBinding(b)   ; every field including Icp/SendMode
    return clone
}

; Full undo snapshot: ALL profiles (bindings, macros AND per-profile
; settings). Import replaces every profile while Undo must restore
; every profile, so a single-profile view is not enough.
SnapshotProfiles() {
    profs := Map(), macros := Map(), sets := Map()
    for name, prof in App.Profiles {
        profs[name] := CloneBindings(prof)
        macros[name] := App.ProfileMacros.Has(name) ? App.ProfileMacros[name].Clone() : Map()
        sets[name] := App.ProfileSettings.Has(name) ? App.ProfileSettings[name].Clone() : Map()
    }
    return {Profiles: profs, Macros: macros, Settings: sets}
}

PushUndo() {
    App.UndoStack.Push({Active: App.ActiveProfile, Snap: SnapshotProfiles()})
    while (App.UndoStack.Length > 10)
        App.UndoStack.RemoveAt(1)   ; oldest dropped
}

Undo(*) {
    if (App.UndoStack.Length = 0) {
        SetStatus("Nothing to undo")
        return
    }
    snap := App.UndoStack.Pop()
    UnregisterAllHotkeys()
    App.Profiles := snap.Snap.Profiles
    App.ProfileMacros := snap.Snap.Macros
    App.ProfileSettings := snap.Snap.Settings
    if App.Profiles.Has(snap.Active)
        App.ActiveProfile := snap.Active
    if !App.Profiles.Has(App.ActiveProfile)
        App.Profiles[App.ActiveProfile] := Map()
    ; SetProfileView points the macro view + live settings at the
    ; restored store (and sanitizes hand-edited values)
    SetProfileView(App.ActiveProfile)
    App.Settings["ActiveProfile"] := App.ActiveProfile
    RegisterAllHotkeys()
    RebuildProfilesMenu()
    RefreshGuiData()
    SetDirty()
    SetStatus("Undo")
}
; --- Macro recorder (feature 12; InputHook facts section 5) ---

TrayRecordMacro(*) {
    RecordMacroFlow()
}

RecordMacroFlow() {
    static recording := false
    if (recording) {
        SetStatus("Already recording")
        return
    }
    recording := true
    ; bindings must not fire while recording
    UnregisterAllHotkeys()
    SetStatus("Recording - press Esc to stop")
    Notify("Recording - press Esc to stop", App.Name, "Iconi")
    seq := ""
    ok := true
    try seq := RecordMacro(BuildRecorderEndKeys())
    catch as Err {
        LogError("recorder failed: " Err.Message)
        ok := false
    }
    recording := false
    RegisterAllHotkeys()
    if !ok {
        SetStatus("Recording failed - see error log")
        return
    }
    if (seq = "") {
        SetStatus("Recording cancelled")
        return
    }
    ; store into the macro library (macros are managed in their own
    ; tab and assigned to keys from there)
    ib := InputBox("Name for the recorded macro (" StrLen(seq) " chars):", App.Name " - Save Macro", "w400 h160")
    if (ib.Result != "OK" || Trim(ib.Value) = "") {
        SetStatus("Recording discarded - no name given")
        return
    }
    mname := Trim(ib.Value)
    if (InStr(mname, ";") || InStr(mname, "[") || InStr(mname, "]") || InStr(mname, "*") || InStr(mname, "|")) {
        SetStatus("Macro name cannot contain special characters - not saved")
        return
    }
    PushUndo()
    App.MacroLib[mname] := seq
    SetDirty()
    RefreshGuiData()
    SetStatus("Macro '" mname "' saved - assign it from the Macros tab")
}

; Braced canonical names of every multi-char KEY_LIST entry.
; Mouse names are harmless here - InputHook is keyboard-only and
; can never fire them; single-char keys accumulate in .Input.
BuildRecorderEndKeys() {
    endKeys := ""
    for , name in StrSplit(Keys.List, ",")
        endKeys .= "{" name "}"
    return endKeys
}

; Facts section 5 copy-ready loop: "V" passes keystrokes through
; to the active window; buffer resets on every Start(); Escape
; terminates and is NOT appended; EndKey comes back normalized.
; * Recorded TEXT is escaped so literal !, #, +, ^, { and } replay
;   as characters instead of modifiers/braces (security review F13).
RecordMacro(endKeys) {
    seq := ""
    ih := InputHook("V", endKeys)
    loop {
        ih.Start()
        reason := ih.Wait()
        if (reason != "EndKey")
            break
        if (ih.EndKey = "Escape")
            break
        seq .= EscapeSendText(ih.Input) . "{" . ih.EndKey . "}"
        if (StrLen(seq) > 100000)
            break
    }
    ih.Stop()   ; safe no-op when not in progress
    return seq
}

; Escape Send-special characters in recorded text: !, #, +, ^, { and
; } become their braced literal forms ({!}, {#}, ...). Built with
; SubStr stepping - no regex callbacks (see ConvertModifierWords).
EscapeSendText(s) {
    out := ""
    pos := 1
    loop StrLen(s) {
        c := SubStr(s, pos, 1)
        out .= InStr("!#+^{}", c) ? "{" c "}" : c
        pos++
    }
    return out
}

; =============================================================
; 11. Exit path (BUG-04, BUG-08, D-07; facts section 4)
; =============================================================

; The single exit path: button + tray Exit both land here. The
; dirty-state prompt lives in ExitFunc (OnExit), which runs for
; every exit path - including this one - so explicit exits are
; protected too (BUG-04/BUG-08; review finding 3).
DoExit(*) {
    ExitApp
}

; Vetoable OnExit callback. Rules (all doc-verified):
; ! - never throw, never call ExitApp inside the callback;
; - always try SaveSettings() first;
; - never block Logoff/Shutdown; Single (replacing instance)
;   exits WITHOUT saving bindings (the file may have been edited
;   externally and must not be clobbered);
; - any other reason: prompt whenever there are unsaved changes;
;   Cancel = return 1 (veto, stay). A failed save is surfaced
;   instead of silently exiting with the config destroyed.
ExitFunc(ExitReason, ExitCode) {
    ; * every exit path lands in the log (v0.2.4 diagnostics): an exit
    ;   reason here proves the process reached a clean shutdown; its
    ;   absence with a dead process points at an uncaught crash (now
    ;   also captured by OnError) or a native/runtime abort.
    LogError("exit: reason=" ExitReason " code=" ExitCode)
    try SaveSettings()
    catch as Err {
        LogError("exit settings save failed: " Err.Message)
    }
    if (ExitReason = "Logoff" || ExitReason = "Shutdown")
        return 0
    if (ExitReason = "Single")
        return 0
    if (App.IsDirty) {
        result := MsgBox("You have unsaved binding changes.`n`nYes = Save and exit`nNo = Exit without saving`nCancel = Stay"
            , App.Name, "YesNoCancel Icon! Default2")
        if (result = "Yes") {
            if SaveConfig(App.ConfigFile) {
                ; // App.ExitConfirmed := true removed - never read anywhere
                return 0
            }
            LogError("exit save failed - config not written")
            if (MsgBox("Saving the configuration failed - see the error log.`nExit anyway?"
                    , App.Name, "YesNo Icon! Default2") = "Yes")
                return 0
            return 1   ; veto - stay and let the user recover the file
        }
        if (result = "No")
            return 0
        return 1   ; veto - stay
    }
    return 0
}
