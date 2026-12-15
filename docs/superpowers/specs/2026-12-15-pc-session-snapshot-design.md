# PC session snapshot — design

## Intent
Before a planned restart, record what is open on a Windows PC (apps, window
positions, open files and folders) and put it all back after signing in again,
so the workspace does not have to be rebuilt by hand.

## Goals
- Capture every visible top-level app window: program, command line, title,
  placement (normal rect, minimized/maximized), monitor, z-order.
- Capture File Explorer folder windows exactly.
- Capture open files best-effort: Office via COM (exact), file paths in the
  process command line, and window-title matching against the Recent items list.
- Relaunch each app once, reopen files/folders, skip apps already running, then
  wait for windows and restore their placement and stacking order.
- Store (packaged) apps relaunch through their AppUserModelID.
- Windows on a monitor that is no longer present move to the primary monitor.

## Non-goals
- Surprise reboots / background autosave (user confirmed: planned restarts only).
- Unsaved in-app state, virtual desktops, elevation, Explorer tabs (reopen as
  separate windows).

## Constraints
- Windows 10/11, no installs: one PowerShell script, works in Windows
  PowerShell 5.1 and PowerShell 7. Win32 calls via inline C# (Add-Type).
- Cannot be run in the dev environment (Linux): syntax-checked and unit-tested
  where possible; real behaviour verified by the user.

## Approaches
1. **PowerShell + inline C# (chosen).** Ships with Windows, full Win32 access.
2. Python + pywin32: matches the repo's other script, but needs Python and
   packages on the PC.
3. Windows' built-in "restart apps" setting: no window positions, opt-in apps only.

## Commands (`pc_session_snapshot.ps1`)
- `save [-Name x] [-RestoreAtNextLogon]` → `Documents\PCSnapshots\<timestamp>.json`;
  `-RestoreAtNextLogon` adds a one-time HKCU RunOnce entry.
- `restore [file] [-TimeoutSeconds n] [-WhatIf]` → newest snapshot by default.
- `list`, `show [file]`.

## Left to the builder
Window filtering rules, matching heuristics between saved and relaunched
windows, default exclusions, timeouts.
