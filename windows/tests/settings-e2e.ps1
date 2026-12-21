# Clicks every control on Stats' Settings tab and checks that it really works:
# the setting is saved to config.ini AND its effect shows (window moves, strip
# stays, shortcut is held or freed, registry value appears...). Each change is
# undone again, and config.ini is restored from a backup at the end.
#
# It never moves the mouse or types: it finds controls through the dashboard's
# test hook (message "StatsDumpHits" -> %TEMP%\stats-hits.json) and posts
# clicks to Stats' own windows, so you can keep working while it runs.
#
#   powershell -ExecutionPolicy Bypass -File windows\tests\settings-e2e.ps1
#   ... -Exe path\to\stats.exe     start this build if Stats is not running
#
# Exit code 0 when every control passes.

param([string]$Exe = "$env:LOCALAPPDATA\Programs\Stats\stats.exe")

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System; using System.Text; using System.Runtime.InteropServices;
public static class E2E {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowW(string c, string t);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern uint RegisterWindowMessageW(string s);
  [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern IntPtr SendMessageTimeoutW(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint t, out IntPtr r);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
  [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr h, int id);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassNameW(IntPtr h, StringBuilder b, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder b, int n);
  public static IntPtr Find(string cls) { return FindWindowW(cls, null); }
  // A visible dialog box (#32770) belonging to process `pid`.
  public static IntPtr Dialog(uint pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p != pid || !IsWindowVisible(h)) return true;
      var b = new StringBuilder(64); GetClassNameW(h, b, 64);
      if (b.ToString() == "#32770") { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found;
  }
  // Titles of all visible top-level windows (to find Notepad with a file).
  public static string Titles() {
    var all = new StringBuilder();
    EnumWindows((h, l) => {
      if (!IsWindowVisible(h)) return true;
      var b = new StringBuilder(256); GetWindowTextW(h, b, 256);
      if (b.Length > 0) all.Append(b.ToString()).Append('\n');
      return true;
    }, IntPtr.Zero);
    return all.ToString();
  }
}
"@
[E2E]::SetProcessDPIAware() | Out-Null

$cfg = "$env:APPDATA\Stats\config.ini"
$hitsFile = Join-Path $env:TEMP 'stats-hits.json'
$dumpMsg = [E2E]::RegisterWindowMessageW('StatsDumpHits')
$results = New-Object System.Collections.Generic.List[object]

function Note($name, $ok, $detail) {
    $results.Add([pscustomobject]@{ Control = $name; Result = $(if ($ok -eq $null) { 'SKIP' } elseif ($ok) { 'PASS' } else { 'FAIL' }); Detail = $detail })
    $mark = if ($ok -eq $null) { 'SKIP' } elseif ($ok) { 'PASS' } else { 'FAIL' }
    Write-Host ("  {0,-4} {1,-34} {2}" -f $mark, $name, $detail)
}

function Config() {
    $map = @{}
    foreach ($line in [IO.File]::ReadAllLines($cfg)) {
        if ($line -match '^\s*([a-z0-9-]+)\s*=\s*(.*?)\s*$') { $map[$Matches[1]] = $Matches[2] }
    }
    $map
}
function Set-Key($key, $value) {
    $text = [IO.File]::ReadAllText($cfg)
    $text = [regex]::Replace($text, "(?m)^$([regex]::Escape($key))\s*=.*$", "$key = $value")
    [IO.File]::WriteAllText($cfg, $text, (New-Object Text.UTF8Encoding $false))
    Start-Sleep -Milliseconds 2600   # Stats reloads config.ini every 2 s
}

function Win($c) { [E2E]::Find("StatsForWindows$c") }
function Rect($h) { $r = New-Object E2E+RECT; [E2E]::GetWindowRect($h, [ref]$r) | Out-Null; $r }
function Visible($c) { [E2E]::IsWindowVisible((Win $c)) }
function Alive() { [bool](Get-Process stats -ErrorAction SilentlyContinue) }
function Post($c, $msg, $w, $l) { [E2E]::PostMessageW((Win $c), $msg, [IntPtr]$w, [IntPtr]$l) | Out-Null }
function Key($vk) { Post 'Dashboard' 0x100 $vk 0; Start-Sleep -Milliseconds 250 }

function Open-Settings() {
    if (-not ((Visible 'Dashboard') -and (Dump).tab -eq 'Settings')) {
        Post 'Main' 0x312 3 0          # WM_HOTKEY id 3 = Settings
        Start-Sleep -Milliseconds 700
    }
}
function Dump() {
    Remove-Item $hitsFile -ErrorAction SilentlyContinue
    $r = [IntPtr]::Zero
    [E2E]::SendMessageTimeoutW((Win 'Dashboard'), $dumpMsg, [IntPtr]::Zero, [IntPtr]::Zero, 2, 3000, [ref]$r) | Out-Null
    if (-not (Test-Path $hitsFile)) { throw 'the dashboard did not answer the test hook (is this build older than the hook?)' }
    Get-Content $hitsFile -Raw | ConvertFrom-Json
}
# Press a scroll key and wait until the dashboard has really moved. A key we
# post can still be queued when our (sent) dump message is answered, so
# reading the scroll once can see the old position.
function Scroll-Key($vk) {
    $before = (Dump).scroll
    Key $vk
    for ($i = 0; $i -lt 10; $i++) {
        $now = (Dump).scroll
        if ($now -ne $before) { return $now }
        Start-Sleep -Milliseconds 150
    }
    $before
}
# Scroll until a control whose id matches is fully on screen; returns the hit.
# Pages overlap by a tenth of the window, more than any control is tall, so
# every control is fully visible on some page.
function Find-Hit($pattern) {
    Open-Settings
    $match = { param($d) $d.hits | Where-Object { $_.id -like $pattern -and $_.t -ge 0 -and $_.b -le $d.height } | Select-Object -First 1 }
    $hit = & $match (Dump)
    if ($hit) { return $hit }
    if ((Dump).scroll -ne 0) { Scroll-Key 0x24 | Out-Null }   # Home
    for ($i = 0; $i -lt 30; $i++) {
        $d = Dump
        $hit = & $match $d
        if ($hit) { return $hit }
        if ((Scroll-Key 0x22) -eq $d.scroll) { break }        # Page Down, until the end
    }
    $null
}
function Click($pattern) {
    $hit = Find-Hit $pattern
    if (-not $hit) { return $false }
    $x = [int](($hit.l + $hit.r) / 2); $y = [int](($hit.t + $hit.b) / 2)
    $l = ($y -shl 16) -bor ($x -band 0xFFFF)
    foreach ($m in 0x200, 0x201, 0x202) { Post 'Dashboard' $m 0 $l }
    Start-Sleep -Milliseconds 600
    $true
}

# Is a shortcut free (not held by Stats)? We try to take it ourselves.
function Hotkey-Free([uint32]$mods, [uint32]$vk) {
    $free = [E2E]::RegisterHotKey([IntPtr]::Zero, 0xBEEF, $mods, $vk)
    if ($free) { [E2E]::UnregisterHotKey([IntPtr]::Zero, 0xBEEF) | Out-Null }
    $free
}

# ---------------------------------------------------------------- setup
if (-not (Alive)) {
    if (-not (Test-Path $Exe)) { throw "Stats is not running and $Exe does not exist" }
    Start-Process $Exe; Start-Sleep 4
}
$stats = Get-Process stats | Select-Object -First 1
$backup = "$cfg.e2e-backup"
Copy-Item $cfg $backup -Force
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$autostartBefore = [bool](Get-ItemProperty $runKey -Name Stats -ErrorAction SilentlyContinue)
$work = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
Write-Host "Stats $($stats.Id); config backed up to $backup"
# Open every card and pin the readings so their width can be watched.
Set-Key 'collapsed-sections' ''
Set-Key 'bar-visible' 'true'

try {
    # ------------------------------------------------------- tabs and cards
    Open-Settings
    Note 'Settings tab (shortcut)' ((Dump).tab -eq 'Settings') 'opened by the settings shortcut'
    if (Click 'Control(Tab(Overview))') { Note 'Tab: Overview' ((Dump).tab -eq 'Overview') 'switched' } else { Note 'Tab: Overview' $false 'not found' }
    # Find-Hit reopens Settings first, so this checks a click on the tab
    # you are already on keeps you there.
    if (Click 'Control(Tab(Settings))') { Note 'Tab: Settings' ((Dump).tab -eq 'Settings') 'stays on Settings when clicked again' }
    # The gear toggles: Settings -> Overview. (Clicked directly: Find-Hit
    # would reopen Settings.)
    $gear = (Dump).hits | Where-Object id -eq 'Control(Gear)' | Select-Object -First 1
    if ($gear) {
        $l = ([int](($gear.t + $gear.b) / 2) -shl 16) -bor [int](($gear.l + $gear.r) / 2)
        foreach ($m in 0x200, 0x201, 0x202) { Post 'Dashboard' $m 0 $l }
        Start-Sleep -Milliseconds 500
        Note 'Gear' ((Dump).tab -eq 'Overview') "Settings -> $((Dump).tab)"
    } else { Note 'Gear' $false 'not found' }

    if (Click 'Section(set-levels)') {
        $folded = (Config)['collapsed-sections'] -match 'set-levels'
        Click 'Section(set-levels)' | Out-Null
        $open = (Config)['collapsed-sections'] -notmatch 'set-levels'
        Note 'Fold a card' ($folded -and $open) "folded=$folded unfolded=$open (collapsed-sections)"
    }

    # ------------------------------------------------------- position
    $original = (Config)['bar-position']
    foreach ($p in 'Left', 'Right', 'Top') {
        if (-not (Click "Control(Position($p))")) { Note "Position: $p" $false 'not found'; continue }
        Start-Sleep -Milliseconds 400
        $saved = (Config)['bar-position']
        $r = Rect (Win 'Line'); $w = $r.R - $r.L; $h = $r.B - $r.T
        $placed = switch ($p) {
            'Left'  { $r.L -eq $work.Left -and $h -gt $w }
            'Right' { $r.R -eq $work.Right -and $h -gt $w }
            'Top'   { $r.T -eq $work.Top -and $w -gt $h -and [math]::Abs(($r.L + $r.R) / 2 - ($work.Left + $work.Right) / 2) -le 2 }
        }
        Note "Position: $p" ($saved -eq $p.ToLower() -and $placed) "saved=$saved line=($($r.L),$($r.T) ${w}x$h)"
    }

    # ------------------------------------------------------- switches
    function Toggle($id, $key, [scriptblock]$effect) {
        $before = (Config)[$key]
        if (-not (Click "Control($id)")) { Note $id $false 'not found'; return }
        $after = (Config)[$key]
        $seen = if ($effect) { & $effect $after } else { $true }
        Click "Control($id)" | Out-Null
        $back = (Config)[$key]
        Note "Switch: $id" ($after -ne $before -and $back -eq $before -and $seen) "$key $before -> $after -> $back$(if ($effect) { "; effect seen=$seen" })"
    }
    Toggle 'ShowLine' 'bar-visible' { param($v) (Visible 'Line') -eq ($v -eq 'true') }
    Toggle 'HideFullscreen' 'hide-when-fullscreen' $null
    Toggle 'Notifications' 'pressure-notifications' $null
    Toggle 'PagefileCheck' 'pagefile-check' $null

    # Pin: the readings must appear and stay open past the 4 s auto-close.
    if (Click 'Control(Pin)') {
        $pinned = (Config)['bar-pinned']
        Start-Sleep -Milliseconds 6000
        $stays = Visible 'Bar'
        Note 'Switch: Pin' ($pinned -eq 'true' -and $stays) "bar-pinned=$pinned; readings visible after 6 s=$stays"
    } else { Note 'Switch: Pin' $false 'not found' }

    # With the readings pinned open, Show speeds must change their width.
    $w0 = (Rect (Win 'Bar')); $w0 = $w0.R - $w0.L
    Toggle 'ShowSpeeds' 'bar-show-speeds' { param($v) Start-Sleep -Milliseconds 400; $r = Rect (Win 'Bar'); ($r.R - $r.L) -ne $w0 }

    # ------------------------------------------------------- temperature unit
    $unit = (Config)['temperature-unit']
    if (Click 'Control(Unit(Fahrenheit))') {
        $f = (Config)['temperature-unit']
        Click 'Control(Unit(Celsius))' | Out-Null
        $c = (Config)['temperature-unit']
        Note 'Choice: temperature unit' ($f -eq 'fahrenheit' -and $c -eq 'celsius') "fahrenheit=$f celsius=$c"
        if ($unit -ne 'celsius') { Click 'Control(Unit(Fahrenheit))' | Out-Null }
    }

    # ------------------------------------------------------- readings chips
    foreach ($m in 'Cpu', 'Memory', 'Commit', 'Storage', 'Gpu', 'Temperature', 'Network', 'Refresh') {
        $key = $m.ToLower()
        $before = (Config)['bar-metrics']
        $r0 = Rect (Win 'Bar'); $w0 = $r0.R - $r0.L
        if (-not (Click "Control(Metric($m))")) { Note "Chip: $m" $false 'not found'; continue }
        $after = (Config)['bar-metrics']
        Start-Sleep -Milliseconds 300
        $r1 = Rect (Win 'Bar'); $w1 = $r1.R - $r1.L
        Click "Control(Metric($m))" | Out-Null
        $back = (Config)['bar-metrics']
        $had = ($before -split ',\s*') -contains $key
        $has = ($after -split ',\s*') -contains $key
        Note "Chip: $m" ($had -ne $has -and $back -eq $before) "in list $had -> $has -> back; readings width $w0 -> $w1"
    }

    # ------------------------------------------------------- drive chips
    Open-Settings
    $drives = @()
    Key 0x24
    for ($i = 0; $i -lt 30; $i++) { $drives += (Dump).hits | Where-Object id -like 'Control(Drive(*' | ForEach-Object id; Key 0x22 }
    foreach ($id in ($drives | Select-Object -Unique)) {
        $before = (Config)['storage-drives']
        Click $id | Out-Null
        $after = (Config)['storage-drives']
        Click $id | Out-Null
        $back = (Config)['storage-drives']
        $kept = $after -eq $before -and ($before -split ',\s*').Count -eq 1
        Note "Chip: $id" (($after -ne $before -or $kept) -and $back -eq $before) "storage-drives $before -> $after -> $back$(if ($kept) { ' (last drive is kept)' })"
    }

    # ------------------------------------------------------- steppers
    $steppers = 'poll-interval-ms', 'history-seconds', 'bar-opacity', 'notify-quiet-minutes', 'scan-interval-hours',
        'junk-alert-gb', 'auto-clean-temp-days', 'cpu-warning', 'cpu-critical', 'memory-warning', 'memory-critical',
        'commit-warning', 'commit-critical', 'storage-warning', 'storage-critical', 'gpu-warning', 'gpu-critical',
        'temp-warning', 'temp-critical'
    foreach ($k in $steppers) {
        $before = [int](Config)[$k]
        if (-not (Click "Control(Step(`"$k`", 1))")) { Note "Stepper: $k" $false 'not found'; continue }
        $up = [int](Config)[$k]
        if ($up -eq $before) {
            # Already at its maximum: - must step down, then + come back.
            Click "Control(Step(`"$k`", -1))" | Out-Null; $down = [int](Config)[$k]
            Click "Control(Step(`"$k`", 1))" | Out-Null; $back = [int](Config)[$k]
            Note "Stepper: $k" ($down -lt $before -and $back -eq $before) "at its maximum $before; - $down, + $back"
        } else {
            Click "Control(Step(`"$k`", -1))" | Out-Null
            $down = [int](Config)[$k]
            Note "Stepper: $k" ($up -gt $before -and $down -eq $before) "$before -> + $up -> - $down"
        }
    }
    # Warning can never reach critical.
    $crit = [int](Config)['commit-critical']
    for ($i = 0; $i -lt 30; $i++) { Click 'Control(Step("commit-warning", 1))' | Out-Null }
    $warn = [int](Config)['commit-warning']
    Note 'Levels: warning < critical' ($warn -lt $crit) "commit-warning stopped at $warn (critical $crit)"

    # ------------------------------------------------------- shortcuts
    # Ctrl+Alt+S (dashboard) is held by Stats; Clear frees it, Default takes it back.
    $CA = 0x0002 -bor 0x0001   # MOD_CONTROL | MOD_ALT
    $held0 = -not (Hotkey-Free $CA 0x53)
    if (Click 'Control(ClearHotkey(Dashboard))') {
        $cleared = (Config)['hotkey-dashboard']; $free = Hotkey-Free $CA 0x53
        Click 'Control(DefaultHotkey(Dashboard))' | Out-Null
        $restored = (Config)['hotkey-dashboard']; $held = -not (Hotkey-Free $CA 0x53)
        Note 'Shortcut: Clear / Default' ($held0 -and $cleared -eq '' -and $free -and $restored -eq 'ctrl+alt+s' -and $held) "held=$held0, cleared='$cleared' free=$free, default='$restored' held=$held"
    }
    # Change starts recording (every shortcut is let go so the keys reach
    # Stats); Esc cancels and Stats takes them back.
    if (Click 'Control(Record(Dashboard))') {
        $freeWhile = Hotkey-Free $CA 0x53
        Key 0x1B
        Start-Sleep -Milliseconds 300
        $heldAfter = -not (Hotkey-Free $CA 0x53)
        Note 'Shortcut: Change (record)' ($freeWhile -and $heldAfter) "released while recording=$freeWhile, held again after Esc=$heldAfter"
    }

    # ------------------------------------------------------- build folders
    $test = 'C:\stats-e2e-folder'
    $roots = (Config)['scan-roots']
    Set-Key 'scan-roots' "$roots; $test"
    $index = (((Config)['scan-roots']) -split ';\s*').Count - 1
    if (Click "Control(RemoveRoot($index))") {
        $now = (Config)['scan-roots']
        Note 'Remove folder' ($now -notmatch [regex]::Escape($test)) "scan-roots now '$now'"
    } else { Note 'Remove folder' $false 'not found' }

    # Add folder opens the Windows folder picker; we close it (choosing one is left to you).
    if (Click 'Control(AddRoot)') {
        $dlg = [IntPtr]::Zero
        for ($i = 0; $i -lt 20 -and $dlg -eq [IntPtr]::Zero; $i++) { Start-Sleep -Milliseconds 200; $dlg = [E2E]::Dialog($stats.Id) }
        if ($dlg -ne [IntPtr]::Zero) { [E2E]::PostMessageW($dlg, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null; Start-Sleep -Milliseconds 500 }
        Note 'Add folder' ($dlg -ne [IntPtr]::Zero -and (Config)['scan-roots'] -eq $roots) "folder picker opened=$($dlg -ne [IntPtr]::Zero); cancelled, nothing added"
    }

    # ------------------------------------------------------- system
    if (Click 'Control(Autostart)') {
        $now = [bool](Get-ItemProperty $runKey -Name Stats -ErrorAction SilentlyContinue)
        Open-Settings; Click 'Control(Autostart)' | Out-Null
        $back = [bool](Get-ItemProperty $runKey -Name Stats -ErrorAction SilentlyContinue)
        Note 'Switch: Start with Windows' ($now -ne $autostartBefore -and $back -eq $autostartBefore) "Run\Stats $autostartBefore -> $now -> $back"
    }

    if (Click 'Control(ResetDefaults)') {
        $dlg = [IntPtr]::Zero
        for ($i = 0; $i -lt 20 -and $dlg -eq [IntPtr]::Zero; $i++) { Start-Sleep -Milliseconds 200; $dlg = [E2E]::Dialog($stats.Id) }
        $before = Get-Content $cfg -Raw
        if ($dlg -ne [IntPtr]::Zero) { [E2E]::PostMessageW($dlg, 0x0111, [IntPtr]7, [IntPtr]::Zero) | Out-Null; Start-Sleep -Milliseconds 600 }  # IDNO
        $unchanged = (Get-Content $cfg -Raw) -eq $before
        Note 'Restore defaults (ask first)' ($dlg -ne [IntPtr]::Zero -and $unchanged) "confirm box shown=$($dlg -ne [IntPtr]::Zero); answered No, settings unchanged=$unchanged"
    }

    foreach ($pair in @(@('EditFile', 'config.ini'), @('Log', 'stats.log'))) {
        $titlesBefore = [E2E]::Titles()
        if (-not (Click "Control($($pair[0]))")) { Note $pair[0] $false 'not found'; continue }
        $seen = $false
        for ($i = 0; $i -lt 20 -and -not $seen; $i++) { Start-Sleep -Milliseconds 250; $seen = ([E2E]::Titles()) -match [regex]::Escape($pair[1]) }
        Note "Open $($pair[1])" $seen "a window titled '$($pair[1])' appeared=$seen (left open)"
    }

    Open-Settings
    if (Click 'Control(Scan)') { Note 'Scan now' (Alive) 'scan started; Stats still running' }
    Note 'Exit Stats' $null 'not clicked: it would end the run'

    Open-Settings
    if (Click 'Control(Close)') { Note 'Close (x)' (-not (Visible 'Dashboard')) "dashboard hidden=$(-not (Visible 'Dashboard'))" }
}
catch {
    Note 'harness' $false $_.Exception.Message
}
finally {
    # Put everything back the way it was.
    Copy-Item $backup $cfg -Force
    Start-Sleep -Milliseconds 2600
    $nowAuto = [bool](Get-ItemProperty $runKey -Name Stats -ErrorAction SilentlyContinue)
    if ($nowAuto -ne $autostartBefore -and (Alive)) { Open-Settings; Click 'Control(Autostart)' | Out-Null }
    if (Visible 'Dashboard') { Key 0x1B }
    Remove-Item $backup -ErrorAction SilentlyContinue
}

Note 'Stats still running' (Alive) 'no crash during the run'
$fail = @($results | Where-Object Result -eq 'FAIL').Count
$pass = @($results | Where-Object Result -eq 'PASS').Count
Write-Host ""
Write-Host "$pass passed, $fail failed, $(@($results | Where-Object Result -eq 'SKIP').Count) skipped. config.ini restored."
exit $fail
