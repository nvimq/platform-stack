BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
}

Describe 'Get-HyperVInventory' {
    BeforeEach {
        Mock -ModuleName PlatformOps Get-VM {
            @(
                [pscustomobject]@{ Name = 'web01'; State = 'Running'; Generation = 2; Version = '10.0'; ProcessorCount = 4; CPUUsage = 12; MemoryAssigned = 4GB; DynamicMemoryEnabled = $true; Uptime = [timespan]::FromHours(30) }
                [pscustomobject]@{ Name = 'sql01'; State = 'Off'; Generation = 2; Version = '10.0'; ProcessorCount = 8; CPUUsage = 0; MemoryAssigned = 0; DynamicMemoryEnabled = $false; Uptime = [timespan]::Zero }
            ) | Where-Object Name -Like $Name
        }
        Mock -ModuleName PlatformOps Get-VMSnapshot {
            if ($VM.Name -eq 'sql01') {
                [pscustomobject]@{ Name = 'before-patch'; CreationTime = [datetime]'2026-10-01' }
                [pscustomobject]@{ Name = 'before-upgrade'; CreationTime = [datetime]'2026-09-01' }
            }
        }
        Mock -ModuleName PlatformOps Get-VMNetworkAdapter {
            [pscustomobject]@{ SwitchName = 'External'; IPAddresses = @('10.0.0.11', 'fe80::1') }
        }
        Mock -ModuleName PlatformOps Get-VMHardDiskDrive { [pscustomobject]@{ Path = "D:\VMs\$($VM.Name).vhdx" } }
        Mock -ModuleName PlatformOps Get-VHD { [pscustomobject]@{ VhdType = 'Dynamic'; FileSize = 20GB; Size = 127GB } }
    }

    It 'returns one object per VM with resources' {
        $r = Get-HyperVInventory -ComputerName hv01
        $r.Count | Should -Be 2
        $web = $r | Where-Object Name -EQ 'web01'
        $web.State | Should -Be 'Running'
        $web.MemoryAssignedMB | Should -Be 4096
        $web.UptimeHours | Should -Be 30
        $web.Switches | Should -Be @('External')
        $web.IPAddresses | Should -Contain '10.0.0.11'
    }

    It 'counts checkpoints and reports the oldest one' {
        $sql = Get-HyperVInventory -ComputerName hv01 -VMName 'sql*'
        $sql.CheckpointCount | Should -Be 2
        $sql.OldestCheckpoint | Should -Be ([datetime]'2026-09-01')
    }

    It 'does not call Get-VHD unless -IncludeDisks is set' {
        $null = Get-HyperVInventory -ComputerName hv01
        Should -Invoke -ModuleName PlatformOps Get-VHD -Times 0
    }

    It 'resolves VHD sizes with -IncludeDisks' {
        $web = Get-HyperVInventory -ComputerName hv01 -VMName web01 -IncludeDisks
        $web.Disks[0].Path | Should -Be 'D:\VMs\web01.vhdx'
        $web.Disks[0].FileSizeGB | Should -Be 20
        $web.Disks[0].MaxSizeGB | Should -Be 127
    }

    It 'writes a non-terminating error and continues when a host fails' {
        Mock -ModuleName PlatformOps Get-VM { throw 'Hyper-V service not running' } -ParameterFilter { $ComputerName -eq 'bad' }
        $r = Get-HyperVInventory -ComputerName bad, hv01 -ErrorAction SilentlyContinue -ErrorVariable err
        $r.Count | Should -Be 2
        ($err | ForEach-Object { $_.ToString() }) -join '; ' | Should -Match 'Get-VM failed on bad'
    }
}
