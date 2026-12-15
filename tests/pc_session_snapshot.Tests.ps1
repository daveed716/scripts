BeforeAll {
    . "$PSScriptRoot/../pc_session_snapshot.ps1"

    function New-TestWindow {
        param([hashtable]$Props = @{})
        $w = [ordered]@{
            ZOrder = 0; Title = 'Untitled - Notepad'; ClassName = 'Notepad'; ProcessId = 100
            ProcessName = 'notepad'; ExePath = 'C:\Windows\notepad.exe'
            CommandLine = '"C:\Windows\notepad.exe"'; AppUserModelId = $null
            FolderPath = $null; Files = @(); ShowCmd = 1
            NormalRect = [pscustomobject]@{ Left = 0; Top = 0; Right = 800; Bottom = 600 }
        }
        foreach ($k in $Props.Keys) { $w[$k] = $Props[$k] }
        [pscustomobject]$w
    }
}

Describe 'New-SnapshotFileName' {
    It 'uses a sortable timestamp' {
        New-SnapshotFileName ([datetime]'2026-12-15 09:05:03') '' | Should -Be '2026-12-15_090503.json'
    }
    It 'appends a cleaned-up name' {
        New-SnapshotFileName ([datetime]'2026-12-15 09:05:03') 'work day' | Should -Be '2026-12-15_090503-work-day.json'
    }
}

Describe 'Write-Snapshot / Read-Snapshot' {
    It 'round-trips windows, rects and file lists' {
        $snap = [pscustomobject]@{
            SchemaVersion = 1; CreatedAt = '2026-12-15T10:00:00'; ComputerName = 'PC'; Monitors = @()
            Windows = @(
                (New-TestWindow @{ Title = 'a.txt - Notepad'; Files = @('C:\a.txt', 'C:\b.txt') }),
                (New-TestWindow @{ Title = 'Paint'; Files = @() })
            )
        }
        $path = Join-Path $TestDrive 'snap.json'
        Write-Snapshot -Snapshot $snap -Path $path
        $back = Read-Snapshot -Path $path
        $back.Windows[0].Title | Should -Be 'a.txt - Notepad'
        $back.Windows[0].NormalRect.Right | Should -Be 800
        @($back.Windows[0].Files).Count | Should -Be 2
        @($back.Windows[1].Files).Count | Should -Be 0
    }
    It 'rejects unknown schema versions' {
        $path = Join-Path $TestDrive 'v2.json'
        Set-Content -LiteralPath $path -Value '{"SchemaVersion":2,"Windows":[]}'
        { Read-Snapshot -Path $path } | Should -Throw '*SchemaVersion*'
    }
}

Describe 'Get-SnapshotFile' {
    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $dir | Out-Null
    }
    It 'returns the newest snapshot when no target is given' {
        $i = 0
        foreach ($n in 'old', 'newest', 'middle') {
            $p = Join-Path $dir "$n.json"; Set-Content -LiteralPath $p -Value '{}'
            $age = @{ old = 3; newest = 1; middle = 2 }[$n]
            (Get-Item -LiteralPath $p).LastWriteTime = (Get-Date).AddHours(-$age)
            $i++
        }
        Split-Path -Leaf (Get-SnapshotFile -Dir $dir -Target '') | Should -Be 'newest.json'
    }
    It 'finds a snapshot by bare name' {
        Set-Content -LiteralPath (Join-Path $dir 'mine.json') -Value '{}'
        Split-Path -Leaf (Get-SnapshotFile -Dir $dir -Target 'mine') | Should -Be 'mine.json'
    }
    It 'accepts a full path' {
        $p = Join-Path $dir 'full.json'; Set-Content -LiteralPath $p -Value '{}'
        Get-SnapshotFile -Dir 'C:\nowhere' -Target $p | Should -Be $p
    }
    It 'throws when the folder has no snapshots' {
        { Get-SnapshotFile -Dir $dir -Target '' } | Should -Throw 'No snapshots found*'
    }
    It 'throws for an unknown target' {
        { Get-SnapshotFile -Dir $dir -Target 'nope' } | Should -Throw 'Snapshot not found*'
    }
}

Describe 'Split-CommandLine' {
    It 'keeps quoted paths with spaces together' {
        $t = Split-CommandLine '"C:\Program Files\App\app.exe" --x "C:\My Docs\a b.txt"'
        $t.Count | Should -Be 3
        $t[2] | Should -Be 'C:\My Docs\a b.txt'
    }
}

Describe 'Get-FileArgFromCommandLine' {
    It 'returns a quoted file path with spaces' {
        Get-FileArgFromCommandLine '"C:\Windows\notepad.exe" "C:\My Docs\a b.txt"' { $true } | Should -Be 'C:\My Docs\a b.txt'
    }
    It 'ignores paths that do not exist' {
        Get-FileArgFromCommandLine '"C:\Windows\notepad.exe" "C:\My Docs\a b.txt"' { $false } | Should -BeNullOrEmpty
    }
    It 'ignores switches that contain paths' {
        Get-FileArgFromCommandLine 'app.exe --config=C:\x.json' { $true } | Should -BeNullOrEmpty
    }
    It 'ignores program libraries' {
        Get-FileArgFromCommandLine 'app.exe C:\tools\helper.dll' { $true } | Should -BeNullOrEmpty
    }
    It 'accepts network paths' {
        Get-FileArgFromCommandLine 'app.exe \\nas\share\r.pdf' { $true } | Should -Be '\\nas\share\r.pdf'
    }
}

Describe 'Find-FileInTitle' {
    It 'does not match a name inside a longer word' {
        Find-FileInTitle 'data.txt - Notepad' @{ 'a.txt' = 'C:\a.txt' } | Should -BeNullOrEmpty
    }
    It 'prefers the longest matching name' {
        Find-FileInTitle 'Q4 report.xlsx - Excel' @{ 'report.xlsx' = 'C:\r.xlsx'; 'Q4 report.xlsx' = 'C:\q4.xlsx' } | Should -Be 'C:\q4.xlsx'
    }
    It 'ignores letter case' {
        Find-FileInTitle 'notes.md • Untitled' @{ 'NOTES.md' = 'D:\n.md' } | Should -Be 'D:\n.md'
    }
}

Describe 'Get-ArgumentString' {
    It 'returns everything after the program, quoting kept' {
        Get-ArgumentString '"C:\a b\x.exe" --profile-directory="Profile 1"' | Should -Be '--profile-directory="Profile 1"'
    }
    It 'returns an empty string when there are no arguments' {
        Get-ArgumentString 'C:\x.exe' | Should -Be ''
    }
}

Describe 'PcSnap.Native interop' {
    It 'compiles on any OS' {
        ('PcSnap.Native' -as [type]) | Should -Not -BeNullOrEmpty
    }
}

Describe 'Test-WindowIncluded' {
    It 'keeps an ordinary app window' {
        Test-WindowIncluded (New-TestWindow) @() | Should -BeTrue
    }
    It 'drops the taskbar' {
        Test-WindowIncluded (New-TestWindow @{ ClassName = 'Shell_TrayWnd' }) @() | Should -BeFalse
    }
    It 'drops Windows shell hosts such as search' {
        Test-WindowIncluded (New-TestWindow @{ ProcessName = 'SearchHost' }) @() | Should -BeFalse
    }
    It 'keeps a Store app frame whose app is known' {
        $w = New-TestWindow @{ ProcessName = 'ApplicationFrameHost'; AppUserModelId = 'Microsoft.WindowsCalculator_8wekyb3d8bbwe!App' }
        Test-WindowIncluded $w @() | Should -BeTrue
    }
    It 'drops a Store app frame whose app is unknown' {
        Test-WindowIncluded (New-TestWindow @{ ProcessName = 'ApplicationFrameHost' }) @() | Should -BeFalse
    }
    It 'drops programs the user excluded, ignoring case and .exe' {
        Test-WindowIncluded (New-TestWindow @{ ProcessName = 'Teams' }) @('teams.exe') | Should -BeFalse
    }
    It 'drops windows without a title' {
        Test-WindowIncluded (New-TestWindow @{ Title = '' }) @() | Should -BeFalse
    }
}

Describe 'Get-LaunchPlan' {
    BeforeAll {
        $chrome = 'C:\Program Files\Google\Chrome\Application\chrome.exe'
        function Plan($windows, $exes = @(), $aumids = @(), $folders = @()) {
            Get-LaunchPlan -Windows $windows -RunningExePaths $exes -RunningAumids $aumids -OpenFolders $folders
        }
    }
    It 'launches a browser with three windows once, asking it to restore its tabs' {
        $ws = 1..3 | ForEach-Object { New-TestWindow @{ ZOrder = $_; ProcessName = 'chrome'; ExePath = $chrome; CommandLine = "`"$chrome`"" } }
        $p = Plan $ws
        @($p.Launches).Count | Should -Be 1
        ([regex]::Matches($p.Launches[0].Arguments, '--restore-last-session')).Count | Should -Be 1
    }
    It 'does not relaunch an app that is already running' {
        $p = Plan @(New-TestWindow) @('c:\windows\NOTEPAD.EXE')
        @($p.Launches).Count | Should -Be 0
    }
    It 'opens each folder once, ignoring case' {
        $ws = @(
            (New-TestWindow @{ ProcessName = 'explorer'; ExePath = 'C:\Windows\explorer.exe'; FolderPath = 'C:\Users' }),
            (New-TestWindow @{ ProcessName = 'explorer'; ExePath = 'C:\Windows\explorer.exe'; FolderPath = 'c:\users' })
        )
        $p = Plan $ws @('C:\Windows\explorer.exe')
        @($p.Launches).Count | Should -Be 1
        $p.Launches[0].Kind | Should -Be 'Folder'
        $p.Launches[0].Arguments | Should -Be '"C:\Users"'
    }
    It 'skips a folder that is already open' {
        $w = New-TestWindow @{ ProcessName = 'explorer'; ExePath = 'C:\Windows\explorer.exe'; FolderPath = 'C:\Users' }
        @((Plan @($w) @() @() @('C:\Users')).Launches).Count | Should -Be 0
    }
    It 'opens each file with its program' {
        $w = New-TestWindow @{ ProcessName = 'winword'; ExePath = 'C:\Office\WINWORD.EXE'; Files = @('C:\a.docx', 'C:\b.docx') }
        $p = Plan @($w) @('C:\Office\WINWORD.EXE')
        @($p.Launches).Count | Should -Be 2
        $p.Launches[0].Kind | Should -Be 'File'
        $p.Launches[0].FilePath | Should -Be 'C:\Office\WINWORD.EXE'
        $p.Launches[1].Arguments | Should -Be '"C:\b.docx"'
    }
    It 'launches Store apps through their app id' {
        $w = New-TestWindow @{ ProcessName = 'applicationframehost'; AppUserModelId = 'Microsoft.WindowsCalculator_8wekyb3d8bbwe!App' }
        $p = Plan @($w)
        $p.Launches[0].Kind | Should -Be 'App'
        $p.Launches[0].Arguments | Should -Be 'shell:AppsFolder\Microsoft.WindowsCalculator_8wekyb3d8bbwe!App'
    }
    It 'skips windows whose program could not be read, and keeps going' {
        $ws = @((New-TestWindow @{ ExePath = $null; ProcessName = 'taskmgr' }), (New-TestWindow @{ ProcessName = 'paint'; ExePath = 'C:\mspaint.exe'; CommandLine = 'C:\mspaint.exe' }))
        $p = Plan $ws
        @($p.Skipped).Count | Should -Be 1
        $p.Skipped[0].Reason | Should -Be 'Program path unreadable (elevated or protected process)'
        @($p.Launches).Count | Should -Be 1
    }
}

Describe 'Select-WindowMatches' {
    It 'pairs windows of the same program by title' {
        $saved = @((New-TestWindow @{ ZOrder = 0; Title = 'x - Notepad' }), (New-TestWindow @{ ZOrder = 1; Title = 'y - Notepad' }))
        $live = @((New-TestWindow @{ Title = 'y - Notepad' }), (New-TestWindow @{ Title = 'x - Notepad' }),
            (New-TestWindow @{ Title = 'z - Paint'; ProcessName = 'mspaint'; ExePath = 'C:\mspaint.exe' }))
        $m = @(Select-WindowMatches -Saved $saved -Live $live)
        $m.Count | Should -Be 2
        ($m | Where-Object { $_.Saved.Title -eq 'x - Notepad' }).Live.Title | Should -Be 'x - Notepad'
        ($m | Where-Object { $_.Saved.Title -eq 'y - Notepad' }).Live.Title | Should -Be 'y - Notepad'
    }
    It 'pairs every browser window even when the titles changed' {
        $mk = { param($t) New-TestWindow @{ Title = $t; ProcessName = 'chrome'; ExePath = 'C:\chrome.exe' } }
        $saved = @((& $mk 'a'), (& $mk 'b'), (& $mk 'c'))
        $live = @((& $mk 'd'), (& $mk 'e'), (& $mk 'f'))
        @(Select-WindowMatches -Saved $saved -Live $live).Count | Should -Be 3
    }
}

Describe 'Resolve-TargetRect' {
    BeforeAll {
        $primary = [pscustomobject]@{ Primary = $true
            Bounds = [pscustomobject]@{ Left = 0; Top = 0; Right = 1920; Bottom = 1080 }
            WorkArea = [pscustomobject]@{ Left = 0; Top = 0; Right = 1920; Bottom = 1040 } }
        function NewRect($l, $t, $r, $b) { [pscustomobject]@{ Left = $l; Top = $t; Right = $r; Bottom = $b } }
        function AsText($x) { '{0},{1},{2},{3}' -f $x.Left, $x.Top, $x.Right, $x.Bottom }
    }
    It 'moves a window from a missing monitor onto the main screen' {
        AsText (Resolve-TargetRect (NewRect 3000 100 3800 700) @($primary)) | Should -Be '40,40,840,640'
    }
    It 'leaves a window whose centre is on a screen alone' {
        AsText (Resolve-TargetRect (NewRect (-500) 0 2500 2000) @($primary)) | Should -Be '-500,0,2500,2000'
    }
    It 'shrinks an oversized off-screen window to fit' {
        AsText (Resolve-TargetRect (NewRect 3000 0 6000 1500) @($primary)) | Should -Be '40,40,1920,1040'
    }
}

Describe 'Restore-Snapshot -WhatIf' {
    It 'lists what it would launch and skip without launching anything' {
        $snap = [pscustomobject]@{
            SchemaVersion = 1; CreatedAt = '2026-12-15T10:00:00'; ComputerName = 'PC'; Monitors = @()
            Windows = @(
                (New-TestWindow @{ ZOrder = 0; Title = 'a - Notepad' }),
                (New-TestWindow @{ ZOrder = 1; Title = 'b - Notepad' }),
                (New-TestWindow @{ ZOrder = 2; Title = 'Users'; ProcessName = 'explorer'; ExePath = 'C:\Windows\explorer.exe'; FolderPath = 'C:\Users' }),
                (New-TestWindow @{ ZOrder = 3; Title = 'Task Manager'; ProcessName = 'taskmgr'; ExePath = $null })
            )
        }
        $f = Join-Path $TestDrive 'whatif.json'
        Write-Snapshot -Snapshot $snap -Path $f
        $out = Restore-Snapshot -Path $f -WhatIf 6>&1 | Out-String
        ([regex]::Matches($out, 'notepad\.exe')).Count | Should -Be 1
        $out | Should -BeLike '*explorer.exe "C:\Users"*'
        $out | Should -BeLike '*Program path unreadable*'
    }
}

Describe 'Show-SnapshotList' {
    It 'lists each snapshot with its window count' {
        $dir = Join-Path $TestDrive 'listing'
        $snap = [pscustomobject]@{ SchemaVersion = 1; CreatedAt = '2026-12-15T10:00:00'; ComputerName = 'PC'; Monitors = @()
            Windows = @((New-TestWindow), (New-TestWindow @{ ZOrder = 1 })) }
        Write-Snapshot -Snapshot $snap -Path (Join-Path $dir '2026-12-15_100000-demo.json')
        $out = Show-SnapshotList -Dir $dir 6>&1 | Out-String
        $out | Should -BeLike '*2026-12-15_100000-demo*'
        $out | Should -BeLike '*2026-12-15 10:00*'
    }
}

Describe 'Get-SnapshotFile by saved name' {
    It 'finds a snapshot by the name given when it was saved' {
        $dir = Join-Path $TestDrive 'named'
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir '2026-12-15_100000-demo.json') -Value '{}'
        Split-Path -Leaf (Get-SnapshotFile -Dir $dir -Target 'demo') | Should -Be '2026-12-15_100000-demo.json'
    }
}

Describe 'Final review fixes' {
    It 'restore -Exclude leaves the excluded program out entirely' {
        $snap = [pscustomobject]@{ SchemaVersion = 1; CreatedAt = '2026-12-15T10:00:00'; ComputerName = 'PC'; Monitors = @()
            Windows = @((New-TestWindow @{ ProcessName = 'teams'; ExePath = 'C:\Teams\ms-teams.exe'; CommandLine = 'C:\Teams\ms-teams.exe'; Title = 'Teams' })) }
        $f = Join-Path $TestDrive 'exclude.json'
        Write-Snapshot -Snapshot $snap -Path $f
        $out = Restore-Snapshot -Path $f -Exclude 'teams' -WhatIf 6>&1 | Out-String
        $out | Should -Not -BeLike '*ms-teams.exe*'
    }
    It 'starts Edge with a window even when it was captured in background mode' {
        $edge = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
        $w = New-TestWindow @{ ProcessName = 'msedge'; ExePath = $edge
            CommandLine = "`"$edge`" --no-startup-window --win-session-start /prefetch:5 --profile-directory=`"Profile 1`"" }
        $p = Get-LaunchPlan -Windows @($w)
        $p.Launches[0].Arguments | Should -Be '--profile-directory="Profile 1" --restore-last-session'
    }
    It 'reopens files that were open in a Store app' {
        $w = New-TestWindow @{ ProcessName = 'notepad'; AppUserModelId = 'Microsoft.WindowsNotepad_8wekyb3d8bbwe!App'; Files = @('C:\My Docs\a b.txt') }
        $p = Get-LaunchPlan -Windows @($w)
        @($p.Launches).Count | Should -Be 1
        $p.Launches[0].Kind | Should -Be 'File'
        $p.Launches[0].FilePath | Should -Be 'C:\My Docs\a b.txt'
    }
    It 'does not treat a browser tab title as a local file' {
        $w = New-TestWindow @{ ProcessName = 'chrome'; ExePath = 'C:\chrome.exe'; CommandLine = 'C:\chrome.exe'
            Title = 'scripts/README.md at main - Google Chrome' }
        @(Get-WindowFiles -Window $w -RecentMap @{ 'README.md' = 'C:\src\README.md' } -OfficeDocs @{}).Count | Should -Be 0
    }
    It 'gives a vanished window (such as a splash screen) back to the waiting list' {
        $placed = @{ [int64]1 = @{ Saved = 'A' }; [int64]2 = @{ Saved = 'B' } }
        @(Get-VanishedPlacements -Placed $placed -LiveHwnds @([int64]2)) | Should -Be @([int64]1)
    }
    It 'reads lists that Windows PowerShell 5.1 wrote as value/Count objects' {
        $path = Join-Path $TestDrive 'ps51.json'
        Set-Content -LiteralPath $path -Value '{"SchemaVersion":1,"CreatedAt":"x","Monitors":{"value":[],"Count":0},"Windows":{"value":[{"ZOrder":0,"Title":"t","Files":{"value":["C:\\a.txt"],"Count":1}}],"Count":1}}'
        $s = Read-Snapshot -Path $path
        @($s.Windows).Count | Should -Be 1
        $s.Windows[0].Title | Should -Be 't'
        @($s.Windows[0].Files) | Should -Be @('C:\a.txt')
    }
    It 'does not save the console that is running this script' {
        $w = New-TestWindow @{ ProcessName = 'powershell'; Title = 'Windows PowerShell'
            CommandLine = 'powershell.exe -File "C:\tools\pc_session_snapshot.ps1" save -RestoreAtNextLogon' }
        Test-WindowIncluded $w @() | Should -BeFalse
    }
}
