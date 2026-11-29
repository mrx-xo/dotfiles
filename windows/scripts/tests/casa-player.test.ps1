$ErrorActionPreference = 'Stop'
Add-Type -Path (Join-Path $PSScriptRoot '../casa-player.cs')
$screen = New-Object CasaPlayerWindow+Rect
$screen.Left=-2560; $screen.Top=0; $screen.Right=0; $screen.Bottom=1440
if (-not [CasaPlayerWindow]::Covers($screen,$screen,0)) { throw 'Borderless fullscreen was rejected' }
if ([CasaPlayerWindow]::Covers($screen,$screen,0x00C00000)) { throw 'Captioned window was accepted' }
$partial = $screen; $partial.Right = -400
if ([CasaPlayerWindow]::Covers($partial,$screen,0)) { throw 'Partial window was accepted' }
$other = $screen; $other.Left=0; $other.Right=2560
if ([CasaPlayerWindow]::Covers($other,$screen,0)) { throw 'Other monitor was accepted' }
Write-Output '4 window-state checks passed; no desktop actions performed.'

$oldLocal = $env:LOCALAPPDATA
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('casa-player-expiry-' + [guid]::NewGuid().ToString('N'))
try {
    $env:LOCALAPPDATA = $scratch
    $state = New-Item -ItemType Directory -Path (Join-Path $scratch 'CasaPlayer')
    @{request=('a' * 32); expires=[DateTime]::UtcNow.AddMinutes(-1).ToString('o')} |
        ConvertTo-Json -Compress | Set-Content (Join-Path $state 'request.json')
    & (Join-Path $PSScriptRoot '../casa-player.ps1') -Mode Launch
    $result = Get-Content (Join-Path $state 'result.json') -Raw | ConvertFrom-Json
    if ($result.ok -ne $false -or $result.error -ne 'The launch request expired.') {
        throw 'Expired request reached desktop preparation.'
    }
    Write-Output 'Expired launch refused before desktop access.'
} finally {
    $env:LOCALAPPDATA = $oldLocal
    # Only this test's uniquely named temporary directory.
    Remove-Item -Recurse -Force $scratch
}
