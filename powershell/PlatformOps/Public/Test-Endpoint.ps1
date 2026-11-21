function Test-Endpoint {
    <#
    .SYNOPSIS
        Probes an HTTP(S) or TCP endpoint and reports status code, latency and TLS days left.
    .DESCRIPTION
        http(s)://  -> HTTP GET, compares the status code with -ExpectedStatusCode.
        https://    -> additionally reads the server certificate and computes days to expiry.
        tcp://h:p   -> plain TCP connect (databases, RabbitMQ, WinRM 5986, ...).
        Status is OK / Warning (cert expires within -TlsWarningDays) / Critical
        (unreachable, wrong status code, cert within -TlsCriticalDays or expired).
    .EXAMPLE
        Test-Endpoint -Uri https://grafana.example.com/api/health
    .EXAMPLE
        'tcp://db01:5432', 'tcp://mq01:5672' | Test-Endpoint | Format-Table
    #>
    [CmdletBinding()]
    [OutputType('PlatformOps.EndpointCheck')]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('Url')]
        [uri[]] $Uri,

        [ValidateRange(1, 300)] [int] $TimeoutSec = 10,
        [int[]] $ExpectedStatusCode = @(200),
        [ValidateRange(1, 365)] [int] $TlsWarningDays = 21,
        [ValidateRange(0, 365)] [int] $TlsCriticalDays = 7,

        # Skip the TLS certificate read (e.g. when only HTTP status matters).
        [switch] $SkipCertificateCheck
    )

    process {
        foreach ($target in $Uri) {
            $result = [ordered]@{
                PSTypeName          = 'PlatformOps.EndpointCheck'
                Uri                 = $target.OriginalString
                Reachable           = $false
                StatusCode          = $null
                LatencyMs           = $null
                CertificateSubject  = $null
                CertificateExpires  = $null
                CertificateDaysLeft = $null
                Status              = 'Critical'
                Error               = $null
            }
            $states = [System.Collections.Generic.List[string]]::new()
            $sw = [System.Diagnostics.Stopwatch]::StartNew()

            switch ($target.Scheme) {
                'tcp' {
                    $client = [System.Net.Sockets.TcpClient]::new()
                    try {
                        $ok = $client.ConnectAsync($target.Host, $target.Port).Wait([TimeSpan]::FromSeconds($TimeoutSec))
                        $result.Reachable = [bool]$ok
                        if (-not $ok) { $result.Error = "TCP connect timed out after ${TimeoutSec}s" }
                    }
                    catch {
                        $result.Error = $_.Exception.GetBaseException().Message
                    }
                    finally {
                        $client.Dispose()
                    }
                    $states.Add($(if ($result.Reachable) { 'OK' } else { 'Critical' }))
                }
                { $_ -in 'http', 'https' } {
                    $code = $null
                    try {
                        $response = Invoke-WebRequest -Uri $target -Method Get -TimeoutSec $TimeoutSec -UseBasicParsing -MaximumRedirection 0 -ErrorAction Stop
                        $code = [int]$response.StatusCode
                    }
                    catch {
                        # Non-2xx responses arrive as exceptions in both Windows PowerShell 5.1 and PowerShell 7.
                        $resp = $_.Exception.PSObject.Properties['Response']
                        if ($resp -and $resp.Value -and $resp.Value.PSObject.Properties['StatusCode']) {
                            $code = [int]$resp.Value.StatusCode
                        }
                        else {
                            $result.Error = $_.Exception.GetBaseException().Message
                        }
                    }
                    if ($null -ne $code) {
                        $result.Reachable = $true
                        $result.StatusCode = $code
                        if ($ExpectedStatusCode -contains $code) { $states.Add('OK') }
                        else {
                            $states.Add('Critical')
                            $result.Error = "unexpected status $code (expected $($ExpectedStatusCode -join '/'))"
                        }
                    }
                    else {
                        $states.Add('Critical')
                    }

                    if ($target.Scheme -eq 'https' -and -not $SkipCertificateCheck) {
                        try {
                            $cert = Get-TlsCertificate -HostName $target.Host -Port $target.Port -TimeoutSec $TimeoutSec
                            $daysLeft = [math]::Floor(($cert.NotAfter.ToUniversalTime() - [datetime]::UtcNow).TotalDays)
                            $result.CertificateSubject = $cert.Subject
                            $result.CertificateExpires = $cert.NotAfter.ToUniversalTime()
                            $result.CertificateDaysLeft = $daysLeft
                            if ($daysLeft -le $TlsCriticalDays) { $states.Add('Critical') }
                            elseif ($daysLeft -le $TlsWarningDays) { $states.Add('Warning') }
                        }
                        catch {
                            $states.Add('Critical')
                            $result.Error = (@($result.Error, "tls: $($_.Exception.GetBaseException().Message)") | Where-Object { $_ }) -join '; '
                        }
                    }
                }
                default {
                    $result.Error = "unsupported scheme '$($target.Scheme)' (use http, https or tcp)"
                    $states.Add('Critical')
                }
            }

            $sw.Stop()
            $result.LatencyMs = [math]::Round($sw.Elapsed.TotalMilliseconds)
            $result.Status = Get-WorstStatus -Status $states
            [pscustomobject]$result
        }
    }
}
