BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    function New-CimFixture {
        param([int]$Cpu = 20, [double]$FreeMemKb = 8GB / 1KB, [double]$DiskFreeGb = 50, [string[]]$Stopped = @())
        $script:fixture = @{
            Win32_OperatingSystem = [pscustomobject]@{
                Caption                = 'Microsoft Windows Server 2022 Datacenter'
                TotalVisibleMemorySize = 16GB / 1KB
                FreePhysicalMemory     = $FreeMemKb
                LastBootUpTime         = (Get-Date).AddHours(-48)
            }
            Win32_Processor       = @([pscustomobject]@{ LoadPercentage = $Cpu }, [pscustomobject]@{ LoadPercentage = $Cpu })
            Win32_LogicalDisk     = @([pscustomobject]@{ DeviceID = 'C:'; Size = 100GB; FreeSpace = $DiskFreeGb * 1GB })
            Win32_Service         = @($Stopped | ForEach-Object { [pscustomobject]@{ Name = $_; State = 'Stopped'; StartMode = 'Auto' } })
        }
    }
}

Describe 'Get-HostHealth' {
    BeforeEach {
        New-CimFixture
        Mock -ModuleName PlatformOps Get-CimInstance { $script:fixture[$ClassName] }
        Mock -ModuleName PlatformOps Test-PendingReboot { $false }
    }

    It 'reports OK for a healthy host' {
        $r = Get-HostHealth -ComputerName localhost
        $r.Status | Should -Be 'OK'
        $r.CpuPercent | Should -Be 20
        $r.MemoryUsedPercent | Should -Be 50
        $r.Disks[0].FreePercent | Should -Be 50
        $r.UptimeHours | Should -BeGreaterOrEqual 47.9
        $r.Issues | Should -BeNullOrEmpty
        $r.PSObject.TypeNames | Should -Contain 'PlatformOps.HostHealth'
    }

    It 'is Critical when a disk is below the critical threshold' {
        New-CimFixture -DiskFreeGb 3
        $r = Get-HostHealth -ComputerName localhost
        $r.Status | Should -Be 'Critical'
        $r.Disks[0].Status | Should -Be 'Critical'
        $r.Issues | Should -Contain 'disk C: free 3%'
    }

    It 'is Warning for high CPU and memory' {
        New-CimFixture -Cpu 95 -FreeMemKb (512MB / 1KB)
        $r = Get-HostHealth -ComputerName localhost
        $r.Status | Should -Be 'Warning'
        ($r.Issues -join ';') | Should -Match 'cpu 95%'
        ($r.Issues -join ';') | Should -Match 'memory 96.9%'
    }

    It 'flags stopped automatic services except ignored ones' {
        New-CimFixture -Stopped 'W3SVC', 'gupdate'
        $r = Get-HostHealth -ComputerName localhost
        $r.StoppedAutoServices | Should -Be @('W3SVC')
        $r.Status | Should -Be 'Warning'
    }

    It 'reports pending reboot on the local host' {
        Mock -ModuleName PlatformOps Test-PendingReboot { $true }
        $r = Get-HostHealth -ComputerName localhost
        $r.PendingReboot | Should -BeTrue
        $r.Issues | Should -Contain 'pending reboot'
    }

    It 'passes -ComputerName to CIM for remote hosts and skips the registry check' {
        $null = Get-HostHealth -ComputerName 'hv01'
        Should -Invoke -ModuleName PlatformOps Get-CimInstance -ParameterFilter { $ComputerName -eq 'hv01' } -Times 4 -Exactly
        Should -Invoke -ModuleName PlatformOps Test-PendingReboot -Times 0
    }

    It 'returns a Critical object and writes an error when the host is unreachable' {
        Mock -ModuleName PlatformOps Get-CimInstance { throw 'WinRM cannot complete the operation' }
        $r = Get-HostHealth -ComputerName 'down01' -ErrorAction SilentlyContinue -ErrorVariable err
        $r.Status | Should -Be 'Critical'
        $r.Issues[0] | Should -Match 'unreachable'
        $err | Should -Not -BeNullOrEmpty
    }

    It 'accepts computer names from the pipeline' {
        $r = 'hv01', 'hv02' | Get-HostHealth
        $r.ComputerName | Should -Be @('hv01', 'hv02')
    }
}
