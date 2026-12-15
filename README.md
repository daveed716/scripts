# Scripts

## SATA hard drive deal finder

`best_sata_drive_deals.py` collects SATA hard-drive listings from eBay,
Amazon, and ServerPartsDeals, calculates the effective price per
terabyte, and writes the sorted results to a CSV file.

### Prerequisites

Install the Python dependencies:

```bash
pip install -r requirements.txt
```

The script expects API credentials via environment variables:


- `EBAY_CLIENT_ID` – eBay REST API client identifier.
- `EBAY_CLIENT_SECRET` – eBay REST API client secret.

- `SERPAPI_KEY` – SerpAPI key used to query Amazon search results.

### Usage

```bash
python best_sata_drive_deals.py --output sata_deals.csv --limit 25 --verbose
```

The generated CSV contains the source marketplace, product title, item
link, advertised capacity, total price (price + shipping), and price per
terabyte.  Missing integrations are skipped automatically when the
required credentials are not provided.

## Windows session snapshot

`pc_session_snapshot.ps1` saves what is open on a Windows 10/11 PC before a
planned restart and puts it back afterwards:

- every visible app window: which program, where it sits, its size, whether it
  is minimized or maximized, and the stacking order
- every open File Explorer folder
- open files, where they can be found: Word, Excel and PowerPoint documents
  exactly; for other apps, the file in the app's command line or a window title
  that matches a file in your Recent items
- Store apps (Settings, Calculator, Windows Terminal, the new Notepad, ...)

It needs nothing installed and works in Windows PowerShell 5.1 and
PowerShell 7. Snapshots are JSON files in `Documents\PCSnapshots`.

### Usage

Windows blocks downloaded scripts by default. Unblock it once:

```powershell
Unblock-File .\pc_session_snapshot.ps1
```

or run it with `powershell -ExecutionPolicy Bypass -File .\pc_session_snapshot.ps1 ...`.

```powershell
# Save now, and restore automatically (once) the next time you sign in
.\pc_session_snapshot.ps1 save -RestoreAtNextLogon

# Save with a name
.\pc_session_snapshot.ps1 save -Name before-update

# See what restoring would launch, without launching or moving anything
.\pc_session_snapshot.ps1 restore -WhatIf

# Restore the newest snapshot, or a named one
.\pc_session_snapshot.ps1 restore
.\pc_session_snapshot.ps1 restore before-update

# Browse snapshots
.\pc_session_snapshot.ps1 list
.\pc_session_snapshot.ps1 show before-update
```

Options:

- `-Exclude teams,slack`: leave these programs out (save and restore).
- `-TimeoutSeconds 90`: how long `restore` waits for slow apps' windows to
  appear (default 45).
- `-SnapshotDir D:\snaps`: use another folder for snapshots.

On restore, apps that are already running are not started again, but their
windows are still moved into place. Chrome, Edge, Brave and Vivaldi are started
with `--restore-last-session` so they reopen their own tabs. A window saved on a
monitor that is no longer connected is moved onto the main screen.

### Limits

- Unsaved work inside apps is not restored; save your files first.
- Windows on other virtual desktops are not saved.
- Apps that ran as administrator come back without admin rights, and some of
  them can't be read at all; those are listed as skipped.
- File Explorer tabs come back as separate windows.
- Apps that don't show the file in their title or command line (and don't keep
  it in Recent items) reopen without it.
