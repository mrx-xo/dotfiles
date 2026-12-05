<#
.SYNOPSIS
  Keep the Pop Doctor relay running while ReSkate runs.
  Usage: pop-doctor-relay-watch.ps1 [-Status | -Stop]

.DESCRIPTION
  The Pop Doctor plugin needs its relay (a Node script) beside the game. This
  watcher sits hidden from login and does the double-click for you:

    ReSkate's Skate.exe appears   -> start the relay, with no window
    ReSkate's Skate.exe is gone   -> stop the relay it started

  It keys on the game process, so every way of starting the game is covered:
  the AIDOS button, the ReSkate launcher menu, the Desktop shortcuts, the dev
  copy. Neither AIDOS nor the launcher is changed (the launcher has no hook to
  run a program, and AIDOS only accepts ReSkateLauncher.exe as its target).

  Only ReSkate counts: a Skate.exe with a Mods folder beside it. Steam's skate.
  hides its path (Javelin) and has no Mods folder, so it never matches.

  A relay you started by hand is left alone: the watcher starts none beside it
  and never stops it. If the watcher's own relay dies while the game runs, it is
  started again (3 quick deaths in a row = give up until the game restarts), so
  after installing a new relay, ending the node process is enough to load it.

  The relay that is run is the one on the Desktop (Pop_Doctor_Relay), the copy
  both games share.

  The relay itself always runs with no window; its output goes to a log file.
  To see it, as its window used to show it:
    pop-doctor-relay-watch.ps1 -Show          show the output live, here (Ctrl-C or close to leave;
                                              the relay goes on). The Desktop shortcut
                                              "Pop Doctor relay output" opens this in a window.
    pop-doctor-relay-watch.ps1 -Window on     open that window, minimized, every time the relay starts
    pop-doctor-relay-watch.ps1 -Window off    do not (the default)
  -Window is remembered. Know this before turning it on: a console window takes the focus at the
  moment it is made, also when it is made minimized or hidden (measured Nov 26 2026, three ways).
  At game start that is before the game's own window exists; after a relay restart mid-game it
  takes the focus from the game for a moment. Closing the window never stops the relay.

  Files, all in %LOCALAPPDATA%\ReSkate:
    pop-doctor-relay-watch.log            what the watcher did
    pop-doctor-relay-auto.log             the relay's own output (what -Show shows)
    pop-doctor-relay-auto.err.log         the relay's errors
    pop-doctor-relay-watch.json           the relay it started (so a restarted watcher knows it)
    pop-doctor-relay-watch.settings.json  window on or off

  Runs from the Startup shortcut "Pop Doctor Relay Watch" through run-hidden.vbs.
  To park it: rename that shortcut to .lnk.disabled and run this with -Stop.
#>
param(
    [string]$Relay,          # default: Desktop\Pop_Doctor_Relay\pop-doctor-relay.mjs
    [int]$PollSec  = 3,      # how often to look for the game
    [int]$GraceSec = 10,     # the game must be gone this long before the relay is stopped
    [switch]$Status,         # say what is running and show the last log lines
    [switch]$Stop,           # stop the watcher and the relay it started
    [ValidateSet('', 'on', 'off')]
    [string]$Window = '',    # on = open the output window, minimized, whenever the relay starts; remembered
    [switch]$Show,           # show the relay's output live in this console
    [switch]$Auto,           # with -Show: this window was opened by the watcher (it closes it when the game quits)
    [string]$GameName = 'Skate',   # testing only: the process name that counts as the game
    [string]$Tag = ''              # testing only: suffix for the file names and the lock, so a test run stays apart
)
$ErrorActionPreference = 'Stop'

$DataDir  = Join-Path $env:LOCALAPPDATA 'ReSkate'
$LogFile  = Join-Path $DataDir "pop-doctor-relay-watch$Tag.log"
$PidFile  = Join-Path $DataDir "pop-doctor-relay-watch$Tag.json"
$RelayOut = Join-Path $DataDir "pop-doctor-relay-auto$Tag.log"
$RelayErr = Join-Path $DataDir "pop-doctor-relay-auto$Tag.err.log"
$SetFile  = Join-Path $DataDir "pop-doctor-relay-watch$Tag.settings.json"
$SelfName = 'pop-doctor-relay-watch.ps1'
if (-not $Relay) {
    $Relay = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Pop_Doctor_Relay\pop-doctor-relay.mjs'
}
if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -ItemType Directory -Path $DataDir -Force | Out-Null }

function Log([string]$msg) {
    $line = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $msg
    Write-Host $line
    try {
        if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 512KB) {
            Set-Content -LiteralPath $LogFile -Value (Get-Content -LiteralPath $LogFile -Tail 500) -Encoding utf8
        }
        Add-Content -LiteralPath $LogFile -Value $line -Encoding utf8
    } catch { }
}

# The folders ReSkate is running from. Steam's skate. gives no path and has no Mods folder.
# Once a ReSkate process is found it is held and only asked "still alive?", which costs nothing:
# while you play, the process list is not read at all. A Skate.exe that is not ReSkate is asked
# for its path once and remembered by pid, so Steam's protected copy is tried once only.
$script:Game    = $null    # the ReSkate process being followed
$script:GameDir = ''
$script:NotGame = @{}      # pids of a Skate.exe that is not ReSkate
function Get-ReSkateDirs {
    if ($script:Game) {
        $alive = $false
        try { $alive = -not $script:Game.HasExited } catch { }
        if ($alive) { return $script:GameDir }
        $script:Game.Dispose(); $script:Game = $null; $script:GameDir = ''
    }
    $not = @{}
    foreach ($p in [Diagnostics.Process]::GetProcessesByName($GameName)) {
        if ($script:Game) { $p.Dispose(); continue }             # one is enough; the rest are looked at when it quits
        if ($script:NotGame.ContainsKey($p.Id)) { $not[$p.Id] = $true; $p.Dispose(); continue }
        try {
            $exe = $p.MainModule.FileName
            if ($exe) {
                $d = Split-Path $exe -Parent
                if (Test-Path -LiteralPath (Join-Path $d 'Mods') -PathType Container) { $script:Game = $p; $script:GameDir = $d }
            }
        } catch { }
        if (-not $script:Game) { $not[$p.Id] = $true; $p.Dispose() }
    }
    $script:NotGame = $not   # pids that are gone are forgotten
    if ($script:Game) { $script:GameDir }
}

# Every relay that is running, whoever started it (a --replay run is a one-off, not a relay).
function Get-Relays {
    @(Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
        Where-Object { $_.CommandLine -match [regex]::Escape((Split-Path $Relay -Leaf)) -and $_.CommandLine -notmatch '--replay' })
}

function Get-Watchers {
    @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match [regex]::Escape($SelfName) -and
                       $_.CommandLine -notmatch '-Status|-Stop|-Window (on|off)|-Show' })
}

# Is the output window opened with the relay? Read each time a relay is started, so the choice needs no watcher restart.
function Get-ShowWindow {
    try { [bool](Get-Content -LiteralPath $SetFile -Raw | ConvertFrom-Json).window } catch { $false }
}

# The output windows the watcher opened (-Show -Auto); one opened by hand is never closed for you.
function Get-AutoViewers {
    @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match [regex]::Escape($SelfName) -and $_.CommandLine -match '-Show -Auto' -and
                       $(if ($Tag) { $_.CommandLine -match "-Tag $([regex]::Escape($Tag))" } else { $_.CommandLine -notmatch '-Tag ' }) })
}
function Close-Viewers {
    foreach ($v in Get-AutoViewers) { Stop-Process -Id $v.ProcessId -Force -ErrorAction SilentlyContinue }
}
# conhost.exe is named so that it is a plain console window that honours "minimized": Windows Terminal, as the
# default terminal, ignores the hint and opens in front. 7 = minimized, 1 = normal.
function Open-Viewer([int]$how) {
    if (@(Get-AutoViewers).Count) { return }
    $more = if ($Tag) { " -Tag $Tag" } else { '' }
    $sh = New-Object -ComObject WScript.Shell
    [void]$sh.Run("conhost.exe powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Show -Auto$more", $how, $false)
}

# The relay a watcher started and wrote down, if it is still that same process.
function Get-Recorded {
    try {
        $rec = Get-Content -LiteralPath $PidFile -Raw | ConvertFrom-Json
        $p = [Diagnostics.Process]::GetProcessById([int]$rec.pid)
        $then = [datetime]::Parse($rec.started, $null, [Globalization.DateTimeStyles]::RoundtripKind)
        if ($p.ProcessName -eq 'node' -and [math]::Abs(($p.StartTime - $then).TotalSeconds) -lt 2) { return $p }
        $p.Dispose()
    } catch { }
    $null
}

if ($Show) {
    # The relay's output, live: both files are followed from their last lines on; a file that got shorter was
    # begun again by a new relay. Read with sharing, so the relay is never in the way of its own log.
    $Host.UI.RawUI.WindowTitle = "Pop Doctor relay$Tag"
    Write-Host "Pop Doctor relay output, live. Closing this does not stop the relay.`n$RelayOut`n"
    # A relay that was started again is told two ways: its log got shorter, or the watcher's note of the relay
    # it runs was rewritten (a new log can be as long as the old one was). Both within 2 s are one restart.
    $pos = @{}; $stamp = $null; $resetAt = [datetime]::MinValue
    while ($true) {
        $now = try { (Get-Item -LiteralPath $PidFile -ErrorAction Stop).LastWriteTimeUtc.Ticks } catch { $null }
        if ($now -and $stamp -and $now -ne $stamp -and ((Get-Date) - $resetAt).TotalSeconds -gt 2) {
            foreach ($k in @($pos.Keys)) { $pos[$k] = 0 }
            $resetAt = Get-Date; Write-Host '--- the relay was started again'
        }
        if ($now) { $stamp = $now }
        foreach ($f in @($RelayOut, $RelayErr)) {
            try {
                $len = (Get-Item -LiteralPath $f -ErrorAction Stop).Length
                $skip = $false
                if (-not $pos.ContainsKey($f)) { $pos[$f] = [math]::Max(0, $len - 3000); $skip = $pos[$f] -gt 0 }
                if ($len -lt $pos[$f]) {
                    $pos[$f] = 0
                    if (((Get-Date) - $resetAt).TotalSeconds -gt 2) { Write-Host '--- the relay was started again' }
                    $resetAt = Get-Date
                }
                if ($len -gt $pos[$f]) {
                    $fs = [IO.File]::Open($f, 'Open', 'Read', 'ReadWrite, Delete')
                    try {
                        [void]$fs.Seek($pos[$f], 'Begin')
                        $buf = New-Object byte[] ($len - $pos[$f])
                        $n = $fs.Read($buf, 0, $buf.Length)
                    } finally { $fs.Dispose() }
                    $pos[$f] += $n
                    $text = [Text.Encoding]::UTF8.GetString($buf, 0, $n)
                    if ($skip) { $text = $text.Substring($text.IndexOf("`n") + 1) }   # begin at a whole line
                    [Console]::Out.Write($text)
                }
            } catch { }
        }
        Start-Sleep -Milliseconds 300
    }
}

if ($Window) {
    @{ window = ($Window -eq 'on') } | ConvertTo-Json | Set-Content -LiteralPath $SetFile -Encoding utf8
    if ($Window -eq 'off') {
        Close-Viewers
        Write-Host 'relay window: off. The relay runs on with no window.'
    } elseif (Get-Recorded) {
        Open-Viewer 1
        Write-Host 'relay window: on. Opened it now; from here on it opens minimized whenever the relay starts.'
    } else {
        Write-Host 'relay window: on. It opens minimized the next time the relay starts.'
    }
    return
}

if ($Status -or $Stop) {
    $watchers = @(Get-Watchers)   # @(): one CIM object alone has no Count
    $mine     = Get-Recorded
    $relays   = @(Get-Relays)
    if ($Stop) {
        foreach ($w in $watchers) { Stop-Process -Id $w.ProcessId -Force; Log "stopped the watcher (pid $($w.ProcessId))" }
        if ($mine) { Stop-Process -Id $mine.Id -Force; Log "stopped its relay (pid $($mine.Id))" }
        Close-Viewers
        Remove-Item -LiteralPath $PidFile -ErrorAction SilentlyContinue
        if (-not $watchers.Count) { Write-Host 'no watcher was running' }
        return
    }
    $games = @(Get-ReSkateDirs)
    Write-Host ("watcher : " + $(if ($watchers.Count) { "running (pid $($watchers.ProcessId -join ', '))" } else { 'NOT running' }))
    Write-Host ("ReSkate : " + $(if ($games.Count) { "running from $($games -join ', ')" } else { 'not running' }))
    Write-Host ("relay   : " + $(if ($relays.Count) {
        ($relays | ForEach-Object { "pid $($_.ProcessId)" + $(if ($mine -and $mine.Id -eq $_.ProcessId) { ' (started by the watcher)' } else { ' (started by hand)' }) }) -join ', '
    } else { 'not running' }))
    Write-Host ("window  : " + $(if (Get-ShowWindow) { 'on (the output window opens minimized with the relay)' } else { 'off (no window; -Show shows the output)' }))
    if (Test-Path -LiteralPath $LogFile) { Write-Host '--- last lines'; Get-Content -LiteralPath $LogFile -Tail 8 }
    return
}

# One watcher only.
$mutex = New-Object Threading.Mutex($false, "Local\PopDoctorRelayWatch$Tag")
try { if (-not $mutex.WaitOne(0)) { Write-Host 'a watcher is already running'; return } }
catch [Threading.AbandonedMutexException] { }   # the last one was killed: the mutex is ours now

function Start-Relay([string]$gameDir) {
    $node = (Get-Command node.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $node) { Log 'node.exe is not on the PATH: the relay cannot be started'; return $null }
    if (-not (Test-Path -LiteralPath $Relay)) { Log "no relay at $Relay"; return $null }
    # -NoNewWindow: it shares this script's hidden console, so nothing shows and nothing takes the focus.
    # (The relay in a console window of its own was tried: the window takes the focus when it is made, however
    # it is made, and closing it would end the relay. So the window is a viewer of the log instead.)
    $p = Start-Process -FilePath $node -ArgumentList "`"$Relay`"" -WorkingDirectory (Split-Path $Relay -Parent) `
        -NoNewWindow -RedirectStandardOutput $RelayOut -RedirectStandardError $RelayErr -PassThru
    $null = $p.Handle
    @{ pid = $p.Id; started = $p.StartTime.ToString('o'); game = $gameDir } | ConvertTo-Json |
        Set-Content -LiteralPath $PidFile -Encoding utf8
    $window = Get-ShowWindow
    if ($window) { try { Open-Viewer 7 } catch { Log "the output window did not open: $($_.Exception.Message)" } }
    Log ("ReSkate is running from $gameDir : started the relay (pid $($p.Id))" + $(if ($window) { ', output window opened minimized' } else { '' }))
    $p
}

$ours      = Get-Recorded   # the relay this watcher runs (a Process), or $null
$other     = $null          # a relay somebody else started, while it lives
$oursSince = if ($ours) { $ours.StartTime } else { $null }
$goneSince = $null          # when the game was first seen gone
$quick     = 0              # relays in a row that died within 15 s of starting
$giveUp    = $false         # no more tries until the game restarts
Log ("watcher started (pid $PID); relay = $Relay" + $(if ($ours) { "; its relay is still up (pid $($ours.Id))" } else { '' }))

while ($true) {
    try {
        $games = @(Get-ReSkateDirs)

        if ($ours -and $ours.HasExited) {
            $lived = [int]((Get-Date) - $oursSince).TotalSeconds
            Log "the relay (pid $($ours.Id)) stopped after $lived s"
            if ($lived -lt 15) { $quick++ } else { $quick = 0 }
            $ours.Dispose(); $ours = $null
            Remove-Item -LiteralPath $PidFile -ErrorAction SilentlyContinue
        }
        if ($other -and $other.HasExited) {
            Log "the relay started by hand (pid $($other.Id)) is gone"
            $other.Dispose(); $other = $null
        }

        if ($games.Count) {
            $goneSince = $null
            if (-not $ours -and -not $other -and -not $giveUp) {
                $found = @(Get-Relays)   # @(): one CIM object alone has no Count
                if ($found.Count) {
                    $other = [Diagnostics.Process]::GetProcessById([int]$found[0].ProcessId)
                    Log "ReSkate is running; a relay started by hand is up (pid $($other.Id)), left alone"
                } elseif ($quick -ge 3) {
                    $giveUp = $true
                    Log "the relay died 3 times right after starting: no more tries until the game restarts. See $RelayErr"
                } else {
                    $ours = Start-Relay $games[0]
                    if ($ours) { $oursSince = Get-Date } else { $giveUp = $true }
                }
            }
        } else {
            $giveUp = $false; $quick = 0
            if ($other) { $other.Dispose(); $other = $null }   # not ours to stop
            if ($ours) {
                if (-not $goneSince) { $goneSince = Get-Date }
                elseif (((Get-Date) - $goneSince).TotalSeconds -ge $GraceSec) {
                    $id = $ours.Id
                    try { $ours.Kill() } catch { }
                    $ours.Dispose(); $ours = $null; $goneSince = $null
                    Remove-Item -LiteralPath $PidFile -ErrorAction SilentlyContinue
                    Close-Viewers
                    Log "ReSkate quit: stopped the relay (pid $id)"
                }
            }
        }
    } catch {
        Log "error: $($_.Exception.Message)"
    }
    Start-Sleep -Seconds $PollSec
}
