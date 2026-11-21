BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $script:manifestPath = Join-Path $PSScriptRoot '..' 'PlatformOps' 'PlatformOps.psd1'
}

Describe 'PlatformOps module' {
    It 'has a valid manifest' {
        { Test-ModuleManifest -Path $script:manifestPath -ErrorAction Stop } | Should -Not -Throw
    }

    It 'exports exactly the public functions' {
        $exported = (Get-Module PlatformOps).ExportedFunctions.Keys | Sort-Object
        $exported | Should -Be @('Get-HostHealth', 'Get-HyperVInventory', 'Invoke-IISLogRotation', 'Restart-UnhealthyService', 'Test-Endpoint')
    }

    It 'has comment-based help with examples for <_>' -ForEach @('Get-HostHealth', 'Get-HyperVInventory', 'Invoke-IISLogRotation', 'Restart-UnhealthyService', 'Test-Endpoint') {
        $help = Get-Help -Name $_ -Full
        $help.Synopsis | Should -Not -BeNullOrEmpty
        @($help.Examples.Example).Count | Should -BeGreaterThan 0
    }

    It 'supports -WhatIf on state-changing commands: <_>' -ForEach @('Restart-UnhealthyService', 'Invoke-IISLogRotation') {
        (Get-Command $_).Parameters.Keys | Should -Contain 'WhatIf'
    }
}
