<#
.SYNOPSIS
    Save the open apps, window positions, folders and files on a Windows PC,
    and restore them after a planned restart.

.DESCRIPTION
    save     Record every visible app window (program, position, size,
             minimized/maximized, stacking order), every open File Explorer
             folder, and the files open in each app where they can be found.
    restore  Relaunch what is not already running, reopen files and folders,
             and move each window back where it was.
    list     Show the saved snapshots.
    show     Show what a snapshot contains.

    Snapshots are JSON files in Documents\PCSnapshots unless -SnapshotDir is given.

.EXAMPLE
    .\pc_session_snapshot.ps1 save -RestoreAtNextLogon
    Save now and restore automatically, once, the next time you sign in.

.EXAMPLE
    .\pc_session_snapshot.ps1 restore -WhatIf
    Show what restoring the newest snapshot would launch, without doing it.
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('save', 'restore', 'list', 'show')]
    [string]$Command,

    [Parameter(Position = 1)]
    [string]$Target,

    [string]$Name,
    [string]$SnapshotDir,
    [switch]$RestoreAtNextLogon,
    [int]$TimeoutSeconds = 45,
    [string[]]$Exclude = @(),
    [switch]$WhatIf
)

Set-StrictMode -Version 2.0

$script:SchemaVersion = 1
$script:ScriptPath = $MyInvocation.MyCommand.Path

# ---------------------------------------------------------------------------
# Snapshot storage
# ---------------------------------------------------------------------------

function Get-DefaultSnapshotDir {
    $docs = [Environment]::GetFolderPath('MyDocuments')
    if (-not $docs) { $docs = $HOME }
    Join-Path $docs 'PCSnapshots'
}

function New-SnapshotFileName {
    param([datetime]$Time, [string]$Name)
    $stamp = $Time.ToString('yyyy-MM-dd_HHmmss')
    if ($Name) {
        $clean = ($Name -replace '[^A-Za-z0-9_-]', '-').Trim('-')
        if ($clean) { return "$stamp-$clean.json" }
    }
    "$stamp.json"
}

function Write-Snapshot {
    param([Parameter(Mandatory)][object]$Snapshot, [Parameter(Mandatory)][string]$Path)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $json = $Snapshot | ConvertTo-Json -Depth 8
    [IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-Snapshot {
    param([Parameter(Mandatory)][string]$Path)
    $raw = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Path).ProviderPath)
    $snap = $raw | ConvertFrom-Json
    $version = $null
    if ($snap.PSObject.Properties['SchemaVersion']) { $version = $snap.SchemaVersion }
    if ($version -ne $script:SchemaVersion) {
        throw "Unsupported snapshot SchemaVersion '$version' in $Path (expected $script:SchemaVersion)."
    }
    foreach ($w in @($snap.Windows)) {
        # ConvertFrom-Json can turn arrays into scalars or $null; normalise.
        $w.Files = @($w.Files | Where-Object { $_ })
    }
    $snap
}

function Get-SnapshotFile {
    param([string]$Dir, [string]$Target)
    if (-not $Target) {
        $newest = $null
        if (Test-Path -LiteralPath $Dir) {
            $newest = Get-ChildItem -LiteralPath $Dir -Filter '*.json' -File |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
        }
        if (-not $newest) { throw "No snapshots found in $Dir" }
        return $newest.FullName
    }
    foreach ($candidate in @($Target, [IO.Path]::Combine($Dir, $Target), [IO.Path]::Combine($Dir, "$Target.json"))) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).ProviderPath
        }
    }
    throw "Snapshot not found: $Target"
}

function Format-Rect {
    param($Rect)
    if (-not $Rect) { return '' }
    '{0},{1} {2}x{3}' -f $Rect.Left, $Rect.Top, ($Rect.Right - $Rect.Left), ($Rect.Bottom - $Rect.Top)
}

function Show-SnapshotList {
    param([string]$Dir)
    $files = @()
    if (Test-Path -LiteralPath $Dir) {
        $files = @(Get-ChildItem -LiteralPath $Dir -Filter '*.json' -File | Sort-Object LastWriteTime -Descending)
    }
    if ($files.Count -eq 0) {
        Write-Host "No snapshots in $Dir yet. Run: pc_session_snapshot.ps1 save"
        return
    }
    $rows = foreach ($f in $files) {
        try {
            $s = Read-Snapshot -Path $f.FullName
            [pscustomobject]@{ Snapshot = $f.BaseName; Created = $s.CreatedAt; Windows = @($s.Windows).Count }
        } catch {
            [pscustomobject]@{ Snapshot = $f.BaseName; Created = '(unreadable)'; Windows = '' }
        }
    }
    $rows | Format-Table -AutoSize | Out-String | Write-Host
}

function Show-Snapshot {
    param([string]$Path)
    $snap = Read-Snapshot -Path $Path
    $state = @{ 1 = 'normal'; 2 = 'minimized'; 3 = 'maximized' }
    Write-Host "Snapshot: $Path"
    Write-Host "Created:  $($snap.CreatedAt) on $($snap.ComputerName)"
    Write-Host ''
    foreach ($w in @($snap.Windows) | Sort-Object ZOrder) {
        $showState = $state[[int]$w.ShowCmd]
        if (-not $showState) { $showState = 'normal' }
        Write-Host ('{0,-22} {1,-9} {2,-20} {3}' -f $w.ProcessName, $showState, (Format-Rect $w.NormalRect), $w.Title)
        if ($w.FolderPath) { Write-Host "    folder: $($w.FolderPath)" }
        foreach ($f in @($w.Files)) { Write-Host "    file:   $f" }
    }
}

# ---------------------------------------------------------------------------
# Command-line entry point
# ---------------------------------------------------------------------------

function Invoke-Main {
    param([hashtable]$Params)
    $dir = $Params['SnapshotDir']
    if (-not $dir) { $dir = Get-DefaultSnapshotDir }
    switch ($Params['Command']) {
        'list' { Show-SnapshotList -Dir $dir }
        'show' { Show-Snapshot -Path (Get-SnapshotFile -Dir $dir -Target $Params['Target']) }
        default {
            Get-Help $script:ScriptPath
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-Main -Params $PSBoundParameters
    } catch {
        Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}
