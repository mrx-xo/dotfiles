# Run in the interactive desktop via the mon-movie-* tasks, never directly over SSH.
param([ValidateSet('toggle','off','check','left','right')][string]$Action = 'toggle')
$ErrorActionPreference = 'Stop'
$state = Join-Path $env:LOCALAPPDATA 'MovieBlackout'
New-Item -ItemType Directory -Force $state | Out-Null
try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    Add-Type -Path (Join-Path $PSScriptRoot 'movie-blackout.cs') -ReferencedAssemblies System.Windows.Forms,System.Drawing
    [MovieBlackout.Controller]::Execute($Action, $state)
} catch {
    "$(Get-Date -Format o) [$Action] $_" | Add-Content (Join-Path $state 'error.log')
    Write-Error $_ -ErrorAction Continue
    exit 1
}
