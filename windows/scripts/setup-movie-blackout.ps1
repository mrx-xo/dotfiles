# Register without starting: safe while a movie or temporary overlay is running.
# Reuses the established interactive desktop principal; no stored password.
$ErrorActionPreference = 'Stop'
$reference = Get-ScheduledTask -TaskName mon-assert
foreach ($name in 'movie-blackout.ps1','movie-blackout.cs','run-hidden.vbs') {
    if (-not (Test-Path (Join-Path $PSScriptRoot $name))) { throw "Missing $name" }
}
foreach ($mode in 'toggle','off','check','left','right') {
    $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument (
        '"' + (Join-Path $PSScriptRoot 'run-hidden.vbs') + '" powershell -NoProfile -STA -ExecutionPolicy Bypass -File "' +
        (Join-Path $PSScriptRoot 'movie-blackout.ps1') + '" -Action ' + $mode)
    Register-ScheduledTask -TaskName "mon-movie-$mode" -Action $action `
        -Principal $reference.Principal -Settings $reference.Settings -Force | Out-Null
    Write-Output "Registered mon-movie-$mode (not started)"
}
