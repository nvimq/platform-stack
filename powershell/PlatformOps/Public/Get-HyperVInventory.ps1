function Get-HyperVInventory {
    <#
    .SYNOPSIS
        Flat inventory of Hyper-V VMs: state, resources, disks, checkpoints and network.
    .DESCRIPTION
        Wraps the Hyper-V module (Get-VM, Get-VMHardDiskDrive, Get-VHD, Get-VMSnapshot,
        Get-VMNetworkAdapter) and emits one object per VM. Useful for capacity reviews
        ("which VMs have forgotten checkpoints?") and as a source for a CMDB export.
    .EXAMPLE
        Get-HyperVInventory -ComputerName hv01 | Where-Object CheckpointCount -gt 0
    .EXAMPLE
        Get-HyperVInventory -IncludeDisks | Export-Csv vms.csv -NoTypeInformation
    #>
    [CmdletBinding()]
    [OutputType('PlatformOps.HyperVVm')]
    param(
        [Parameter(ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [string[]] $ComputerName = @($env:COMPUTERNAME),

        [SupportsWildcards()]
        [string] $VMName = '*',

        # Resolve every VHD with Get-VHD (file size vs max size). Slower on hosts with many VMs.
        [switch] $IncludeDisks
    )

    process {
        foreach ($computer in $ComputerName) {
            try {
                $vms = @(Get-VM -ComputerName $computer -Name $VMName -ErrorAction Stop)
            }
            catch {
                Write-Error -Message "Get-VM failed on ${computer}: $($_.Exception.Message)" -TargetObject $computer
                continue
            }

            foreach ($vm in $vms) {
                $checkpoints = @(Get-VMSnapshot -VM $vm -ErrorAction SilentlyContinue)
                $adapters = @(Get-VMNetworkAdapter -VM $vm -ErrorAction SilentlyContinue)

                $disks = @()
                if ($IncludeDisks) {
                    $disks = @(Get-VMHardDiskDrive -VM $vm -ErrorAction SilentlyContinue | ForEach-Object {
                            $vhd = Get-VHD -ComputerName $computer -Path $_.Path -ErrorAction SilentlyContinue
                            [pscustomobject]@{
                                Path       = $_.Path
                                VhdType    = if ($vhd) { [string]$vhd.VhdType } else { $null }
                                FileSizeGB = if ($vhd) { [math]::Round($vhd.FileSize / 1GB, 1) } else { $null }
                                MaxSizeGB  = if ($vhd) { [math]::Round($vhd.Size / 1GB, 1) } else { $null }
                            }
                        })
                }

                [pscustomobject]@{
                    PSTypeName       = 'PlatformOps.HyperVVm'
                    ComputerName     = $computer
                    Name             = $vm.Name
                    State            = [string]$vm.State
                    Generation       = $vm.Generation
                    ConfigVersion    = $vm.Version
                    ProcessorCount   = $vm.ProcessorCount
                    CpuUsagePercent  = $vm.CPUUsage
                    MemoryAssignedMB = [math]::Round($vm.MemoryAssigned / 1MB)
                    DynamicMemory    = [bool]$vm.DynamicMemoryEnabled
                    UptimeHours      = [math]::Round(([timespan]$vm.Uptime).TotalHours, 1)
                    CheckpointCount  = $checkpoints.Count
                    OldestCheckpoint = ($checkpoints | Sort-Object CreationTime | Select-Object -First 1 -ExpandProperty CreationTime)
                    Switches         = @($adapters | Select-Object -ExpandProperty SwitchName -Unique)
                    IPAddresses      = @($adapters | ForEach-Object { $_.IPAddresses } | Where-Object { $_ })
                    Disks            = $disks
                }
            }
        }
    }
}
