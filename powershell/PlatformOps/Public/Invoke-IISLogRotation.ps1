function Invoke-IISLogRotation {
    <#
    .SYNOPSIS
        Compresses old IIS (W3C) log files and deletes archives past retention.
    .DESCRIPTION
        IIS rolls log files daily but never deletes them, so C:\inetpub\logs fills the
        system disk on busy servers. This function:
          1. zips every *.log older than -CompressAfterDays into <name>.zip next to it
             and removes the original;
          2. deletes *.zip archives older than -DeleteAfterDays.
        Files modified within the last -CompressAfterDays (including today's active
        log) are never touched. Supports -WhatIf. Schedule it daily via Task Scheduler
        or the Ansible iis_site role.
    .EXAMPLE
        Invoke-IISLogRotation -WhatIf
    .EXAMPLE
        Invoke-IISLogRotation -LogPath D:\Logs\IIS -CompressAfterDays 3 -DeleteAfterDays 90
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType('PlatformOps.LogRotationResult')]
    param(
        [ValidateNotNullOrEmpty()]
        [string] $LogPath = 'C:\inetpub\logs\LogFiles',

        [ValidateRange(1, 3650)] [int] $CompressAfterDays = 7,
        [ValidateRange(1, 3650)] [int] $DeleteAfterDays = 30,

        [string] $Filter = '*.log'
    )

    if ($DeleteAfterDays -lt $CompressAfterDays) {
        throw "DeleteAfterDays ($DeleteAfterDays) must be >= CompressAfterDays ($CompressAfterDays)"
    }
    if (-not (Test-Path -Path $LogPath -PathType Container)) {
        throw "Log path '$LogPath' does not exist"
    }

    $now = Get-Date
    $compressCutoff = $now.AddDays(-$CompressAfterDays)
    $deleteCutoff = $now.AddDays(-$DeleteAfterDays)
    $summary = [ordered]@{
        PSTypeName     = 'PlatformOps.LogRotationResult'
        LogPath        = $LogPath
        Compressed     = 0
        Deleted        = 0
        BytesReclaimed = [long]0
        Errors         = [System.Collections.Generic.List[string]]::new()
    }

    $toCompress = @(Get-ChildItem -Path $LogPath -Filter $Filter -File -Recurse | Where-Object LastWriteTime -lt $compressCutoff)
    foreach ($log in $toCompress) {
        $zip = [System.IO.Path]::ChangeExtension($log.FullName, '.zip')
        if (-not $PSCmdlet.ShouldProcess($log.FullName, "Compress to $zip and remove original")) { continue }
        try {
            Compress-Archive -Path $log.FullName -DestinationPath $zip -Force -ErrorAction Stop
            $zipItem = Get-Item -Path $zip
            # Keep the original timestamp so retention counts from the log date, not the compression date.
            $zipItem.LastWriteTime = $log.LastWriteTime
            $summary.BytesReclaimed += ($log.Length - $zipItem.Length)
            Remove-Item -Path $log.FullName -Force -ErrorAction Stop
            $summary.Compressed++
        }
        catch {
            $summary.Errors.Add("$($log.FullName): $($_.Exception.Message)")
        }
    }

    $toDelete = @(Get-ChildItem -Path $LogPath -Filter '*.zip' -File -Recurse | Where-Object LastWriteTime -lt $deleteCutoff)
    foreach ($archive in $toDelete) {
        if (-not $PSCmdlet.ShouldProcess($archive.FullName, 'Delete expired archive')) { continue }
        try {
            $size = $archive.Length
            Remove-Item -Path $archive.FullName -Force -ErrorAction Stop
            $summary.BytesReclaimed += $size
            $summary.Deleted++
        }
        catch {
            $summary.Errors.Add("$($archive.FullName): $($_.Exception.Message)")
        }
    }

    foreach ($err in $summary.Errors) { Write-Warning $err }
    $summary.Errors = $summary.Errors.ToArray()
    [pscustomobject]$summary
}
