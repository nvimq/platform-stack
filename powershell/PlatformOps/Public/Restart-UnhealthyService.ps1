function Restart-UnhealthyService {
    <#
    .SYNOPSIS
        Restarts Windows services that are stopped or fail a health probe, with retries.
    .DESCRIPTION
        For each service: if it is not Running, or the optional -HealthCheck script block
        returns $false/throws, the service is (re)started and polled until Running.
        Up to -MaxAttempts restarts are made with -RetryDelaySeconds between them.
        Honors -WhatIf/-Confirm, so it is safe to dry-run from a scheduled task or CI job.
        Run it on the target host (e.g. through Invoke-Command / WinRM).
    .EXAMPLE
        Restart-UnhealthyService -Name W3SVC, WAS -WhatIf
    .EXAMPLE
        Restart-UnhealthyService -Name MyApi -HealthCheck { (Test-Endpoint -Uri http://localhost:5000/healthz).Status -eq 'OK' }
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType('PlatformOps.ServiceRemediation')]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('ServiceName')]
        [string[]] $Name,

        [scriptblock] $HealthCheck,

        [ValidateRange(1, 10)] [int] $MaxAttempts = 3,
        [ValidateRange(0, 600)] [int] $RetryDelaySeconds = 5,
        [ValidateRange(1, 600)] [int] $StartTimeoutSeconds = 30
    )

    process {
        foreach ($serviceName in $Name) {
            $result = [ordered]@{
                PSTypeName    = 'PlatformOps.ServiceRemediation'
                Name          = $serviceName
                InitialStatus = $null
                Healthy       = $false
                Action        = 'None'
                Attempts      = 0
                FinalStatus   = $null
                Error         = $null
            }

            try {
                $service = Get-Service -Name $serviceName -ErrorAction Stop
            }
            catch {
                $result.Action = 'NotFound'
                $result.Error = $_.Exception.Message
                Write-Warning "Service '$serviceName' not found"
                [pscustomobject]$result
                continue
            }

            $result.InitialStatus = [string]$service.Status
            $healthy = Test-ServiceHealthy -Service $service -HealthCheck $HealthCheck
            if ($healthy) {
                $result.Healthy = $true
                $result.FinalStatus = [string]$service.Status
                [pscustomobject]$result
                continue
            }

            if (-not $PSCmdlet.ShouldProcess($serviceName, 'Restart unhealthy service')) {
                $result.Action = 'WhatIf'
                $result.FinalStatus = [string]$service.Status
                [pscustomobject]$result
                continue
            }

            $result.Action = 'Failed'
            for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
                $result.Attempts = $attempt
                try {
                    if ([string]$service.Status -eq 'Running') {
                        Restart-Service -Name $serviceName -Force -ErrorAction Stop
                    }
                    else {
                        Start-Service -Name $serviceName -ErrorAction Stop
                    }
                    $deadline = [datetime]::UtcNow.AddSeconds($StartTimeoutSeconds)
                    do {
                        $service = Get-Service -Name $serviceName -ErrorAction Stop
                        if ([string]$service.Status -eq 'Running') { break }
                        Start-Sleep -Seconds 1
                    } while ([datetime]::UtcNow -lt $deadline)

                    if (Test-ServiceHealthy -Service $service -HealthCheck $HealthCheck) {
                        $result.Action = 'Restarted'
                        $result.Healthy = $true
                        $result.Error = $null
                        break
                    }
                    $result.Error = "attempt ${attempt}: service status '$($service.Status)' or health check failed"
                }
                catch {
                    $result.Error = "attempt ${attempt}: $($_.Exception.Message)"
                }
                Write-Verbose $result.Error
                if ($attempt -lt $MaxAttempts -and $RetryDelaySeconds -gt 0) {
                    Start-Sleep -Seconds $RetryDelaySeconds
                }
            }

            $result.FinalStatus = [string]$service.Status
            if ($result.Action -eq 'Failed') {
                Write-Error -Message "Service '$serviceName' still unhealthy after $MaxAttempts attempt(s): $($result.Error)" -TargetObject $serviceName
            }
            [pscustomobject]$result
        }
    }
}

function Test-ServiceHealthy {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] $Service,
        [scriptblock] $HealthCheck
    )
    if ([string]$Service.Status -ne 'Running') { return $false }
    if (-not $HealthCheck) { return $true }
    try {
        return [bool](& $HealthCheck)
    }
    catch {
        Write-Verbose "Health check for $($Service.Name) threw: $($_.Exception.Message)"
        return $false
    }
}
