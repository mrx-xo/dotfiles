# Run in Windows PowerShell 5.1; compiles but never creates an overlay.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$source = Get-Content (Join-Path $PSScriptRoot '..\movie-blackout.cs') -Raw
$source += @'
namespace MovieBlackoutTests {
 public static class Races {
  public static void Run(string directory) {
   var control = new MovieBlackout.Coordinator("Local\\MovieBlackoutTest-"+System.Guid.NewGuid().ToString("N"), directory);
   System.IO.File.WriteAllText(System.IO.Path.Combine(directory,"status.txt"),
    "active; target=test; visible=True; movieStillForeground=True; pid=0");
   using(var migration=control.Begin("toggle")) {
    if(migration!=null || !System.IO.File.Exists(System.IO.Path.Combine(directory,"stop")))
     throw new System.Exception("First toggle must dismiss the temporary overlay");
   }
   System.IO.File.Delete(System.IO.Path.Combine(directory,"status.txt"));
   for(int i=0;i<20;i++) {
    using(var session=control.Begin("toggle")) {
     if(session==null) throw new System.Exception("Initial toggle must own overlay");
     System.Exception error=null;
     var t=new System.Threading.Thread(delegate() {
      try { using(var other=control.Begin(i%2==0 ? "off" : "toggle")) {
       if(other!=null) throw new System.Exception("Second command created another owner");
      }} catch(System.Exception ex) { error=ex; }
     });
     t.Start(); t.Join();
     if(error!=null) throw error;
     if(!session.Stop.WaitOne(0)) throw new System.Exception("Restore signal lost");
    }
   }
   using(var absent=control.Begin("off")) {
    if(absent!=null) throw new System.Exception("Idle restore created overlay");
   }
  }
  public static void Named(string directory) {
   var control = new MovieBlackout.Coordinator("Local\\MovieBlackoutTest-"+System.Guid.NewGuid().ToString("N"), directory);
   using(var first=control.Begin("left")) {
    if(first==null) throw new System.Exception("Named cover with no owner must own overlay");
   }
   var live=control.Begin("toggle");
   MovieBlackout.Session replacement=null; System.Exception error=null;
   var t=new System.Threading.Thread(delegate() {
    try { replacement=control.Begin("right"); } catch(System.Exception ex) { error=ex; }
   });
   t.Start();
   bool signalled=live.Stop.WaitOne(3000);
   live.Dispose();
   t.Join();
   if(!signalled) throw new System.Exception("Named cover did not signal the live owner");
   if(error!=null) throw error;
   if(replacement==null) throw new System.Exception("Named cover must replace the live owner, not dismiss");
   replacement.Dispose();
  }
 }
}
'@
Add-Type -TypeDefinition $source -ReferencedAssemblies System.Windows.Forms,System.Drawing
function Screen($name, $x) { New-Object MovieBlackout.DisplayInfo($name, (New-Object Drawing.Rectangle($x,0,2560,1440))) }
function Player($screen, $x) { New-Object MovieBlackout.PlayerInfo([IntPtr]42, $screen, (New-Object Drawing.Rectangle($x,0,2560,1440))) }
function Equal($actual, $expected, $why) { if ($actual -ne $expected) { throw "$why : expected $expected, got $actual" } }
function Refuses($screens, $players, $why) {
    try { [MovieBlackout.Policy]::Target($screens, $players) | Out-Null }
    catch { Write-Output "PASS $why"; return }
    throw "Did not refuse $why"
}
$a=Screen 'a' 0; $b=Screen 'b' 2560
$p=Player 'b' 2560
Equal ([MovieBlackout.Policy]::Target(@($a,$b),@($p)).Name) 'a' 'cover other display'
Equal ([MovieBlackout.Policy]::Target(@($b,$a),@((Player 'a' 0))).Name) 'b' 'movie on primary'
Refuses @($a) @($p) 'one display'
Refuses @($a,$b) @() 'missing player'
Refuses @($a,$b) @($p,$p) 'ambiguous players'
Refuses @($a,$b) @((Player 'b' 1280)) 'player spans displays'
Refuses @($a,$b) @((Player 'missing' 2560)) 'unknown player display'
Equal ([MovieBlackout.Policy]::Keep(@($a,$b),@($b,$a),@($p),[IntPtr]42,'b')) $true 'enumeration order irrelevant'
Equal ([MovieBlackout.Policy]::Keep(@($a,$b),@($a),@($p),[IntPtr]42,'b')) $false 'disconnect restores'
Equal ([MovieBlackout.Policy]::Keep(@($a,$b),@($a,(Screen 'b' -2560)),@($p),[IntPtr]42,'b')) $false 'layout change restores'
Equal ([MovieBlackout.Policy]::Keep(@($a,$b),@($a,$b),@(),[IntPtr]42,'b')) $false 'closed or minimized player restores'
Equal ([MovieBlackout.Policy]::Keep(@($a,$b),@($a,$b),@((Player 'a' 0)),[IntPtr]42,'b')) $false 'moving movie restores'
Equal ([MovieBlackout.Policy]::Keep(@($a,$b),@($a,$b),@($p),[IntPtr]99,'b')) $false 'replacement window restores'
$l=Screen 'l' 0; $r=Screen 'r' 2560
Equal ([MovieBlackout.Policy]::Named(@($r,$l),'left').Name) 'l' 'left picks smallest X'
Equal ([MovieBlackout.Policy]::Named(@($l,$r),'right').Name) 'r' 'right picks largest X'
Equal ([MovieBlackout.Policy]::Named(@($a),'left').Name) 'a' 'one screen, left'
Equal ([MovieBlackout.Policy]::Named(@($a),'right').Name) 'a' 'one screen, right'
try { [MovieBlackout.Policy]::Named(@(),'left') | Out-Null; throw 'no throw' }
catch { if ($_.Exception.GetBaseException().Message -ne 'No display to cover.') { throw "empty: $_" } ; Write-Output 'PASS no display to cover' }
Equal ([MovieBlackout.Policy]::KeepNamed(@($a,$b),@($b,$a))) $true 'named: order irrelevant'
Equal ([MovieBlackout.Policy]::KeepNamed(@($a,$b),@($a,(Screen 'b' -2560)))) $false 'named: bound change'
Equal ([MovieBlackout.Policy]::KeepNamed(@($a,$b),@($a))) $false 'named: screen gone'
$name='Local\MovieBlackoutTest-'+[Guid]::NewGuid().ToString('N')
Equal ([MovieBlackout.Controller]::RequestStop($name,0)) $false 'off without owner is harmless'
$event=New-Object Threading.EventWaitHandle($false,[Threading.EventResetMode]::ManualReset,$name)
try {
 Equal ([MovieBlackout.Controller]::RequestStop($name,0)) $true 'another invocation signals owner'
 Equal ($event.WaitOne(0)) $true 'stop reaches owner'
} finally { $event.Dispose() }
Write-Output 'PASS all movie blackout policy and stop-signal tests; no windows opened'

$dir=Join-Path $env:TEMP ('movie-blackout-test-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $dir | Out-Null
try { [MovieBlackoutTests.Races]::Run($dir) }
finally { Remove-Item $dir -Recurse -Force }
Write-Output 'PASS concurrent toggle/off ownership and stop delivery'
$dir=Join-Path $env:TEMP ('movie-blackout-test-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $dir | Out-Null
try { [MovieBlackoutTests.Races]::Named($dir) }
finally { Remove-Item $dir -Recurse -Force }
Write-Output 'PASS named cover replaces a live owner'
