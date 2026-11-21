# Shared setup for Pester tests. Dot-sourced from each *.Tests.ps1 BeforeAll block.
#
# The module targets Windows (CIM, services, Hyper-V). On Linux/macOS those
# commands do not exist and Pester can only Mock commands that resolve, so we
# define global stubs (with the parameters the module uses) for any that are
# missing. Every test Mocks them with -ModuleName PlatformOps, so the stub
# bodies never run.
$stubs = @{
    'Get-CimInstance'      = { param($ClassName, $Filter, $ComputerName) throw 'stub' }
    'Get-Service'          = { param($Name) throw 'stub' }
    'Start-Service'        = { param($Name) throw 'stub' }
    'Restart-Service'      = { param($Name, [switch]$Force) throw 'stub' }
    'Get-VM'               = { param($ComputerName, $Name) throw 'stub' }
    'Get-VMSnapshot'       = { param($VM) throw 'stub' }
    'Get-VMNetworkAdapter' = { param($VM) throw 'stub' }
    'Get-VMHardDiskDrive'  = { param($VM) throw 'stub' }
    'Get-VHD'              = { param($ComputerName, $Path) throw 'stub' }
}
foreach ($name in $stubs.Keys) {
    if (-not (Get-Command -Name $name -ErrorAction SilentlyContinue)) {
        # Wrap as an advanced function so -ErrorAction etc. bind like on Windows.
        $body = "[CmdletBinding()] $($stubs[$name].ToString().Trim())"
        Set-Item -Path "Function:\global:$name" -Value ([scriptblock]::Create($body))
    }
}

$modulePath = Join-Path $PSScriptRoot '..' 'PlatformOps' 'PlatformOps.psd1'
Import-Module $modulePath -Force
