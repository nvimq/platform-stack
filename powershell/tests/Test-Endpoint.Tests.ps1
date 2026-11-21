BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    function New-FakeCert([int]$DaysLeft) {
        [pscustomobject]@{ Subject = 'CN=app.example.com'; NotAfter = [datetime]::UtcNow.AddDays($DaysLeft).AddHours(1) }
    }
}

Describe 'Test-Endpoint' {
    Context 'HTTP' {
        It 'is OK on the expected status code' {
            Mock -ModuleName PlatformOps Invoke-WebRequest { [pscustomobject]@{ StatusCode = 200 } }
            $r = Test-Endpoint -Uri 'http://app.local/healthz'
            $r.Status | Should -Be 'OK'
            $r.Reachable | Should -BeTrue
            $r.StatusCode | Should -Be 200
            $r.LatencyMs | Should -BeGreaterOrEqual 0
        }

        It 'is Critical on an unexpected status delivered as an exception' {
            Mock -ModuleName PlatformOps Invoke-WebRequest {
                $ex = [System.Exception]::new('Response status code does not indicate success: 503')
                $ex | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = 503 })
                throw $ex
            }
            $r = Test-Endpoint -Uri 'http://app.local/healthz'
            $r.Status | Should -Be 'Critical'
            $r.Reachable | Should -BeTrue
            $r.StatusCode | Should -Be 503
            $r.Error | Should -Match 'unexpected status 503'
        }

        It 'accepts custom expected codes' {
            Mock -ModuleName PlatformOps Invoke-WebRequest { [pscustomobject]@{ StatusCode = 401 } }
            (Test-Endpoint -Uri 'http://app.local/api' -ExpectedStatusCode 200, 401).Status | Should -Be 'OK'
        }

        It 'is Critical and unreachable on connection errors' {
            Mock -ModuleName PlatformOps Invoke-WebRequest { throw [System.Net.Http.HttpRequestException]::new('Connection refused') }
            $r = Test-Endpoint -Uri 'http://app.local/'
            $r.Reachable | Should -BeFalse
            $r.Status | Should -Be 'Critical'
            $r.Error | Should -Match 'Connection refused'
        }
    }

    Context 'HTTPS certificate' {
        BeforeEach {
            Mock -ModuleName PlatformOps Invoke-WebRequest { [pscustomobject]@{ StatusCode = 200 } }
        }

        It 'reports days left and stays OK above the warning window' {
            Mock -ModuleName PlatformOps Get-TlsCertificate { New-FakeCert 90 }
            $r = Test-Endpoint -Uri 'https://app.example.com/'
            $r.CertificateDaysLeft | Should -Be 90
            $r.CertificateSubject | Should -Be 'CN=app.example.com'
            $r.Status | Should -Be 'OK'
            Should -Invoke -ModuleName PlatformOps Get-TlsCertificate -ParameterFilter { $HostName -eq 'app.example.com' -and $Port -eq 443 }
        }

        It 'is Warning inside the warning window' {
            Mock -ModuleName PlatformOps Get-TlsCertificate { New-FakeCert 14 }
            (Test-Endpoint -Uri 'https://app.example.com/').Status | Should -Be 'Warning'
        }

        It 'is Critical inside the critical window or when expired' {
            Mock -ModuleName PlatformOps Get-TlsCertificate { New-FakeCert 3 }
            (Test-Endpoint -Uri 'https://app.example.com/').Status | Should -Be 'Critical'
            Mock -ModuleName PlatformOps Get-TlsCertificate { New-FakeCert -5 }
            (Test-Endpoint -Uri 'https://app.example.com/').CertificateDaysLeft | Should -BeLessThan 0
        }

        It 'uses a custom port from the URI' {
            Mock -ModuleName PlatformOps Get-TlsCertificate { New-FakeCert 90 }
            $null = Test-Endpoint -Uri 'https://winrm.example.com:5986/wsman'
            Should -Invoke -ModuleName PlatformOps Get-TlsCertificate -ParameterFilter { $Port -eq 5986 }
        }

        It 'skips the certificate read with -SkipCertificateCheck' {
            Mock -ModuleName PlatformOps Get-TlsCertificate { New-FakeCert 1 }
            (Test-Endpoint -Uri 'https://app.example.com/' -SkipCertificateCheck).Status | Should -Be 'OK'
            Should -Invoke -ModuleName PlatformOps Get-TlsCertificate -Times 0
        }

        It 'is Critical when the TLS handshake fails' {
            Mock -ModuleName PlatformOps Get-TlsCertificate { throw 'handshake failed' }
            $r = Test-Endpoint -Uri 'https://app.example.com/'
            $r.Status | Should -Be 'Critical'
            $r.Error | Should -Match 'tls: handshake failed'
        }
    }

    Context 'TCP and validation' {
        It 'connects to a real local listener' {
            $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
            $listener.Start()
            try {
                $port = $listener.LocalEndpoint.Port
                $r = Test-Endpoint -Uri "tcp://127.0.0.1:$port"
                $r.Reachable | Should -BeTrue
                $r.Status | Should -Be 'OK'
            }
            finally { $listener.Stop() }
        }

        It 'is Critical for a closed port' {
            $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
            $listener.Start(); $port = $listener.LocalEndpoint.Port; $listener.Stop()
            $r = Test-Endpoint -Uri "tcp://127.0.0.1:$port" -TimeoutSec 2
            $r.Reachable | Should -BeFalse
            $r.Status | Should -Be 'Critical'
        }

        It 'rejects unsupported schemes' {
            $r = Test-Endpoint -Uri 'ftp://files.local/'
            $r.Status | Should -Be 'Critical'
            $r.Error | Should -Match 'unsupported scheme'
        }

        It 'handles several URIs from the pipeline' {
            Mock -ModuleName PlatformOps Invoke-WebRequest { [pscustomobject]@{ StatusCode = 200 } }
            $r = 'http://a.local/', 'http://b.local/' | Test-Endpoint
            $r.Count | Should -Be 2
        }
    }
}
