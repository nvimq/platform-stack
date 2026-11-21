function Get-HostHealth {
    <#
    .SYNOPSIS
        Returns a single health snapshot object for a Windows host.
    .DESCRIPTION
        Collects CPU load, memory, fixed-disk free space, uptime, pending reboot and
        automatic services that are not running. Each check yields OK/Warning/Critical
        and the overall Status is the worst of them, so the object can be fed straight
        into a monitoring push, a CI gate or Format-Table.
    .EXAMPLE
        Get-HostHealth -ComputerName hv01, hv02 | Where-Object Status -ne 'OK'
    .EXAMPLE
        Get-HostHealth -DiskFreeCriticalPercent 5 | ConvertTo-Json -Depth 4
    #>
    [CmdletBinding()]
    [OutputType('PlatformOps.HostHealth')]
    param(
        [Parameter(ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('CN', 'Name')]
        [string[]] $ComputerName = @($env:COMPUTERNAME),

        [ValidateRange(1, 100)] [int] $CpuWarningPercent = 85,
        [ValidateRange(1, 100)] [int] $MemoryWarningPercent = 90,
        [ValidateRange(1, 100)] [int] $DiskFreeWarningPercent = 15,
        [ValidateRange(1, 100)] [int] $DiskFreeCriticalPercent = 5,

        # Services that are allowed to be stopped even though StartMode is Auto.
        [string[]] $IgnoreService = @('gupdate', 'MapsBroker', 'RemoteRegistry', 'sppsvc', 'edgeupdate', 'TrustedInstaller')
    )

    process {
        foreach ($computer in $ComputerName) {
            $cim = @{ ErrorAction = 'Stop' }
            if ($computer -and $computer -ne $env:COMPUTERNAME -and $computer -ne 'localhost') {
                $cim.ComputerName = $computer
            }

            $issues = [System.Collections.Generic.List[string]]::new()
            $states = [System.Collections.Generic.List[string]]::new()

            try {
                $os = Get-CimInstance @cim -ClassName Win32_OperatingSystem
                $cpu = Get-CimInstance @cim -ClassName Win32_Processor
                $disks = @(Get-CimInstance @cim -ClassName Win32_LogicalDisk -Filter 'DriveType = 3')
                $services = @(Get-CimInstance @cim -ClassName Win32_Service -Filter "StartMode = 'Auto' AND State <> 'Running'")
            }
            catch {
                Write-Error -Message "Cannot query ${computer}: $($_.Exception.Message)" -Category ConnectionError -TargetObject $computer
                [pscustomobject]@{
                    PSTypeName   = 'PlatformOps.HostHealth'
                    ComputerName = $computer
                    Status       = 'Critical'
                    Issues       = @("unreachable: $($_.Exception.Message)")
                    Timestamp    = [datetime]::UtcNow
                }
                continue
            }

            $cpuPercent = [math]::Round((@($cpu) | Measure-Object -Property LoadPercentage -Average).Average, 1)
            if ($cpuPercent -ge $CpuWarningPercent) {
                $issues.Add("cpu ${cpuPercent}% >= ${CpuWarningPercent}%")
                $states.Add('Warning')
            }

            $totalKb = [double]$os.TotalVisibleMemorySize
            $freeKb = [double]$os.FreePhysicalMemory
            $memUsedPercent = if ($totalKb -gt 0) { [math]::Round((1 - $freeKb / $totalKb) * 100, 1) } else { 0 }
            if ($memUsedPercent -ge $MemoryWarningPercent) {
                $issues.Add("memory ${memUsedPercent}% >= ${MemoryWarningPercent}%")
                $states.Add('Warning')
            }

            $diskReport = foreach ($disk in $disks) {
                $freePercent = if ($disk.Size -gt 0) { [math]::Round($disk.FreeSpace / $disk.Size * 100, 1) } else { 0 }
                $diskState = 'OK'
                if ($freePercent -lt $DiskFreeCriticalPercent) { $diskState = 'Critical' }
                elseif ($freePercent -lt $DiskFreeWarningPercent) { $diskState = 'Warning' }
                if ($diskState -ne 'OK') {
                    $issues.Add("disk $($disk.DeviceID) free ${freePercent}%")
                    $states.Add($diskState)
                }
                [pscustomobject]@{
                    Drive       = $disk.DeviceID
                    SizeGB      = [math]::Round($disk.Size / 1GB, 1)
                    FreeGB      = [math]::Round($disk.FreeSpace / 1GB, 1)
                    FreePercent = $freePercent
                    Status      = $diskState
                }
            }

            $stopped = @($services | Where-Object { $IgnoreService -notcontains $_.Name } | Select-Object -ExpandProperty Name)
            if ($stopped.Count -gt 0) {
                $issues.Add("auto services not running: $($stopped -join ', ')")
                $states.Add('Warning')
            }

            $pendingReboot = $false
            if (-not $cim.ContainsKey('ComputerName')) {
                $pendingReboot = Test-PendingReboot
                if ($pendingReboot) {
                    $issues.Add('pending reboot')
                    $states.Add('Warning')
                }
            }

            [pscustomobject]@{
                PSTypeName         = 'PlatformOps.HostHealth'
                ComputerName       = $computer
                Status             = Get-WorstStatus -Status $states
                CpuPercent         = $cpuPercent
                MemoryUsedPercent  = $memUsedPercent
                Disks              = @($diskReport)
                StoppedAutoServices = $stopped
                PendingReboot      = $pendingReboot
                UptimeHours        = [math]::Round(([datetime]::Now - $os.LastBootUpTime).TotalHours, 1)
                OS                 = $os.Caption
                Issues             = $issues.ToArray()
                Timestamp          = [datetime]::UtcNow
            }
        }
    }
}
