BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
}

Describe 'Restart-UnhealthyService' {
    BeforeEach {
        Mock -ModuleName PlatformOps Start-Sleep { }
        Mock -ModuleName PlatformOps Start-Service { }
        Mock -ModuleName PlatformOps Restart-Service { }
    }

    It 'does nothing for a running service without a health check' {
        Mock -ModuleName PlatformOps Get-Service { [pscustomobject]@{ Name = $Name; Status = 'Running' } }
        $r = Restart-UnhealthyService -Name W3SVC
        $r.Healthy | Should -BeTrue
        $r.Action | Should -Be 'None'
        Should -Invoke -ModuleName PlatformOps Start-Service -Times 0
        Should -Invoke -ModuleName PlatformOps Restart-Service -Times 0
    }

    It 'starts a stopped service and reports Restarted' {
        $script:calls = 0
        Mock -ModuleName PlatformOps Get-Service {
            $script:calls++
            [pscustomobject]@{ Name = $Name; Status = $(if ($script:calls -eq 1) { 'Stopped' } else { 'Running' }) }
        }
        $r = Restart-UnhealthyService -Name W3SVC -Confirm:$false
        $r.InitialStatus | Should -Be 'Stopped'
        $r.Action | Should -Be 'Restarted'
        $r.Attempts | Should -Be 1
        $r.FinalStatus | Should -Be 'Running'
        Should -Invoke -ModuleName PlatformOps Start-Service -Times 1 -Exactly
    }

    It 'restarts a running service whose health check fails, then succeeds on retry' {
        Mock -ModuleName PlatformOps Get-Service { [pscustomobject]@{ Name = $Name; Status = 'Running' } }
        $script:probe = 0
        # 1st probe: initial check fails; 2nd: after attempt 1 fails; 3rd: after attempt 2 passes.
        $check = { $script:probe++; $script:probe -ge 3 }
        $r = Restart-UnhealthyService -Name MyApi -HealthCheck $check -RetryDelaySeconds 2 -Confirm:$false
        $r.Action | Should -Be 'Restarted'
        $r.Attempts | Should -Be 2
        Should -Invoke -ModuleName PlatformOps Restart-Service -Times 2 -Exactly
        Should -Invoke -ModuleName PlatformOps Start-Sleep -ParameterFilter { $Seconds -eq 2 } -Times 1 -Exactly
    }

    It 'gives up after MaxAttempts and writes an error' {
        Mock -ModuleName PlatformOps Get-Service { [pscustomobject]@{ Name = $Name; Status = 'Stopped' } }
        Mock -ModuleName PlatformOps Start-Service { throw 'The service did not respond' }
        $r = Restart-UnhealthyService -Name Broken -MaxAttempts 3 -RetryDelaySeconds 1 -Confirm:$false -ErrorAction SilentlyContinue -ErrorVariable err
        $r.Action | Should -Be 'Failed'
        $r.Attempts | Should -Be 3
        $r.Error | Should -Match 'attempt 3: The service did not respond'
        $err | Should -Not -BeNullOrEmpty
        Should -Invoke -ModuleName PlatformOps Start-Service -Times 3 -Exactly
        Should -Invoke -ModuleName PlatformOps Start-Sleep -ParameterFilter { $Seconds -eq 1 } -Times 2 -Exactly
    }

    It 'honors -WhatIf and changes nothing' {
        Mock -ModuleName PlatformOps Get-Service { [pscustomobject]@{ Name = $Name; Status = 'Stopped' } }
        $r = Restart-UnhealthyService -Name W3SVC -WhatIf
        $r.Action | Should -Be 'WhatIf'
        Should -Invoke -ModuleName PlatformOps Start-Service -Times 0
    }

    It 'treats a throwing health check as unhealthy' {
        Mock -ModuleName PlatformOps Get-Service { [pscustomobject]@{ Name = $Name; Status = 'Running' } }
        $r = Restart-UnhealthyService -Name MyApi -HealthCheck { throw 'connection refused' } -WhatIf
        $r.Healthy | Should -BeFalse
        $r.Action | Should -Be 'WhatIf'
    }

    It 'reports NotFound for a missing service' {
        Mock -ModuleName PlatformOps Get-Service { throw "Cannot find any service with service name '$Name'." }
        $r = Restart-UnhealthyService -Name nope -WarningAction SilentlyContinue
        $r.Action | Should -Be 'NotFound'
    }

    It 'processes pipeline input' {
        Mock -ModuleName PlatformOps Get-Service { [pscustomobject]@{ Name = $Name; Status = 'Running' } }
        $r = 'A', 'B' | Restart-UnhealthyService
        $r.Name | Should -Be @('A', 'B')
    }
}
