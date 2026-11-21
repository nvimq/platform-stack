function Get-WorstStatus {
    <#
    .SYNOPSIS
        Folds a list of OK/Warning/Critical values into the most severe one.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowEmptyCollection()]
        [string[]] $Status = @()
    )
    if ($Status -contains 'Critical') { return 'Critical' }
    if ($Status -contains 'Warning') { return 'Warning' }
    return 'OK'
}

function Test-PendingReboot {
    <#
    .SYNOPSIS
        Returns $true when Windows reports a pending reboot (CBS, Windows Update or file rename operations).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
    )
    foreach ($key in $keys) {
        if (Test-Path -Path $key) { return $true }
    }
    $sessionManager = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name 'PendingFileRenameOperations' -ErrorAction SilentlyContinue
    return [bool]($sessionManager -and $sessionManager.PendingFileRenameOperations)
}

function Get-TlsCertificate {
    <#
    .SYNOPSIS
        Opens a TLS connection and returns the leaf certificate presented by the server.
    .NOTES
        Validation errors are ignored on purpose: the goal is to read expiry even
        from a broken/self-signed chain so that monitoring can report it.
    #>
    [CmdletBinding()]
    [OutputType([System.Security.Cryptography.X509Certificates.X509Certificate2])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'RemoteCertificateValidationCallback signature requires 4 parameters')]
    param(
        [Parameter(Mandatory)] [string] $HostName,
        [Parameter()] [int] $Port = 443,
        [Parameter()] [int] $TimeoutSec = 10
    )
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $connect = $client.ConnectAsync($HostName, $Port)
        if (-not $connect.Wait([TimeSpan]::FromSeconds($TimeoutSec))) {
            throw "TCP connect to ${HostName}:${Port} timed out after ${TimeoutSec}s"
        }
        $callback = [System.Net.Security.RemoteCertificateValidationCallback] { param($s, $c, $ch, $e) $true }
        $ssl = [System.Net.Security.SslStream]::new($client.GetStream(), $false, $callback)
        try {
            $ssl.AuthenticateAsClient($HostName)
            return [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($ssl.RemoteCertificate)
        }
        finally {
            $ssl.Dispose()
        }
    }
    finally {
        $client.Dispose()
    }
}
