<#
.SYNOPSIS
  Symlink dotfiles from this repo into their live Windows locations, and
  create the Emacs client shortcuts (the client starts the daemon if needed).
.NOTES
  Requires either Developer Mode ON (Settings > Privacy & security > For developers)
  or running this script as Administrator, so that symlinks can be created.
  Re-running is safe and idempotent.

  Run from the windows/ subdirectory of the monorepo (cd windows first); every
  path is derived from $PSScriptRoot, so shortcuts point at windows\... paths.

  Dependencies (install via scoop before running; missing ones are skipped
  with a warning rather than installed):
    scoop install emacs autohotkey starship glazewm kanata vcredist2022 syncthing
    scoop install FiraCode-NF FiraCode-NF-Mono Iosevka-NF-Mono CascadiaCode-NF   # fonts
    scoop install jellyfin-media-player   # desktop client for a Jellyfin server
  AutoHotkey is required for the Emacs global hotkeys (autohotkey\emacs.ahk).
  Starship + CascadiaCode-NF power the riced PowerShell prompt (powershell\).
  GlazeWM is the tiling window manager (config in glazewm\config.yaml).
  kanata provides home row mods (config in kanata\kanata.kbd); needs vcredist2022.
  Syncthing keeps ~/shared in sync across machines. This script only wires the
  autostart shortcut + creates ~/shared; each machine's Syncthing config (device
  identity, keys, the `shared` folder def, device pairing) is machine-local and
  NOT in the repo — set it up per machine via the GUI at http://127.0.0.1:8384
  (add the `shared` folder pointed at ~/shared with folder id `shared`, then pair).
#>

$ErrorActionPreference = "Stop"
$repo = $PSScriptRoot

# Map: repo file  ->  live location
$links = @{
    "$repo\emacs\.emacs.d\init.el"            = "$env:APPDATA\.emacs.d\init.el"
    "$repo\emacs\.emacs.d\early-init.el"      = "$env:APPDATA\.emacs.d\early-init.el"
    "$repo\windows-terminal\settings.json"    = "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"
    "$repo\powershell\Microsoft.PowerShell_profile.ps1" = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) "WindowsPowerShell\Microsoft.PowerShell_profile.ps1")
    "$repo\powershell\starship.toml"          = "$env:USERPROFILE\.config\starship.toml"
}

foreach ($target in $links.Keys) {
    $link = $links[$target]
    $dir  = Split-Path $link -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }

    # Back up an existing real file (not an existing symlink) before replacing it.
    if (Test-Path $link) {
        $item = Get-Item $link -Force
        if (-not $item.LinkType) {
            Copy-Item $link "$link.bak" -Force
            Write-Host "Backed up existing $link -> $link.bak" -ForegroundColor Yellow
        }
    }

    New-Item -ItemType SymbolicLink -Path $link -Target $target -Force | Out-Null
    Write-Host "Linked $link -> $target" -ForegroundColor Green
}

# Renaming a startup shortcut to "<name>.lnk.disabled" parks that autostart on
# purpose (GlazeWM lives like this today; kanata moved to a scheduled task). Every Startup shortcut
# below goes through this guard so a bootstrap re-run doesn't resurrect it.
# Re-enable by renaming the file back to .lnk and re-running bootstrap.
function Test-StartupDisabled([string]$lnkPath) {
    if (Test-Path "$lnkPath.disabled") {
        Write-Host "Skipping $(Split-Path $lnkPath -Leaf) (found .disabled twin; rename it back to re-enable)" -ForegroundColor Yellow
        return $true
    }
    return $false
}

# ---------------------------------------------------------------------------
# Emacs: one login launcher + a desktop client shortcut.
# Shortcuts can't be symlinked from the repo, so we (re)create them here.
# ---------------------------------------------------------------------------
# Prefer the scoop shims: they're stable across version bumps, whereas
# apps\emacs\current\bin drifts (the "current" junction and bin layout change
# between releases, leaving shortcuts pointing at a missing runemacs.exe).
$shims        = "$env:USERPROFILE\scoop\shims"
$emacsBin     = "$env:USERPROFILE\scoop\apps\emacs\current\bin"
$emacsclientw = if (Test-Path "$shims\emacsclientw.exe") { "$shims\emacsclientw.exe" } else { "$emacsBin\emacsclientw.exe" }
$emacsExe     = if (Test-Path "$shims\emacs.exe")        { "$shims\emacs.exe" }        else { "$emacsBin\emacs.exe" }

if (Test-Path $emacsclientw) {
    $ws = New-Object -ComObject WScript.Shell

    # Retire the old independent daemon launcher. Windows runs Startup entries
    # concurrently: the frame's -a "" can start a second daemon before this one
    # has opened its server socket. Keep only the frame launcher below.
    $startupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "Emacs Daemon.lnk"
    if (Test-Path -LiteralPath $startupLnk) {
        if (Test-Path -LiteralPath "$startupLnk.disabled") {
            Remove-Item -LiteralPath $startupLnk
        } else {
            Move-Item -LiteralPath $startupLnk -Destination "$startupLnk.disabled"
        }
        Write-Host "Retired duplicate daemon startup -> $startupLnk" -ForegroundColor Green
    }

    # Desktop launcher: open a frame, starting the daemon if it isn't running.
    # Arguments are stored literally here, so the empty -a "" survives (PowerShell
    # mangles it on the command line).
    $clientLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) "Emacs Client.lnk"
    $sc = $ws.CreateShortcut($clientLnk)
    $sc.TargetPath       = $emacsclientw
    $sc.Arguments        = '-c -a ""'
    $sc.WorkingDirectory = $env:USERPROFILE
    $sc.IconLocation     = "$emacsExe,0"
    $sc.Description       = "Open an Emacs frame (connects to daemon, starts it if needed)"
    $sc.Save()
    Write-Host "Created client shortcut  -> $clientLnk" -ForegroundColor Green

    # Sole Emacs login entry: -a "" starts the daemon if needed, then connects.
    $frameLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "Emacs Frame.lnk"
    if (-not (Test-StartupDisabled $frameLnk)) {
        $sc = $ws.CreateShortcut($frameLnk)
        $sc.TargetPath       = $emacsclientw
        $sc.Arguments        = '-c -a ""'
        $sc.WorkingDirectory = $env:USERPROFILE
        $sc.IconLocation     = "$emacsExe,0"
        $sc.Description       = "Open an Emacs frame on login (connects to daemon, starts it if needed)"
        $sc.Save()
        Write-Host "Created frame shortcut   -> $frameLnk" -ForegroundColor Green
    }
} else {
    Write-Host "Emacs not found at $emacsBin - skipping daemon/client shortcuts." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# Emacs global hotkeys (AutoHotkey) — autostart the .ahk on login.
# (Win+Shift+E open frame, Win+Shift+R restart; see autohotkey\emacs.ahk.)
# ---------------------------------------------------------------------------
# Use the scoop shim launcher (stable across versions); it dispatches to the
# right interpreter via the script's "#Requires AutoHotkey v2.0" directive.
# The version-pinned apps\autohotkey\current\v2\AutoHotkey64.exe path drifts.
$ahkExe    = if (Test-Path "$shims\AutoHotkey.exe") { "$shims\AutoHotkey.exe" } else { "$env:USERPROFILE\scoop\apps\autohotkey\current\v2\AutoHotkey64.exe" }
$ahkScript = "$repo\autohotkey\emacs.ahk"

if ((Test-Path $ahkExe) -and (Test-Path $ahkScript)) {
    $ws = New-Object -ComObject WScript.Shell
    $hotkeysLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "Emacs Hotkeys.lnk"
    if (-not (Test-StartupDisabled $hotkeysLnk)) {
        $sc = $ws.CreateShortcut($hotkeysLnk)
        $sc.TargetPath       = $ahkExe
        $sc.Arguments        = "`"$ahkScript`""
        $sc.WorkingDirectory = Split-Path $ahkScript -Parent
        $sc.Description       = "Emacs global hotkeys (AutoHotkey)"
        $sc.Save()
        Write-Host "Created hotkeys shortcut  -> $hotkeysLnk" -ForegroundColor Green
    }
} else {
    Write-Host "AutoHotkey or emacs.ahk not found - skipping hotkeys shortcut." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# GlazeWM fullscreen auto-pause (AutoHotkey) — autostart on login.
# Pauses GlazeWM whenever a fullscreen app (game / video) is focused, so it
# stops fighting borderless-fullscreen games. No per-game ignore list needed;
# see autohotkey\glaze-game-pause.ahk for the why.
# ---------------------------------------------------------------------------
$gamePauseScript = "$repo\autohotkey\glaze-game-pause.ahk"

if ((Test-Path $ahkExe) -and (Test-Path $gamePauseScript)) {
    $ws = New-Object -ComObject WScript.Shell
    $gamePauseLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "GlazeWM Game Pause.lnk"
    if (-not (Test-StartupDisabled $gamePauseLnk)) {
        $sc = $ws.CreateShortcut($gamePauseLnk)
        $sc.TargetPath       = $ahkExe
        $sc.Arguments        = "`"$gamePauseScript`""
        $sc.WorkingDirectory = Split-Path $gamePauseScript -Parent
        $sc.Description       = "Auto-pause GlazeWM while a fullscreen app is focused"
        $sc.Save()
        Write-Host "Created game-pause shortcut -> $gamePauseLnk" -ForegroundColor Green
    }
} else {
    Write-Host "AutoHotkey or glaze-game-pause.ahk not found - skipping game-pause shortcut." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# FluidVoice glue (AutoHotkey) — autostart on login.
# Two Windows 0.0.10 workarounds: keeps the dictation overlay on top
# (altic-dev/FluidVoice#996, it lands behind apps on multi-monitor) and
# bridges dictation into Emacs without the clipboard race. No hotkeys; see
# autohotkey\fluidvoice.ahk. Drop this block once upstream fixes both.
# ---------------------------------------------------------------------------
$fluidScript = "$repo\autohotkey\fluidvoice.ahk"

if ((Test-Path $ahkExe) -and (Test-Path $fluidScript)) {
    $ws = New-Object -ComObject WScript.Shell
    $fluidLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "FluidVoice.lnk"
    if (-not (Test-StartupDisabled $fluidLnk)) {
        $sc = $ws.CreateShortcut($fluidLnk)
        $sc.TargetPath       = $ahkExe
        $sc.Arguments        = "`"$fluidScript`""
        $sc.WorkingDirectory = Split-Path $fluidScript -Parent
        $sc.Description       = "FluidVoice glue: overlay on top, dictation into Emacs"
        $sc.Save()
        Write-Host "Created FluidVoice shortcut -> $fluidLnk" -ForegroundColor Green
    }
} else {
    Write-Host "AutoHotkey or fluidvoice.ahk not found - skipping FluidVoice shortcut." -ForegroundColor Yellow
}

# skate. via Steam with AutoHotkey out of the way (EA Anticheat) - Desktop shortcut.
# scripts\skate-steam.ps1 does ahk off -> Steam -> wait for the game to exit -> ahk on.
# Runs through run-hidden.vbs so no console flashes; ReSkate is unaffected.
# ---------------------------------------------------------------------------
$skateScript = "$repo\scripts\skate-steam.ps1"
$skateIcon   = "${env:ProgramFiles(x86)}\Steam\steamapps\common\Skate\Skate.exe"

if (Test-Path $skateIcon) {
    $ws = New-Object -ComObject WScript.Shell
    $skateLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) "skate. (Steam).lnk"
    $sc = $ws.CreateShortcut($skateLnk)
    $sc.TargetPath       = "$env:SystemRoot\System32\wscript.exe"
    $sc.Arguments        = "`"$repo\scripts\run-hidden.vbs`" powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$skateScript`""
    $sc.WorkingDirectory = "$repo\scripts"
    $sc.IconLocation     = "$skateIcon,0"
    $sc.Description      = "skate. through Steam; AutoHotkey off while the game runs, restored after it exits"
    $sc.Save()
    Write-Host "Created skate. shortcut -> $skateLnk" -ForegroundColor Green
} else {
    Write-Host "Steam skate. not installed - skipping skate. shortcut." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# Pop Doctor relay watcher - autostart on login.
# scripts\pop-doctor-relay-watch.ps1 starts the Pop Doctor relay (hidden) when
# ReSkate's Skate.exe appears and stops it when the game quits, whichever way
# the game was started (AIDOS, the launcher menu, a shortcut, the dev copy).
# Runs through run-hidden.vbs so no console shows.
# ---------------------------------------------------------------------------
$relayWatchScript = "$repo\scripts\pop-doctor-relay-watch.ps1"
$relayScript      = Join-Path ([Environment]::GetFolderPath('Desktop')) "Pop_Doctor_Relay\pop-doctor-relay.mjs"

if (Test-Path $relayScript) {
    $ws = New-Object -ComObject WScript.Shell
    $relayWatchLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "Pop Doctor Relay Watch.lnk"
    if (-not (Test-StartupDisabled $relayWatchLnk)) {
        $sc = $ws.CreateShortcut($relayWatchLnk)
        $sc.TargetPath       = "$env:SystemRoot\System32\wscript.exe"
        $sc.Arguments        = "`"$repo\scripts\run-hidden.vbs`" powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$relayWatchScript`""
        $sc.WorkingDirectory = "$repo\scripts"
        $sc.Description      = "Starts the Pop Doctor relay when ReSkate runs, stops it when the game quits"
        $sc.Save()
        Write-Host "Created relay watcher shortcut -> $relayWatchLnk" -ForegroundColor Green
    }

    # The relay runs with no window; this Desktop shortcut shows its output live when wanted.
    $relayShowLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) "Pop Doctor relay output.lnk"
    $sc = $ws.CreateShortcut($relayShowLnk)
    $sc.TargetPath       = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $sc.Arguments        = "-NoProfile -ExecutionPolicy Bypass -File `"$relayWatchScript`" -Show"
    $sc.WorkingDirectory = "$repo\scripts"
    $sc.Description      = "Shows the Pop Doctor relay's output live; closing it does not stop the relay"
    $sc.Save()
    Write-Host "Created relay output shortcut -> $relayShowLnk" -ForegroundColor Green
} else {
    Write-Host "Pop Doctor relay not on the Desktop - skipping relay watcher shortcut." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# OBS Skate clip hotkey (AutoHotkey) — autostart on login.
# Win+Shift+O launches OBS armed for Skate (Skate profile/scene + replay buffer,
# minimized to tray); tap F10 after a trick to save the last 5 min to
# ~\Videos\Skate. Thin AHK wrapper -> scripts\obs-skate-arm.ps1 (the launcher).
# ---------------------------------------------------------------------------
$obsSkateScript = "$repo\autohotkey\obs-skate.ahk"

if ((Test-Path $ahkExe) -and (Test-Path $obsSkateScript)) {
    $ws = New-Object -ComObject WScript.Shell
    $obsSkateLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "OBS Skate Hotkey.lnk"
    if (-not (Test-StartupDisabled $obsSkateLnk)) {
        $sc = $ws.CreateShortcut($obsSkateLnk)
        $sc.TargetPath       = $ahkExe
        $sc.Arguments        = "`"$obsSkateScript`""
        $sc.WorkingDirectory = Split-Path $obsSkateScript -Parent
        $sc.Description       = "OBS Skate clip hotkey (Win+Shift+O: launch OBS + arm replay buffer)"
        $sc.Save()
        Write-Host "Created obs-skate shortcut -> $obsSkateLnk" -ForegroundColor Green
    }
} else {
    Write-Host "AutoHotkey or obs-skate.ahk not found - skipping obs-skate hotkey shortcut." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# OBS: restore the Skate profile + scene collection from the repo snapshot
# (obs\) if they're missing. Copy-if-missing so we never clobber a live config
# OBS is actively rewriting. OBS must have run once to create its config dir.
# The "Game Audio" device GUID is machine-specific — re-pick it in OBS on a new
# box (see obs\README.md).
# ---------------------------------------------------------------------------
$obsRoot    = "$env:APPDATA\obs-studio"
$obsProfile = "$obsRoot\basic\profiles\Skate"
$obsScene   = "$obsRoot\basic\scenes\Skate.json"
if (Test-Path $obsRoot) {
    if (-not (Test-Path $obsProfile)) {
        New-Item -ItemType Directory -Force -Path $obsProfile | Out-Null
        Copy-Item "$repo\obs\profiles\Skate\*" $obsProfile -Force
        Write-Host "Restored OBS Skate profile from repo snapshot" -ForegroundColor Green
    }
    if (-not (Test-Path $obsScene)) {
        Copy-Item "$repo\obs\scenes\Skate.json" $obsScene -Force
        Write-Host "Restored OBS Skate scene collection from repo snapshot" -ForegroundColor Green
    }
} else {
    Write-Host "OBS config dir not found - launch OBS once, then re-run bootstrap to restore the Skate profile/scene." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# OBS: enable obs-websocket so the F10 save-replay hotkey can drive
# SaveReplayBuffer (OBS's own raw-key hotkey didn't fire reliably; we trigger the
# save over the websocket from scripts\obs-save-replay.ps1 instead). The config is
# machine-local — it holds an auto-generated password, so it's NOT symlinked from
# the repo and never committed; we only flip server_enabled on (auth stays on).
# OBS must have run once to create the file; otherwise re-run bootstrap after.
# ---------------------------------------------------------------------------
$obsWsCfg = "$env:APPDATA\obs-studio\plugin_config\obs-websocket\config.json"
if (Test-Path $obsWsCfg) {
    try {
        $j = Get-Content $obsWsCfg -Raw | ConvertFrom-Json
        if (-not $j.server_enabled) {
            $j.server_enabled = $true
            ($j | ConvertTo-Json) | Set-Content $obsWsCfg -Encoding UTF8
            Write-Host "Enabled obs-websocket server (127.0.0.1:$($j.server_port))" -ForegroundColor Green
        } else {
            Write-Host "obs-websocket already enabled (127.0.0.1:$($j.server_port))" -ForegroundColor Green
        }
    } catch {
        Write-Host "Could not patch obs-websocket config ($obsWsCfg): $_" -ForegroundColor Yellow
    }
} else {
    Write-Host "obs-websocket config not found - launch OBS once, then re-run bootstrap to enable the F10 save hotkey." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# GlazeWM tiling WM — Windows port of yabai/skhd.
#
# We used to run komorebi + whkd here, but komorebi's AF_UNIX IPC is broken on
# this machine (komorebic connect() -> os error 10022 / WSAEINVAL on Win11 25H2),
# which killed every hotkey. GlazeWM uses a localhost WebSocket/TCP IPC instead,
# sidestepping that whole class of Windows AF_UNIX breakage. It also has a
# built-in keybind engine, so whkd is no longer needed.
#
# Developer Mode is off, so rather than symlink config.yaml into ~/.glzr we launch
# `glazewm start --config <repo file>`. No admin, and it never goes stale on save.
# ---------------------------------------------------------------------------

# Clean up the old komorebi wiring if it's still around (idempotent).
foreach ($v in "KOMOREBI_CONFIG_HOME", "WHKD_CONFIG_HOME") {
    if ([Environment]::GetEnvironmentVariable($v, "User")) {
        [Environment]::SetEnvironmentVariable($v, $null, "User")
        Write-Host "Removed stale env var $v" -ForegroundColor Yellow
    }
}
$oldKomorebiLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "komorebi.lnk"
if (Test-Path $oldKomorebiLnk) {
    Remove-Item $oldKomorebiLnk -Force
    Write-Host "Removed stale startup shortcut -> $oldKomorebiLnk" -ForegroundColor Yellow
}

$glazewm   = "$env:USERPROFILE\scoop\shims\glazewm.exe"
$glazeConf = "$repo\glazewm\config.yaml"

# Console apps (glazewm, kanata, syncthing) are launched through run-hidden.vbs:
# WindowStyle=7 on the .lnk is ignored when Windows Terminal is the default
# console host, so each one used to boot into a visible empty terminal that
# GlazeWM then tiled. wscript + the VBS launches them with no window at all.
$wscript   = "$env:WINDIR\System32\wscript.exe"
$runHidden = "$repo\scripts\run-hidden.vbs"

if (Test-Path $glazewm) {
    $ws = New-Object -ComObject WScript.Shell
    $glazeLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "GlazeWM.lnk"
    if (-not (Test-StartupDisabled $glazeLnk)) {
        $sc = $ws.CreateShortcut($glazeLnk)
        $sc.TargetPath       = $wscript
        $sc.Arguments        = "`"$runHidden`" `"$glazewm`" start --config `"$glazeConf`""
        $sc.WorkingDirectory = $env:USERPROFILE
        $sc.IconLocation     = "$glazewm,0"
        $sc.Description       = "Start GlazeWM tiling WM on login, hidden (config from dotfiles repo)"
        $sc.Save()
        Write-Host "Created startup shortcut -> $glazeLnk" -ForegroundColor Green
    }
} else {
    Write-Host "GlazeWM not found (scoop install glazewm) - skipping autostart." -ForegroundColor Yellow
}

# Free up Win+L so GlazeWM can bind Super+l (focus right). Win+L (lock) is OS-
# reserved and unblockable until lock-workstation is disabled. This is a per-user
# policy, but the Policies key is ACL-locked, so the write needs admin. Trade-off:
# the machine can no longer be locked (sleep / sign out instead). Reverse: set to 0.
try {
    $polPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\System"
    if (-not (Test-Path $polPath)) { New-Item -Path $polPath -Force | Out-Null }
    New-ItemProperty -Path $polPath -Name "DisableLockWorkstation" -Value 1 -PropertyType DWord -Force | Out-Null
    Write-Host "Set DisableLockWorkstation = 1 (frees Win+L for GlazeWM)" -ForegroundColor Green
} catch {
    Write-Host "Could not set DisableLockWorkstation (needs admin). Run bootstrap elevated, or set HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\System\DisableLockWorkstation = 1 (DWORD) manually." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# kanata — home row mods (Ctrl/Alt/Super/Shift on a s d f / j k l ;).
# Mirrors the CASG layout from the programmable keyboard. Runs as the
# elevated "kanata" scheduled task (scripts\kanata-ctl.ps1 install), not a
# login shortcut: unelevated, kanata cannot deliver a key-up to an elevated
# window, so a held home-row Super sticks and every key becomes Win+key.
# Registering needs an elevated bootstrap; otherwise this step only warns.
# Escape hatch: Win+Shift+K / tray menu in autohotkey\kanata-hatch.ahk.
# ---------------------------------------------------------------------------
$kanata    = "$env:USERPROFILE\scoop\shims\kanata.exe"
$kanataCtl = "$repo\scripts\kanata-ctl.ps1"

if (Test-Path $kanata) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($isAdmin) {
        & $kanataCtl install | ForEach-Object { Write-Host $_ -ForegroundColor Green }
    } else {
        Write-Host "Not elevated - skipping the kanata task. Run elevated: scripts\kanata-ctl.ps1 install" -ForegroundColor Yellow
    }
} else {
    Write-Host "kanata not found (scoop install kanata vcredist2022) - skipping autostart." -ForegroundColor Yellow
}

# kanata escape hatch (AutoHotkey) — autostart on login. Win+Shift+K and a
# tray menu item toggle the kanata task; see autohotkey\kanata-hatch.ahk.
$hatchScript = "$repo\autohotkey\kanata-hatch.ahk"

if ((Test-Path $ahkExe) -and (Test-Path $hatchScript)) {
    $ws = New-Object -ComObject WScript.Shell
    $hatchLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "kanata Hatch.lnk"
    if (-not (Test-StartupDisabled $hatchLnk)) {
        $sc = $ws.CreateShortcut($hatchLnk)
        $sc.TargetPath       = $ahkExe
        $sc.Arguments        = "`"$hatchScript`""
        $sc.WorkingDirectory = Split-Path $hatchScript -Parent
        $sc.Description       = "kanata escape hatch: Win+Shift+K / tray toggles the kanata task"
        $sc.Save()
        Write-Host "Created kanata-hatch shortcut -> $hatchLnk" -ForegroundColor Green
    }
} else {
    Write-Host "AutoHotkey or kanata-hatch.ahk not found - skipping hatch shortcut." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# Syncthing — background file sync for ~/shared across machines. The scoop shim
# injects `--home <scoop persist>\config --no-upgrade`, so config + device
# identity live in scoop's persist dir (machine-local, contains keys — never
# committed). We only wire the login autostart and ensure ~/shared exists; the
# `shared` folder + device pairing are set up per machine via the GUI
# (http://127.0.0.1:8384). `serve --no-browser` runs it windowless with no
# browser popup on login (also set startBrowser=false in its config).
# ---------------------------------------------------------------------------
$shared = "$env:USERPROFILE\shared"
if (-not (Test-Path $shared)) {
    New-Item -ItemType Directory -Force -Path $shared | Out-Null
    Write-Host "Created $shared" -ForegroundColor Green
}

$syncthing = "$env:USERPROFILE\scoop\shims\syncthing.exe"

if (Test-Path $syncthing) {
    $ws = New-Object -ComObject WScript.Shell
    $syncthingLnk = Join-Path ([Environment]::GetFolderPath('Startup')) "Syncthing.lnk"
    if (-not (Test-StartupDisabled $syncthingLnk)) {
        $sc = $ws.CreateShortcut($syncthingLnk)
        $sc.TargetPath       = $wscript
        # --no-console detaches syncthing's own console too (belt and suspenders)
        $sc.Arguments        = "`"$runHidden`" `"$syncthing`" serve --no-browser --no-console"
        $sc.WorkingDirectory = $env:USERPROFILE
        $sc.IconLocation     = "$syncthing,0"
        $sc.Description       = "Start Syncthing (background sync for ~/shared) on login, hidden"
        $sc.Save()
        Write-Host "Created startup shortcut -> $syncthingLnk" -ForegroundColor Green
    }
} else {
    Write-Host "Syncthing not found (scoop install syncthing) - skipping autostart." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# Machine identity (fleet-wide convention, see machines/ in the repo root).
# ~/.config/machine-id is the source of truth read by `whereami` and agents
# landing here over SSH (which get Git Bash, where $HOME/.config resolves).
# MACHINE_ID is also set as a user env var so PowerShell sessions see it.
# ---------------------------------------------------------------------------
$configDir = "$env:USERPROFILE\.config"
if (-not (Test-Path $configDir)) { New-Item -ItemType Directory -Force -Path $configDir | Out-Null }
$machineIdFile = "$configDir\machine-id"
if (-not (Test-Path $machineIdFile)) {
    # -NoNewline + ASCII: Git Bash `cat` chokes on BOM/CRLF from Set-Content defaults
    [System.IO.File]::WriteAllText($machineIdFile, "vengeance`n", [System.Text.Encoding]::ASCII)
    Write-Host "Wrote $machineIdFile (vengeance)" -ForegroundColor Green
}
[Environment]::SetEnvironmentVariable("MACHINE_ID", "vengeance", "User")

Write-Host "`nDone. Your live configs now point at the repo." -ForegroundColor Cyan
