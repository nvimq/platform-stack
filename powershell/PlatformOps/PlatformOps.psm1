Set-StrictMode -Version Latest

# Private helpers first, then public functions. Only names listed in the
# manifest's FunctionsToExport are visible to callers.
foreach ($folder in @('Private', 'Public')) {
    $path = Join-Path -Path $PSScriptRoot -ChildPath $folder
    if (-not (Test-Path -Path $path)) { continue }
    foreach ($file in Get-ChildItem -Path $path -Filter '*.ps1' -File) {
        . $file.FullName
    }
}
