#Requires -Version 5.1
<#
.SYNOPSIS
    Rolling deploy of a zipped web app to one or more IIS hosts over WinRM/HTTPS.
.DESCRIPTION
    For each host, sequentially:
      1. open a PowerShell remoting session (HTTPS 5986, certificate validated);
      2. copy the zip and verify its SHA256 on the target;
      3. unpack into D:\Sites\<site>\releases\<version> (old releases stay);
      4. point the IIS site at the new folder and recycle its app pool;
      5. probe the health URL on the host; on failure switch back to the
         previous folder and stop the rollout (remaining hosts untouched).
    Statically validated (PSScriptAnalyzer) only - no IIS host in the lab.
.EXAMPLE
    ./Deploy-IisApp.ps1 -ComputerName web01,web02 -PackagePath app-1.2.3.zip -ExpectedSha256 <hash> `
        -SiteName legacy-billing -Version 1.2.3 -HealthUrl http://localhost/health -Credential (Get-Credential)
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Parameters are consumed via $using: inside Invoke-Command')]
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string[]] $ComputerName,
    [Parameter(Mandatory)] [ValidateScript({ Test-Path $_ -PathType Leaf })] [string] $PackagePath,
    [Parameter(Mandatory)] [ValidatePattern('^[0-9a-fA-F]{64}$')] [string] $ExpectedSha256,
    [Parameter(Mandatory)] [string] $SiteName,
    [Parameter(Mandatory)] [ValidatePattern('^[0-9A-Za-z._-]+$')] [string] $Version,
    [Parameter(Mandatory)] [string] $HealthUrl,
    [Parameter(Mandatory)] [pscredential] $Credential,
    [string] $SitesRoot = 'D:\Sites',
    [int] $HealthRetries = 10,
    [int] $HealthDelaySeconds = 6
)
$ErrorActionPreference = 'Stop'

$localHash = (Get-FileHash -Path $PackagePath -Algorithm SHA256).Hash
if ($localHash -ne $ExpectedSha256.ToUpperInvariant()) {
    throw "Package hash $localHash does not match the build artifact hash $ExpectedSha256"
}

foreach ($computer in $ComputerName) {
    if (-not $PSCmdlet.ShouldProcess($computer, "Deploy $SiteName $Version")) { continue }
    Write-Output "==> $computer"
    $session = New-PSSession -ComputerName $computer -UseSSL -Port 5986 -Credential $Credential
    try {
        $remoteZip = "C:\Windows\Temp\$SiteName-$Version.zip"
        Copy-Item -Path $PackagePath -Destination $remoteZip -ToSession $session -Force

        # $using: copies local values into the remote runspace (serialized).
        $result = Invoke-Command -Session $session -ScriptBlock {
            $ErrorActionPreference = 'Stop'
            Import-Module WebAdministration
            $Site = $using:SiteName
            $Url = $using:HealthUrl
            $Retries = $using:HealthRetries
            $Delay = $using:HealthDelaySeconds

            if ((Get-FileHash $using:remoteZip -Algorithm SHA256).Hash -ne ($using:ExpectedSha256).ToUpperInvariant()) {
                throw 'hash mismatch after copy'
            }

            $release = Join-Path $using:SitesRoot "$Site\releases\$($using:Version)"
            if (-not (Test-Path $release)) {
                Expand-Archive -Path $using:remoteZip -DestinationPath $release -Force
            }
            Remove-Item $using:remoteZip -Force

            $previous = (Get-Item "IIS:\Sites\$Site").physicalPath
            $pool = (Get-Item "IIS:\Sites\$Site").applicationPool
            Set-ItemProperty "IIS:\Sites\$Site" -Name physicalPath -Value $release
            Restart-WebAppPool -Name $pool

            $healthy = $false
            for ($i = 1; $i -le $Retries; $i++) {
                try {
                    $code = (Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 10).StatusCode
                    if ($code -eq 200) { $healthy = $true; break }
                }
                catch { Write-Verbose "health attempt ${i}: $($_.Exception.Message)" }
                Start-Sleep -Seconds $Delay
            }

            if (-not $healthy) {
                Set-ItemProperty "IIS:\Sites\$Site" -Name physicalPath -Value $previous
                Restart-WebAppPool -Name $pool
            }
            [pscustomobject]@{ Healthy = $healthy; Previous = $previous; Current = $release }
        }

        if (-not $result.Healthy) {
            throw "$computer failed the health check; rolled back to $($result.Previous). Stopping rollout."
        }
        Write-Output "    healthy on $($result.Current)"
    }
    finally {
        Remove-PSSession $session
    }
}
