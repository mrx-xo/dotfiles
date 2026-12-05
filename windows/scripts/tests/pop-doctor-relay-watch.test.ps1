# Lifecycle test of pop-doctor-relay-watch.ps1 with a stand-in game (FakeSkate.exe = a copy of node) and a
# stand-in relay. Uses -Tag -test, so the real watcher, its files and the real relay are not touched.
# Takes about 1.5 min. Run: powershell -NoProfile -ExecutionPolicy Bypass -File pop-doctor-relay-watch.test.ps1
$ErrorActionPreference = 'Stop'
$script = Join-Path (Split-Path $PSScriptRoot -Parent) 'pop-doctor-relay-watch.ps1'
$root   = Join-Path $env:TEMP 'pop-doctor-relay-watch-test'
$game   = Join-Path $root 'game'
$bare   = Join-Path $root 'bare'          # a "Skate" with no Mods folder: must not count
$relay  = Join-Path $root 'fake-relay.mjs'
$data   = Join-Path $env:LOCALAPPDATA 'ReSkate'
$log    = Join-Path $data 'pop-doctor-relay-watch-test.log'
$node   = (Get-Command node.exe).Source
$pass = 0; $fail = 0

function Check([string]$name, [bool]$ok) {
    if ($ok) { $script:pass++; Write-Host "ok    $name" } else { $script:fail++; Write-Host "FAIL  $name" }
}
function Relays { @(Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object { $_.CommandLine -match 'fake-relay\.mjs' }) }
function WaitFor([scriptblock]$cond, [int]$sec) {
    $end = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $end) { if (& $cond) { return $true }; Start-Sleep -Milliseconds 300 }
    return [bool](& $cond)
}
Add-Type -Namespace W -Name T -MemberDefinition '[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow(); [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h); [DllImport("user32.dll")] public static extern int GetWindowThreadProcessId(IntPtr h, out int pid);'
# the window that has the focus, as "handle/process name"
function Foreground {
    $h = [W.T]::GetForegroundWindow(); $id = 0
    [void][W.T]::GetWindowThreadProcessId($h, [ref]$id)
    $name = try { (Get-Process -Id $id -ErrorAction Stop).ProcessName } catch { '?' }
    "$h/$name"
}
function RelayWindow { Get-Process | Where-Object { $_.MainWindowTitle -like 'Pop Doctor relay*' } | Select-Object -First 1 }
# the script's own commands (-Status, -Window on|off), on the test's files
function Tool { powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -Tag -test -Relay $relay @args }
function StartGame([string]$dir) {
    Start-Process -FilePath (Join-Path $dir 'FakeSkate.exe') -ArgumentList '-e', '"setTimeout(()=>{},600000)"' -WindowStyle Hidden -PassThru
}

New-Item -ItemType Directory -Force -Path (Join-Path $game 'Mods'), $bare | Out-Null
Copy-Item $node (Join-Path $game 'FakeSkate.exe') -Force
Copy-Item $node (Join-Path $bare 'FakeSkate.exe') -Force
Set-Content -LiteralPath $relay -Value 'console.log("fake relay up"); setInterval(() => {}, 1000);' -Encoding ascii
Remove-Item (Join-Path $data 'pop-doctor-relay-*-test*') -ErrorAction SilentlyContinue

$wargs = "-NoProfile -ExecutionPolicy Bypass -File `"$script`" -GameName FakeSkate -Tag -test -Relay `"$relay`" -PollSec 1 -GraceSec 3"
$watcher = Start-Process powershell.exe -ArgumentList $wargs -WindowStyle Hidden -PassThru
$g = $null; $g2 = $null; $hand = $null
try {
    Start-Sleep -Seconds 4
    Check 'no game: no relay' (@(Relays).Count -eq 0)

    $g2 = StartGame $bare
    Start-Sleep -Seconds 4
    Check 'a Skate with no Mods folder does not count' (@(Relays).Count -eq 0)
    Stop-Process -Id $g2.Id -Force; $g2 = $null

    $g = StartGame $game
    $focus = Foreground
    Check 'game starts: relay starts' (WaitFor { @(Relays).Count -eq 1 } 8)
    $first = @(Relays)[0].ProcessId
    Check 'the relay has no window' ((Get-Process -Id $first).MainWindowHandle -eq 0)
    $after = Foreground
    Check "starting it did not move the focus ($focus -> $after)" ($after -eq $focus)
    Check 'the relay output goes to the log file' (WaitFor { (Get-Content (Join-Path $data 'pop-doctor-relay-auto-test.log') -ErrorAction SilentlyContinue) -match 'fake relay up' } 5)
    Start-Sleep -Seconds 4
    Check 'still exactly one relay' (@(Relays).Count -eq 1 -and @(Relays)[0].ProcessId -eq $first)

    $w2 = Start-Process powershell.exe -ArgumentList $wargs -WindowStyle Hidden -PassThru
    Check 'a second watcher quits at once' ($w2.WaitForExit(8000))
    Check 'and starts no second relay' (@(Relays).Count -eq 1)

    Stop-Process -Id $first -Force
    Check 'relay killed mid-game: started again' (WaitFor { $r = @(Relays); $r.Count -eq 1 -and $r[0].ProcessId -ne $first } 8)

    # a restarted watcher takes its relay back, and still stops it at the end
    $second = @(Relays)[0].ProcessId
    Stop-Process -Id $watcher.Id -Force
    Start-Sleep -Seconds 1
    $watcher = Start-Process powershell.exe -ArgumentList $wargs -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 5
    Check 'watcher restarted: same relay, no second one' (@(Relays).Count -eq 1 -and @(Relays)[0].ProcessId -eq $second)

    Stop-Process -Id $g.Id -Force; $g = $null
    Check 'game quits: relay stopped' (WaitFor { @(Relays).Count -eq 0 } 12)

    # a relay started by hand
    $hand = Start-Process $node -ArgumentList "`"$relay`"" -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 1
    $g = StartGame $game
    Start-Sleep -Seconds 5
    Check 'hand relay up: the watcher starts none beside it' (@(Relays).Count -eq 1 -and @(Relays)[0].ProcessId -eq $hand.Id)
    Stop-Process -Id $g.Id -Force; $g = $null
    Start-Sleep -Seconds 8
    Check 'game quits: the hand relay is left running' (@(Relays).Count -eq 1 -and @(Relays)[0].ProcessId -eq $hand.Id)

    # hand relay closed while the game runs: the watcher takes over
    $g = StartGame $game
    Start-Sleep -Seconds 4
    Stop-Process -Id $hand.Id -Force; $hand = $null
    Check 'hand relay closed mid-game: the watcher starts its own' (WaitFor { @(Relays).Count -eq 1 } 8)
    Stop-Process -Id $g.Id -Force; $g = $null
    Check 'game quits: that one is stopped too' (WaitFor { @(Relays).Count -eq 0 } 12)

    # the output window (-Window on): a viewer of the log, opened minimized with the relay. The relay itself
    # stays windowless, and closing or opening the window never touches it.
    Check 'status says window off' ([bool]((Tool -Status) -match 'window  : off'))
    Tool -Window on | Out-Null
    Check 'status says window on' ([bool]((Tool -Status) -match 'window  : on'))
    $g = StartGame $game
    $focus = Foreground
    Check 'window on: relay starts' (WaitFor { @(Relays).Count -eq 1 } 10)
    $shown = @(Relays)[0].ProcessId
    Check 'window on: the relay itself still has no window' ((Get-Process -Id $shown).MainWindowHandle -eq 0)
    Check 'window on: an output window titled Pop Doctor relay' (WaitFor { [bool](RelayWindow) } 10)
    $w = RelayWindow
    Write-Host "      its title: '$($w.MainWindowTitle)' ($($w.ProcessName))"
    Check 'window on: it is minimized' ([W.T]::IsIconic($w.MainWindowHandle))
    Write-Host "      focus before: $focus   after: $(Foreground)   (a new console window takes the focus: known, not judged)"
    Tool -Window off | Out-Null
    Check 'window off mid-game: the window closes, the relay is untouched' ((WaitFor { -not (RelayWindow) } 8) -and @(Relays).Count -eq 1 -and @(Relays)[0].ProcessId -eq $shown)
    Tool -Window on | Out-Null
    Check 'window on mid-game: the window opens, the relay is untouched' ((WaitFor { [bool](RelayWindow) } 10) -and @(Relays).Count -eq 1 -and @(Relays)[0].ProcessId -eq $shown)

    # -Show: the relay's output, live, wherever it is asked for
    $showOut = Join-Path $root 'show.txt'
    $sp = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$script`" -Tag -test -Show" -WindowStyle Hidden -RedirectStandardOutput $showOut -PassThru
    Check '-Show shows what the relay printed' (WaitFor { (Get-Content $showOut -ErrorAction SilentlyContinue) -match 'fake relay up' } 8)
    Stop-Process -Id $shown -Force      # the watcher starts the relay again: the log begins again
    Check '-Show follows a relay that was started again' (WaitFor { $t = Get-Content $showOut -Raw -ErrorAction SilentlyContinue; ([regex]::Matches("$t", 'fake relay up')).Count -ge 2 } 12)
    Stop-Process -Id $sp.Id -Force -ErrorAction SilentlyContinue
    Check 'a -Show closed by hand leaves the relay running' (@(Relays).Count -eq 1)

    Stop-Process -Id $g.Id -Force; $g = $null
    Check 'game quits: relay stopped and its window closed' (WaitFor { @(Relays).Count -eq 0 -and -not (RelayWindow) } 12)
} finally {
    foreach ($p in @($g, $g2, $hand, $watcher)) { if ($p) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    Relays | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
Write-Host "--- watcher log"
Get-Content $log
Write-Host "--- $pass passed, $fail failed"
Start-Sleep -Seconds 1
Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $data 'pop-doctor-relay-*-test*') -Force -ErrorAction SilentlyContinue
exit $fail
