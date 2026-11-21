BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    # Real files in Pester's TestDrive: this function only uses cross-platform cmdlets,
    # so it is exercised end-to-end (no mocks) on Linux/macOS as well.
    function New-LogFile([string]$Name, [int]$AgeDays, [int]$Lines = 200) {
        $path = Join-Path $script:logRoot $Name
        $null = New-Item -ItemType Directory -Path (Split-Path $path) -Force
        $content = 1..$Lines | ForEach-Object { "2026-11-01 10:00:00 10.0.0.1 GET /api/orders - 443 - 10.0.0.2 Mozilla/5.0 200 0 0 $_" }
        Set-Content -Path $path -Value $content
        (Get-Item $path).LastWriteTime = (Get-Date).AddDays(-$AgeDays)
        Get-Item $path
    }
}

Describe 'Invoke-IISLogRotation' {
    BeforeEach {
        $script:logRoot = Join-Path $TestDrive ([guid]::NewGuid())
        $null = New-Item -ItemType Directory -Path $script:logRoot
    }

    It 'compresses logs older than the threshold and keeps recent ones' {
        $null = New-LogFile 'W3SVC1/u_ex261101.log' 20
        $null = New-LogFile 'W3SVC1/u_ex261120.log' 1
        $r = Invoke-IISLogRotation -LogPath $script:logRoot -CompressAfterDays 7 -DeleteAfterDays 30
        $r.Compressed | Should -Be 1
        $r.Deleted | Should -Be 0
        $r.BytesReclaimed | Should -BeGreaterThan 0
        Join-Path $script:logRoot 'W3SVC1/u_ex261101.zip' | Should -Exist
        Join-Path $script:logRoot 'W3SVC1/u_ex261101.log' | Should -Not -Exist
        Join-Path $script:logRoot 'W3SVC1/u_ex261120.log' | Should -Exist
    }

    It 'keeps the original timestamp on the archive so retention is counted from the log date' {
        $log = New-LogFile 'W3SVC1/u_ex261001.log' 20
        $null = Invoke-IISLogRotation -LogPath $script:logRoot -CompressAfterDays 7 -DeleteAfterDays 30
        (Get-Item (Join-Path $script:logRoot 'W3SVC1/u_ex261001.zip')).LastWriteTime.Date | Should -Be $log.LastWriteTime.Date
    }

    It 'compresses and then deletes logs past retention in one run' {
        $null = New-LogFile 'W3SVC2/u_ex260801.log' 100
        $r = Invoke-IISLogRotation -LogPath $script:logRoot -CompressAfterDays 7 -DeleteAfterDays 30
        $r.Compressed | Should -Be 1
        $r.Deleted | Should -Be 1
        Get-ChildItem $script:logRoot -Recurse -File | Should -BeNullOrEmpty
    }

    It 'changes nothing with -WhatIf' {
        $null = New-LogFile 'W3SVC1/u_ex261101.log' 20
        $r = Invoke-IISLogRotation -LogPath $script:logRoot -WhatIf
        $r.Compressed | Should -Be 0
        Join-Path $script:logRoot 'W3SVC1/u_ex261101.log' | Should -Exist
    }

    It 'rejects retention shorter than the compression threshold' {
        { Invoke-IISLogRotation -LogPath $script:logRoot -CompressAfterDays 10 -DeleteAfterDays 5 } | Should -Throw '*must be >=*'
    }

    It 'fails fast on a missing path' {
        { Invoke-IISLogRotation -LogPath (Join-Path $TestDrive 'missing') } | Should -Throw '*does not exist*'
    }
}
