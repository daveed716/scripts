# PC Session Snapshot Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One PowerShell script that saves the open apps, window placements, folders and files of a Windows PC to JSON, and restores them after a planned restart.

**Architecture:** `pc_session_snapshot.ps1` holds a CLI dispatcher, an inline C# Win32 interop class (`PcSnap.Native`), pure helper functions (parsing, planning, matching, geometry) and the Windows-only capture/restore functions that call them. Pure helpers are unit-tested with Pester on any OS; the script is dot-sourceable without running its CLI.

**Tech Stack:** PowerShell 5.1 + 7.x, inline C# via `Add-Type`, COM (`Shell.Application`, `WScript.Shell`, Office), Pester 5+.

**Spec:** `docs/superpowers/specs/2026-12-15-pc-session-snapshot-design.md`

## Global Constraints

- Windows 10/11; must run in Windows PowerShell 5.1 **and** PowerShell 7. No module installs at runtime.
- Single script file `pc_session_snapshot.ps1` at repo root; tests in `tests/pc_session_snapshot.Tests.ps1`.
- Default snapshot folder: `[Environment]::GetFolderPath('MyDocuments')\PCSnapshots`; file name `yyyy-MM-dd_HHmmss[-<Name>].json`.
- Commands: `save [-Name x] [-RestoreAtNextLogon]`, `restore [file] [-TimeoutSeconds n] [-WhatIf]`, `list`, `show [file]`. `-SnapshotDir` overrides the folder on every command.
- RunOnce entry: `HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce`, value name `PCSessionSnapshotRestore`.
- Planned restarts only: no autosave, no scheduled tasks.
- Out of scope: unsaved app state, virtual desktops, elevation, Explorer tabs (each tab reopens as its own window).
- Test runner here: `$PWSH = /tmp/claude-0/s/092035425955/scratchpad/pwsh/pwsh` (scratch install; Pester 6 available).

## Review Focus

- A file path with spaces in a quoted command line (`"C:\My Docs\a b.txt"`) is extracted whole → Task 2 test.
- A window title containing a recent file name only as part of a longer word (`data.txt` vs `a.txt`) does not match; the longest real match wins → Task 2 test.
- A window saved on a monitor that is no longer connected lands on the primary monitor's work area at its saved size (clamped) → Task 4 test.
- Three Chrome windows from one process launch Chrome once, and all three are positioned; an app already running is not launched again → Task 4 tests.
- A window whose process could not be read (elevated, no `ExePath`) is skipped with a reason and does not stop the restore → Task 4 test.

---

## Snapshot schema (shared by all tasks)

```json
{
  "SchemaVersion": 1,
  "CreatedAt": "2026-12-15T10:00:00",
  "ComputerName": "PC",
  "Monitors": [ { "Primary": true, "Bounds": {"Left":0,"Top":0,"Right":1920,"Bottom":1080},
                  "WorkArea": {"Left":0,"Top":0,"Right":1920,"Bottom":1040} } ],
  "Windows": [ {
    "ZOrder": 0, "Title": "", "ClassName": "", "ProcessId": 0, "ProcessName": "notepad",
    "ExePath": "C:\\Windows\\notepad.exe", "CommandLine": "", "AppUserModelId": null,
    "FolderPath": null, "Files": [], "ShowCmd": 1,
    "NormalRect": {"Left":0,"Top":0,"Right":800,"Bottom":600}
  } ]
}
```
`ZOrder` 0 = topmost. `ShowCmd`: 1 normal, 2 minimized, 3 maximized. `FolderPath` is set only for File Explorer windows.

---

### Task 1: Script skeleton, snapshot storage, `list` / `show`

**Files:**
- Create: `pc_session_snapshot.ps1`
- Test: `tests/pc_session_snapshot.Tests.ps1`

**Interfaces:**
- Produces: `Get-DefaultSnapshotDir() -> string`; `New-SnapshotFileName([datetime]$Time, [string]$Name) -> string`; `Write-Snapshot([pscustomobject]$Snapshot, [string]$Path)`; `Read-Snapshot([string]$Path) -> pscustomobject` (throws on `SchemaVersion` ≠ 1); `Get-SnapshotFile([string]$Dir, [string]$Target) -> string` (newest `*.json` when `$Target` empty; else `$Target` as a path, else `$Dir\$Target`, else `$Dir\$Target.json`; throws `"No snapshots found in <dir>"` / `"Snapshot not found: <target>"`); `Invoke-Main([string[]]$Arguments)`.
- Script params: `param([Parameter(Position=0)][ValidateSet('save','restore','list','show')][string]$Command, [Parameter(Position=1)][string]$Target, [string]$Name, [string]$SnapshotDir, [switch]$RestoreAtNextLogon, [int]$TimeoutSeconds = 45, [string[]]$Exclude, [switch]$WhatIf)`.
- Dot-source guard: run the dispatcher only when `$MyInvocation.InvocationName -ne '.'`.

- [ ] **Step 1: Write failing tests** — `BeforeAll { . "$PSScriptRoot/../pc_session_snapshot.ps1" }`. Tests:
  - `New-SnapshotFileName ([datetime]'2026-12-15 09:05:03') ''` → `2026-12-15_090503.json`; with Name `work day` → `2026-12-15_090503-work-day.json` (non `[A-Za-z0-9_-]` chars become `-`).
  - Write then Read round-trips Title, NormalRect.Right, Files (array of 2) and an empty `Files` stays an array (`@(...).Count -eq 0`).
  - `Read-Snapshot` on JSON with `SchemaVersion: 2` throws matching `*SchemaVersion*`.
  - `Get-SnapshotFile` in `TestDrive:` with three files of different `LastWriteTime` returns the newest; by bare name without `.json` returns that file; empty dir throws `No snapshots found*`; unknown target throws `Snapshot not found*`.
- [ ] **Step 2: Run** `$PWSH -NoProfile -c "Invoke-Pester tests/pc_session_snapshot.Tests.ps1 -Output Detailed"` → FAIL (functions not defined).
- [ ] **Step 3: Implement** the functions above, `Write-Snapshot` via `ConvertTo-Json -Depth 8` with UTF-8, and `list` (table: file name, CreatedAt, window count) / `show` (CreatedAt, then one line per window: ProcessName, ShowCmd, rect, title, folder/files).
- [ ] **Step 4: Run** tests → PASS.
- [ ] **Step 5: Commit** `git add pc_session_snapshot.ps1 tests/pc_session_snapshot.Tests.ps1 && git commit -m "Add PC session snapshot skeleton and storage"`.

### Task 2: Command-line and title parsing

**Files:** Modify `pc_session_snapshot.ps1`; Test `tests/pc_session_snapshot.Tests.ps1`

**Interfaces:**
- Produces: `Split-CommandLine([string]$CommandLine) -> string[]` (Windows rules: whitespace separates, double quotes group and are removed); `Get-FileArgFromCommandLine([string]$CommandLine, [scriptblock]$Exists = { param($p) Test-Path -LiteralPath $p -PathType Leaf }) -> string|null` (skip token 0; ignore tokens starting with `-` or `/`; accept `X:\...` or `\\server\...` paths whose extension is not `.exe`/`.dll` and for which `$Exists` is true; return the last one); `Find-FileInTitle([string]$Title, [hashtable]$RecentMap) -> string|null` (keys = file names, values = full paths; case-insensitive; name must be bounded by start/end or a char outside `[\w.]`; longest name wins); `Get-ArgumentString([string]$CommandLine) -> string` (everything after the exe token, original quoting kept).

- [ ] **Step 1: Failing tests:**
  - `Split-CommandLine '"C:\Program Files\App\app.exe" --x "C:\My Docs\a b.txt"'` → 3 tokens, third `C:\My Docs\a b.txt`.
  - `Get-FileArgFromCommandLine '"C:\Windows\notepad.exe" "C:\My Docs\a b.txt"' {$true}` → `C:\My Docs\a b.txt`.
  - Same with `{$false}` → `$null`; `'app.exe --config=C:\x.json'` → `$null`; `'app.exe C:\tools\helper.dll'` → `$null`; `'app.exe \\nas\share\r.pdf'` with `{$true}` → `\\nas\share\r.pdf`.
  - `Find-FileInTitle 'data.txt - Notepad' @{'a.txt'='C:\a.txt'}` → `$null`.
  - `Find-FileInTitle 'Q4 report.xlsx - Excel' @{'report.xlsx'='C:\r.xlsx'; 'Q4 report.xlsx'='C:\q4.xlsx'}` → `C:\q4.xlsx`.
  - `Find-FileInTitle 'notes.md • Untitled' @{'NOTES.md'='D:\n.md'}` → `D:\n.md`.
  - `Get-ArgumentString '"C:\a b\x.exe" --profile-directory="Profile 1"'` → `--profile-directory="Profile 1"`; `'C:\x.exe'` → `''`.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** the four functions.
- [ ] **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `"Add command-line and title parsing helpers"`.

### Task 3: Win32 interop and `save`

**Files:** Modify `pc_session_snapshot.ps1`; Test `tests/pc_session_snapshot.Tests.ps1`

**Interfaces:**
- Consumes: Task 1 storage, Task 2 parsing.
- Produces:
  - C# class `PcSnap.Native` (added once, guarded by `-not ('PcSnap.Native' -as [type])`) with: `List<IntPtr> GetTopLevelWindows()` (EnumWindows, z-order top first), `string GetTitle(IntPtr)`, `string GetClass(IntPtr)`, `int GetPid(IntPtr)`, `bool IsVisible(IntPtr)`, `bool IsCloaked(IntPtr)` (DWMWA_CLOAKED=14), `bool IsToolWindow(IntPtr)` (WS_EX_TOOLWINDOW 0x80), `IntPtr GetOwner(IntPtr)` (GW_OWNER), `WINDOWPLACEMENT GetPlacement(IntPtr)`, `bool SetPlacement(IntPtr, int showCmd, RECT normal)`, `void BringToTop(IntPtr)` (SetWindowPos HWND_TOP, NOMOVE|NOSIZE|NOACTIVATE), `string GetProcessPath(int pid)` (QueryFullProcessImageName with PROCESS_QUERY_LIMITED_INFORMATION; null on failure), `string GetAppUserModelId(int pid)` (GetApplicationUserModelId; null if not packaged), `int GetHostedAppPid(IntPtr frame)` (for `ApplicationFrameHost`: first child window `Windows.UI.Core.CoreWindow` whose PID differs), `List<MonitorInfo> GetMonitors()` (EnumDisplayMonitors + GetMonitorInfo: Bounds, WorkArea, Primary), `void SetPerMonitorDpiAware()` (SetThreadDpiAwarenessContext(-4), ignore failure).
  - `Test-WindowIncluded([pscustomobject]$Window, [string[]]$Exclude) -> bool`: false when ClassName in `Progman, WorkerW, Shell_TrayWnd, Shell_SecondaryTrayWnd`; when ProcessName (case-insensitive, no `.exe`) in `ShellExperienceHost, StartMenuExperienceHost, SearchHost, SearchApp, TextInputHost, LockApp` or in `$Exclude`; when ProcessName is `ApplicationFrameHost` and `AppUserModelId` is empty; when Title is empty.
  - `Get-RecentFileMap() -> hashtable` (Recent folder `*.lnk` newest-last so newest wins; key = lnk name minus `.lnk`; value = `WScript.Shell` TargetPath when it is an existing file).
  - `Get-ExplorerFolders() -> hashtable` hwnd(int64) → `string[]` folder paths (`Shell.Application`.Windows(), items whose `FullName` ends in `explorer.exe`; path from `Document.Folder.Self.Path`; skip `::{` virtual paths).
  - `Get-OfficeDocuments() -> hashtable` exe name (`winword`,`excel`,`powerpnt`) → `string[]` full paths, via active objects `Word.Application`/`Excel.Application`/`PowerPoint.Application` (`[Runtime.InteropServices.Marshal]::GetActiveObject` on 5.1; on 7 a `PcSnap.Native.GetActiveObject(progId)` P/Invoke to oleaut32 `GetActiveObject` + `CLSIDFromProgID`). Any failure → app omitted.
  - `Get-LiveWindows([string[]]$Exclude) -> pscustomobject[]` in the schema's window shape without `Files`/`FolderPath` resolution, used by both save and restore. `CommandLine` from one `Get-CimInstance Win32_Process` query keyed by PID.
  - `Save-Snapshot([string]$Dir, [string]$Name, [switch]$RestoreAtNextLogon, [string[]]$Exclude) -> string` path: fills `FolderPath` (first folder for that hwnd; extra tabs become extra window entries with the same placement), `Files` (Office docs for Office exes, else command-line file, else title match), `Monitors`; writes; if `-RestoreAtNextLogon` sets the RunOnce value to `powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "<script>" restore "<snapshot path>"`. Prints a summary (window count, folders, files).
  - On non-Windows, `save`/`restore` (without `-WhatIf`) throw `"This command needs Windows."`.

- [ ] **Step 1: Failing tests:** `Test-WindowIncluded` cases — notepad with title → true; ClassName `Shell_TrayWnd` → false; `SearchHost` → false; `ApplicationFrameHost` with AUMID `Microsoft.WindowsCalculator_8wekyb3d8bbwe!App` → true and without → false; ProcessName `Teams` with `-Exclude 'teams'` → false; empty title → false. Plus `'PcSnap.Native' -as [type]` is not null after dot-sourcing (the C# compiles on any OS).
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** everything in Produces. Call `SetPerMonitorDpiAware()` at the start of save and restore.
- [ ] **Step 4: Run** tests → PASS; also `$PWSH -NoProfile -c "[void][System.Management.Automation.Language.Parser]::ParseFile('pc_session_snapshot.ps1',[ref]\$null,[ref]\$e); \$e"` → no errors.
- [ ] **Step 5: Commit** `"Add window capture and save command"`.

### Task 4: Restore planning, matching and geometry

**Files:** Modify `pc_session_snapshot.ps1`; Test `tests/pc_session_snapshot.Tests.ps1`

**Interfaces:**
- Consumes: Task 2 `Get-ArgumentString`; schema.
- Produces:
  - `Get-WindowMatchKey([pscustomobject]$Window) -> string`: `aumid:<id>` if AppUserModelId, else `folder:<path lower>` if FolderPath, else `exe:<ExePath lower>`, else `$null`.
  - `Get-LaunchPlan([pscustomobject[]]$Windows, [string[]]$RunningExePaths, [string[]]$RunningAumids, [string[]]$OpenFolders) -> @{ Launches = [pscustomobject[]]; Skipped = [pscustomobject[]] }`. Launch item: `{ Kind; FilePath; Arguments; Description }`. Rules, deduped by key, comparisons case-insensitive:
    - FolderPath → `explorer.exe "<path>"` (Kind `Folder`) unless in `$OpenFolders`.
    - AppUserModelId → `explorer.exe shell:AppsFolder\<aumid>` (Kind `App`) unless in `$RunningAumids`.
    - Files non-empty → one `<ExePath> "<file>"` per file (Kind `File`), even if the exe runs.
    - else ExePath → `<ExePath> <Get-ArgumentString CommandLine>` (Kind `Exe`) unless in `$RunningExePaths`; for `chrome`, `msedge`, `brave`, `vivaldi` append `--restore-last-session` if absent.
    - no ExePath and no AUMID → Skipped `{ Window; Reason = 'Program path unreadable (elevated or protected process)' }`.
  - `Select-WindowMatches([pscustomobject[]]$Saved, [pscustomobject[]]$Live) -> pscustomobject[]` of `{ Saved; Live }`: candidates need equal match keys; score 3 equal titles, 2 one title contains the other, 1 otherwise; assign highest score first, ties by saved ZOrder; each live and saved window used at most once.
  - `Resolve-TargetRect([pscustomobject]$Rect, [pscustomobject[]]$Monitors) -> pscustomobject`: unchanged if the rect's centre is inside any monitor's `Bounds`; else moved to the primary `WorkArea` top-left + 40px each way, width clamped to `workWidth - 40` and height to `workHeight - 40` (so the window ends at the work area's edge at most).

- [ ] **Step 1: Failing tests:**
  - Plan: three windows `exe:C:\...\chrome.exe` same CommandLine → one launch, Arguments contains `--restore-last-session` once.
  - Plan: notepad `Exe` window with notepad in `$RunningExePaths` → no launch.
  - Plan: two Explorer windows `C:\Users` and `c:\users` → one Folder launch; with `C:\Users` in `$OpenFolders` → none.
  - Plan: window with Files `C:\a.docx`,`C:\b.docx` → two File launches with quoted paths.
  - Plan: window with no ExePath/AUMID → in Skipped with that reason; other windows still launched.
  - Matching: saved `[A "x - Notepad", B "y - Notepad"]`, live `[ "y - Notepad", "x - Notepad", "z - Paint" ]` → A↔x, B↔y, Paint unmatched.
  - Matching: saved 3 chrome windows, live 3 chrome windows with changed titles → 3 pairs.
  - Geometry: rect `{3000,100,3800,700}` with only primary `{0,0,1920,1080}` (work area bottom 1040) → `{40,40,840,640}`; rect `{-500,0,2500,2000}` off-centre case: centre `(1000,1000)` inside → unchanged; offscreen rect 3000×1500 → clamped to `{40,40,1920,1040}`.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** the four functions.
- [ ] **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `"Add restore planning and window matching"`.

### Task 5: `restore` command, `-WhatIf`, README

**Files:** Modify `pc_session_snapshot.ps1`, `README.md`; Test `tests/pc_session_snapshot.Tests.ps1`

**Interfaces:**
- Consumes: Tasks 1–4.
- Produces: `Restore-Snapshot([string]$Path, [int]$TimeoutSeconds, [string[]]$Exclude, [switch]$WhatIf)`:
  1. Read snapshot; collect running state (`Get-LiveWindows` exe paths/AUMIDs, `Get-ExplorerFolders`) — on non-Windows with `-WhatIf` use empty lists.
  2. `Get-LaunchPlan`; print each launch (`Description`) and each skip with its reason. With `-WhatIf` stop here.
  3. `Start-Process` each launch (catch and report failures, continue), 300 ms apart.
  4. Every 1 s until all saved windows matched or `$TimeoutSeconds`: `Get-LiveWindows` + folder paths onto Explorer windows, `Select-WindowMatches` on still-unmatched saved windows vs not-yet-used live windows, `SetPlacement(hwnd, ShowCmd→ 1:SW_SHOWNOACTIVATE(4), 2:SW_SHOWMINNOACTIVE(7), 3:SW_SHOWMAXIMIZED(3), Resolve-TargetRect NormalRect)`. Re-apply placement once more 2 s after first match (apps that resize themselves after starting).
  5. `BringToTop` matched windows from highest ZOrder to 0.
  6. Print summary: restored N of M windows, list unmatched by title.
  - README: new "Windows session snapshot" section — what it saves, the four commands with examples, `-RestoreAtNextLogon`, `-Exclude`, execution-policy note (`powershell -ExecutionPolicy Bypass -File ...` or `Unblock-File`), and the limits from the spec.

- [ ] **Step 1: Failing test:** write a fixture snapshot (2 notepad windows same exe, 1 Explorer folder, 1 unreadable) to `TestDrive:`; `Restore-Snapshot -Path $f -WhatIf 6>&1 | Out-String` contains `notepad.exe` once, `explorer.exe "C:\Users"`, and `Program path unreadable`.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement** `Restore-Snapshot`, wire `restore` in `Invoke-Main`; write README section.
- [ ] **Step 4: Run** full suite → PASS; parser check → no errors; `$PWSH -NoProfile -File pc_session_snapshot.ps1 list -SnapshotDir <empty tmp>` prints a friendly "No snapshots" message (exit 0).
- [ ] **Step 5: Commit** `"Add restore command and README"`.
