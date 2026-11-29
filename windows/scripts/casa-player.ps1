param([ValidateSet('Request','Launch','Check')][string]$Mode = 'Check')
$ErrorActionPreference = 'Stop'
$state = Join-Path $env:LOCALAPPDATA 'CasaPlayer'
New-Item -ItemType Directory -Force $state | Out-Null
$requestFile = Join-Path $state 'request.json'
$resultFile = Join-Path $state 'result.json'

if ($Mode -eq 'Request') {
    $lock = $null
    try {
        $lock = [IO.File]::Open((Join-Path $state 'request.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        $nonce = [guid]::NewGuid().ToString('N')
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        [IO.File]::WriteAllText($requestFile, (@{request=$nonce; expires=$deadline.ToString('o')} | ConvertTo-Json -Compress))
        Start-ScheduledTask -TaskName 'casa-player-launch'
        do {
            Start-Sleep -Milliseconds 200
            if (Test-Path $resultFile) {
                try { $result = Get-Content $resultFile -Raw | ConvertFrom-Json } catch { continue }
                if ($result.request -eq $nonce) {
                    if ($result.ok -eq $true) { Write-Output '{"ok":true}'; exit 0 }
                    throw $result.error
                }
            }
        } while ([DateTime]::UtcNow -lt $deadline)
        throw 'Windows did not prepare the player in time.'
    } catch { Write-Error $_; exit 1 }
    finally {
        if ($lock) {
            # Revoke a task still queued on the desktop after this caller gives up.
            Remove-Item $requestFile -ErrorAction SilentlyContinue
            $lock.Dispose()
        }
    }
}

function Assert-CurrentRequest {
    $current = Get-Content $requestFile -Raw | ConvertFrom-Json
    if ($current.request -ne $nonce -or [DateTime]::UtcNow -ge [DateTime]::Parse($current.expires).ToUniversalTime()) {
        throw 'The launch request expired.'
    }
}
$nonce = ''
try {
    if ($Mode -eq 'Launch') {
        $request = Get-Content $requestFile -Raw | ConvertFrom-Json
        $nonce = $request.request
        if ($nonce -notmatch '^[a-f0-9]{32}$') { throw 'Invalid launch request.' }
        Assert-CurrentRequest
    }
    Add-Type -Path (Join-Path $PSScriptRoot 'casa-player.cs')
    [CasaPlayerWindow]::RequireDesktop()
    $window = [CasaPlayerWindow]::Find()
    if ($Mode -eq 'Check') {
        @{present=($window -ne [IntPtr]::Zero); fullscreen=[CasaPlayerWindow]::Fullscreen($window);
          foreground=[CasaPlayerWindow]::Foreground($window)} | ConvertTo-Json -Compress
        exit 0
    }
    if ($window -eq [IntPtr]::Zero) {
        $exe = Join-Path $env:USERPROFILE 'scoop/apps/jellyfin-media-player/current/JellyfinMediaPlayer.exe'
        if (-not (Test-Path $exe)) { throw 'Jellyfin Media Player is not installed.' }
        # Single-instance startup also restores a minimized existing instance.
        Assert-CurrentRequest
        Start-Process -FilePath $exe -ArgumentList '--fullscreen' | Out-Null
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        do {
            Start-Sleep -Milliseconds 250
            Assert-CurrentRequest
            $window = [CasaPlayerWindow]::Find()
        } while ($window -eq [IntPtr]::Zero -and [DateTime]::UtcNow -lt $deadline)
    }
    if ($window -eq [IntPtr]::Zero) { throw 'The player window did not appear.' }
    Assert-CurrentRequest
    [CasaPlayerWindow]::Focus($window)
    Start-Sleep -Milliseconds 400
    Assert-CurrentRequest
    if (-not [CasaPlayerWindow]::Fullscreen($window)) { [CasaPlayerWindow]::Toggle($window) }
    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    do {
        Start-Sleep -Milliseconds 200
        Assert-CurrentRequest
        if ([CasaPlayerWindow]::Fullscreen($window) -and [CasaPlayerWindow]::Foreground($window)) { break }
    } while ([DateTime]::UtcNow -lt $deadline)
    if (-not [CasaPlayerWindow]::Fullscreen($window) -or -not [CasaPlayerWindow]::Foreground($window)) {
        throw 'Jellyfin did not become the fullscreen foreground window.'
    }
    $result = @{request=$nonce; ok=$true}
} catch { $result = @{request=$nonce; ok=$false; error=$_.Exception.Message} }
if ($Mode -eq 'Check') { throw $result.error }
if ($nonce -notmatch '^[a-f0-9]{32}$') { exit 1 }
$temp = Join-Path $state ($nonce + '.json')
[IO.File]::WriteAllText($temp, ($result | ConvertTo-Json -Compress))
Move-Item -Force $temp $resultFile
