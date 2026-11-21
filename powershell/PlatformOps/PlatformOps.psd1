@{
    RootModule        = 'PlatformOps.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '5d1f6c1e-7a0b-4c55-9f6e-2b8f3f1c9a10'
    Author            = 'Nurdaulet Bolat'
    CompanyName       = 'nvimq'
    Copyright         = '(c) 2026 Nurdaulet Bolat. MIT License.'
    Description       = 'Operational helpers for Windows Server / Hyper-V / IIS hosts: health snapshot, Hyper-V inventory, service self-healing, endpoint + TLS checks, IIS log rotation.'
    PowerShellVersion = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')
    FunctionsToExport = @(
        'Get-HostHealth'
        'Get-HyperVInventory'
        'Restart-UnhealthyService'
        'Test-Endpoint'
        'Invoke-IISLogRotation'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags       = @('Windows', 'HyperV', 'IIS', 'Operations', 'SRE')
            LicenseUri = 'https://github.com/nvimq/platform-stack/blob/main/LICENSE'
            ProjectUri = 'https://github.com/nvimq/platform-stack'
        }
    }
}
