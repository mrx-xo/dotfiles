# Install from an immutable directory. Registration does not run the player.
$ErrorActionPreference = 'Stop'
$reference = Get-ScheduledTask -TaskName mon-assert
if ($reference.Principal.LogonType -ne 'Interactive') { throw 'An interactive task principal is required.' }
foreach ($name in 'casa-player.ps1','casa-player.cs','run-hidden.vbs') {
    if (-not (Test-Path (Join-Path $PSScriptRoot $name))) { throw "Missing $name" }
}
$action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument (
    '"' + (Join-Path $PSScriptRoot 'run-hidden.vbs') + '" powershell -NoProfile -ExecutionPolicy Bypass -File "' +
    (Join-Path $PSScriptRoot 'casa-player.ps1') + '" -Mode Launch')
Register-ScheduledTask -TaskName 'casa-player-launch' -Action $action `
    -Principal $reference.Principal -Settings $reference.Settings -Force | Out-Null
# Stable request entry point points at the same immutable release as the task.
$state = Join-Path $env:LOCALAPPDATA 'CasaPlayer'
New-Item -ItemType Directory -Force $state | Out-Null
$path = (Join-Path $PSScriptRoot 'casa-player.ps1').Replace("'", "''")
[IO.File]::WriteAllText((Join-Path $state 'request.ps1'), "& '$path' -Mode Request`r`nexit `$LASTEXITCODE`r`n")
Write-Output 'Registered casa-player-launch (not started)'
