#Requires -Version 7.2
<#
.SYNOPSIS
    Lint + test entry point for the PlatformOps module (used by Makefile and CI).
.EXAMPLE
    pwsh ./powershell/build.ps1 -Task Lint, Test
#>
[CmdletBinding()]
param(
    [ValidateSet('Lint', 'Test')]
    [string[]] $Task = @('Lint', 'Test')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

foreach ($module in @(@{ Name = 'Pester'; Min = '5.5.0' }, @{ Name = 'PSScriptAnalyzer'; Min = '1.21.0' })) {
    if (-not (Get-Module -ListAvailable -Name $module.Name | Where-Object Version -GE $module.Min)) {
        Install-Module -Name $module.Name -MinimumVersion $module.Min -Scope CurrentUser -Force -SkipPublisherCheck
    }
}

if ($Task -contains 'Lint') {
    $findings = @(
        Invoke-ScriptAnalyzer -Path (Join-Path $PSScriptRoot 'PlatformOps') -Recurse -Settings (Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1')
        Invoke-ScriptAnalyzer -Path (Join-Path $PSScriptRoot 'build.ps1') -Settings (Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1')
        Invoke-ScriptAnalyzer -Path (Join-Path $PSScriptRoot 'tests') -Recurse -Settings (Join-Path -Path $PSScriptRoot -ChildPath 'tests/PSScriptAnalyzerSettings.psd1')
        # Deployment scripts shipped with the GitLab CI examples.
        Invoke-ScriptAnalyzer -Path (Join-Path -Path $PSScriptRoot -ChildPath '../gitlab-ci/examples') -Recurse -Settings (Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1')
    )
    $findings | Format-Table -AutoSize RuleName, Severity, ScriptName, Line, Message | Out-String -Width 200 | Write-Output
    if ($findings.Count -gt 0) { throw "PSScriptAnalyzer: $($findings.Count) finding(s)" }
    Write-Output 'PSScriptAnalyzer: 0 findings'
}

if ($Task -contains 'Test') {
    Import-Module Pester -MinimumVersion 5.5.0
    $config = New-PesterConfiguration
    $config.Run.Path = Join-Path $PSScriptRoot 'tests'
    $config.Run.Exit = $false
    $config.Run.PassThru = $true
    $config.Output.Verbosity = 'Normal'
    $config.TestResult.Enabled = $true
    $config.TestResult.OutputFormat = 'JUnitXml'
    $config.TestResult.OutputPath = Join-Path $PSScriptRoot 'testResults.xml'
    $config.CodeCoverage.Enabled = $true
    $config.CodeCoverage.Path = Join-Path $PSScriptRoot 'PlatformOps'
    $config.CodeCoverage.OutputPath = Join-Path $PSScriptRoot 'coverage.xml'
    $result = Invoke-Pester -Configuration $config
    if ($result.FailedCount -gt 0) { throw "Pester: $($result.FailedCount) test(s) failed" }
}
