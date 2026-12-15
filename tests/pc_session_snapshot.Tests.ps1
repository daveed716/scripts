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
