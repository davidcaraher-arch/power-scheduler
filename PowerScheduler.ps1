# Power Scheduler v1.0.1 - switches Windows power mode, refresh rate, brightness cap, CPU limit and
# Energy Saver automatically, depending on whether you're on the charger and the time of day.
# MIT licence - see LICENSE. https://github.com/davidcaraher-arch/power-scheduler
#
# Install:    run PowerScheduler-Setup.exe (Windows 10/11, x64 and ARM64).
#             Or run this script directly: powershell -ExecutionPolicy Bypass -File .\PowerScheduler.ps1
#             Either way it lives in %LOCALAPPDATA%\PowerScheduler, adds "Power Scheduler" to the Start menu
#             and desktop, and starts a background task with the default rules.
# Uninstall:  Settings > Apps > Power Scheduler, or Start menu > "Uninstall Power Scheduler".
#
# Switches:   -Worker (background task), -Setup (used by the installer: install/update, no window),
#             -Uninstall [-Quiet]

param([switch]$Worker, [switch]$Uninstall, [switch]$Setup, [switch]$Quiet)

$AppDir     = Join-Path $env:LOCALAPPDATA 'PowerScheduler'
$AppPath    = "$AppDir\PowerScheduler.ps1"
$ConfigPath = "$AppDir\config.json"
$StatePath  = "$AppDir\state.json"
$LogCsv     = "$AppDir\PowerLog.csv"
$StatusPath = "$AppDir\status.txt"
$TaskName   = 'PowerScheduler'

$ModeGuids = [ordered]@{
    'Best performance'      = 'ded574b5-45a0-4f42-8737-46345c09c238'
    'Balanced'              = '00000000-0000-0000-0000-000000000000'
    'Best power efficiency' = '961cc777-2547-4f9d-8174-7d86181b8a7a'
}
$RefreshOptions = @('Highest', '60 Hz', 'No change')
$CpuOptions     = @('No limit', '90%', '75%', '60%')
$YtOptions      = [ordered]@{ '480p' = 'large'; '360p' = 'medium'; '240p' = 'small'; '144p' = 'tiny' }
$ProfileNames   = [ordered]@{ PluggedIn = 'Plugged in'; BatteryDay = 'Battery - day'; BatteryNight = 'Battery - night' }

function Get-DefaultConfig {
    [pscustomobject]@{
        NightStart = '21:30'; NightEnd = '07:30'; Enabled = $true; LogDrain = $true; Look = 'Light'; YouTubeQuality = '360p'; YouTubeStart = '22:30'; YouTubeEnd = '07:30'
        Profiles = [pscustomobject]@{
            PluggedIn    = [pscustomobject]@{ PowerMode = 'Best performance';      Refresh = 'Highest'; MaxBrightness = 100; CpuLimit = 'No limit'; EnergySaver = $false }
            BatteryDay   = [pscustomobject]@{ PowerMode = 'Balanced';              Refresh = 'Highest'; MaxBrightness = 70;  CpuLimit = 'No limit'; EnergySaver = $false }
            BatteryNight = [pscustomobject]@{ PowerMode = 'Best power efficiency'; Refresh = '60 Hz';   MaxBrightness = 40;  CpuLimit = '75%';      EnergySaver = $true }
        }
    }
}
function Get-Config {
    $c = $null
    try { if (Test-Path $ConfigPath) { $c = Get-Content $ConfigPath -Raw | ConvertFrom-Json } } catch {}
    if (-not $c) { return Get-DefaultConfig }
    # Fill in settings added in newer versions
    $d = Get-DefaultConfig
    foreach ($n in 'Look', 'YouTubeQuality', 'YouTubeStart', 'YouTubeEnd') {
        if (-not ($c.PSObject.Properties.Name -contains $n)) { $c | Add-Member -NotePropertyName $n -NotePropertyValue $d.$n }
    }
    foreach ($sit in 'PluggedIn', 'BatteryDay', 'BatteryNight') {
        foreach ($n in 'CpuLimit', 'EnergySaver') {
            if (-not ($c.Profiles.$sit.PSObject.Properties.Name -contains $n)) { $c.Profiles.$sit | Add-Member -NotePropertyName $n -NotePropertyValue $d.Profiles.$sit.$n }
        }
    }
    $c
}
function Save-Config($cfg) {
    $cfg | ConvertTo-Json -Depth 5 | Set-Content $ConfigPath -Encoding UTF8
    # Keep the browser script file in step with the saved YouTube settings
    try { Get-YouTubeScript $cfg | Set-Content "$AppDir\youtube-night.user.js" -Encoding UTF8 } catch {}
}

# ---------------- Windows helpers ----------------
$NativeSrc = @"
using System; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class PSNative {
  [StructLayout(LayoutKind.Sequential)] struct SPS { public byte AC, Flag, Pct, Saver; public int Life, FullLife; }
  [DllImport("kernel32.dll")] static extern bool GetSystemPowerStatus(out SPS s);
  public static bool OnAC() { SPS s; GetSystemPowerStatus(out s); return s.AC == 1; }
  public static int BatteryPct() { SPS s; GetSystemPowerStatus(out s); return s.Pct; }
  [DllImport("powrprof.dll")] static extern uint PowerSetActiveOverlayScheme(ref Guid g);
  [DllImport("powrprof.dll")] static extern uint PowerGetActualOverlayScheme(out Guid g);
  public static uint SetOverlay(Guid g) { return PowerSetActiveOverlayScheme(ref g); }
  public static string GetOverlay() { Guid g; return PowerGetActualOverlayScheme(out g) == 0 ? g.ToString() : ""; }
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int v, int size);
  public static int DarkTitle(IntPtr h) { int v = 1; return DwmSetWindowAttribute(h, 20, ref v, 4); }
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; public int dmFields;
    public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmFormName;
    public short dmLogPixels; public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplaySettings(string d, int n, ref DEVMODE m);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettings(ref DEVMODE m, int f);
  static DEVMODE NewMode() { var m = new DEVMODE(); m.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE)); return m; }
  public static int CurrentRate() { var m = NewMode(); EnumDisplaySettings(null, -1, ref m); return m.dmDisplayFrequency; }
  public static int[] Rates() {
    var cur = NewMode(); EnumDisplaySettings(null, -1, ref cur);
    var r = new List<int>(); var m = NewMode();
    for (int i = 0; EnumDisplaySettings(null, i, ref m); i++)
      if (m.dmPelsWidth == cur.dmPelsWidth && m.dmPelsHeight == cur.dmPelsHeight && !r.Contains(m.dmDisplayFrequency)) r.Add(m.dmDisplayFrequency);
    r.Sort(); return r.ToArray();
  }
  public static int SetRate(int hz) {
    var m = NewMode(); EnumDisplaySettings(null, -1, ref m);
    if (m.dmDisplayFrequency == hz) return 0;
    m.dmDisplayFrequency = hz; m.dmFields = 0x400000; return ChangeDisplaySettings(ref m, 1);
  }
}
"@
# Compiled once and reused, so each background run doesn't start the C# compiler
$NativeDll = "$AppDir\PSNative-v4.dll"
if (Test-Path $NativeDll) { Add-Type -Path $NativeDll }
else {
    try { New-Item -ItemType Directory -Path $AppDir -Force | Out-Null
          Add-Type -TypeDefinition $NativeSrc -OutputAssembly $NativeDll -OutputType Library; Add-Type -Path $NativeDll }
    catch { Add-Type -TypeDefinition $NativeSrc }
}

function Get-Brightness { try { (Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorBrightness -ErrorAction Stop | Select-Object -First 1).CurrentBrightness } catch { $null } }
function Set-Brightness([int]$v) {
    try { Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorBrightnessMethods -ErrorAction Stop |
          Invoke-CimMethod -MethodName WmiSetBrightness -Arguments @{ Timeout = [uint32]1; Brightness = [byte]$v } | Out-Null } catch {}
}

function Get-DcIndex($sub, $setting) {
    $out = powercfg /q SCHEME_CURRENT $sub $setting 2>$null | Out-String
    if ($out -match 'Current DC Power Setting Index:\s*0x([0-9a-fA-F]+)') { [Convert]::ToInt32($Matches[1], 16) } else { 20 }
}

# ---------------- The rules (run by the background task) ----------------
function Invoke-Rules([switch]$ForceScreen, [switch]$NoLog) {
    $cfg = Get-Config
    $onAC = [PSNative]::OnAC()
    $now  = Get-Date; $t = $now.TimeOfDay
    $ns = [TimeSpan]$cfg.NightStart; $ne = [TimeSpan]$cfg.NightEnd
    $night = if ($ns -gt $ne) { ($t -ge $ns) -or ($t -lt $ne) } else { ($t -ge $ns) -and ($t -lt $ne) }

    $situation = if ($onAC) { 'PluggedIn' } elseif ($night) { 'BatteryNight' } else { 'BatteryDay' }
    $p = $cfg.Profiles.$situation

    # Screen: only when the situation changes (so manual brightness tweaks are respected)
    $state = $null
    if (Test-Path $StatePath) { try { $state = Get-Content $StatePath -Raw | ConvertFrom-Json } catch {} }
    if (-not $state) { $state = [pscustomobject]@{ Situation = ''; SavedBrightness = $null } }
    if (-not ($state.PSObject.Properties.Name -contains 'OrigES')) { $state | Add-Member -NotePropertyName OrigES -NotePropertyValue $null }

    if ($ForceScreen -or $state.Situation -ne $situation) {
        $rates = [PSNative]::Rates()
        if ($rates.Count -gt 0) {
            switch ($p.Refresh) {
                'Highest' { [PSNative]::SetRate(($rates | Measure-Object -Maximum).Maximum) | Out-Null }
                '60 Hz'   { $hz = if ($rates -contains 60) { 60 } else { ($rates | Measure-Object -Minimum).Minimum }
                            [PSNative]::SetRate($hz) | Out-Null }
            }
        }
        $cap = [int]$p.MaxBrightness
        $cur = Get-Brightness
        if ($cur -ne $null) {
            if ($state.SavedBrightness -eq $null -and $cur -gt $cap) { $state.SavedBrightness = $cur }
            if ($state.SavedBrightness -ne $null) {
                $target = [math]::Min([int]$state.SavedBrightness, $cap)
                if ($target -ne $cur) { Set-Brightness $target }
                if ($cap -ge [int]$state.SavedBrightness) { $state.SavedBrightness = $null }   # fully restored
            }
        }
        # Processor limit and Energy Saver, set through the Windows power plan
        $cpu = if ([string]$p.CpuLimit -match '^(\d+)%$') { [int]$Matches[1] } else { 100 }
        if ($onAC) { powercfg /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMAX $cpu | Out-Null }
        else       { powercfg /setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMAX $cpu | Out-Null }
        if ($state.OrigES -eq $null) {
            $orig = Get-DcIndex 'SUB_ENERGYSAVER' 'ESBATTTHRESHOLD'
            $state.OrigES = if ($orig -ge 100) { 20 } else { $orig }
        }
        $es = if (-not $onAC -and $p.EnergySaver) { 100 } else { [int]$state.OrigES }
        powercfg /setdcvalueindex SCHEME_CURRENT SUB_ENERGYSAVER ESBATTTHRESHOLD $es | Out-Null
        powercfg /setactive SCHEME_CURRENT | Out-Null

        $state.Situation = $situation
        $state | ConvertTo-Json | Set-Content $StatePath
    }

    # Power mode: enforced every run (after any power-plan change, which can reset it)
    [PSNative]::SetOverlay([Guid]$ModeGuids[$p.PowerMode]) | Out-Null

    # Battery drain log
    $pct = [PSNative]::BatteryPct()
    $remWh = $null; $rateW = $null
    try {
        $bs = Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus -ErrorAction Stop | Select-Object -First 1
        $remWh = [math]::Round($bs.RemainingCapacity / 1000, 2)
        if (-not $onAC -and $bs.DischargeRate -gt 0) { $rateW = [math]::Round($bs.DischargeRate / 1000, 2) }
    } catch {}
    $avgW = $null
    if (Test-Path $LogCsv) {
        $hdr  = Get-Content $LogCsv -TotalCount 1
        $prev = @($hdr, (Get-Content $LogCsv -Tail 1)) | ConvertFrom-Csv
        if ($prev -and $prev.OnAC -eq 'False' -and -not $onAC -and $prev.RemainingWh -and $remWh) {
            $mins = ($now - [datetime]$prev.Time).TotalMinutes
            if ($mins -ge 3 -and $mins -le 25) { $avgW = [math]::Round(([double]$prev.RemainingWh - $remWh) / ($mins / 60), 2) }
        }
    }
    $useW = if ($avgW -gt 0) { $avgW } elseif ($rateW -gt 0) { $rateW } else { $null }
    $hoursLeft = if (-not $onAC -and $useW -and $remWh) { [math]::Round($remWh / $useW, 1) } else { $null }

    if ($cfg.LogDrain -and -not $NoLog) {
        [pscustomobject]@{
            Time = $now.ToString('yyyy-MM-dd HH:mm'); OnAC = $onAC; Mode = $p.PowerMode; BatteryPct = $pct
            RemainingWh = $remWh; InstantW = $rateW; AvgW = $avgW; HoursLeft = $hoursLeft
        } | Export-Csv -Path $LogCsv -Append -NoTypeInformation
        if ((Get-Item $LogCsv).Length -gt 1MB) { Import-Csv $LogCsv | Select-Object -Last 6000 | Export-Csv "$LogCsv.tmp" -NoTypeInformation; Move-Item "$LogCsv.tmp" $LogCsv -Force }
    }

    $drain = if ($onAC) { 'on charger' } elseif ($useW) { "$useW W drain, ~$hoursLeft h left" } else { 'drain not measured yet' }
    $hzNow = [PSNative]::CurrentRate(); $brNow = Get-Brightness
    "$($ProfileNames[$situation]) ($($now.ToString('HH:mm'))): $($p.PowerMode), $hzNow Hz, brightness $brNow%, battery $pct%, $drain" |
        Set-Content $StatusPath
    [pscustomobject]@{ Situation = $situation; Mode = $p.PowerMode; Hz = $hzNow; Brightness = $brNow; Pct = $pct
                       OnAC = $onAC; UseW = $useW; HoursLeft = $hoursLeft
                       CpuLimit = [string]$p.CpuLimit; EnergySaver = ([bool]$p.EnergySaver -and -not $onAC) }
}

function Get-BatteryReport([int]$Days = 7) {
    if (-not (Test-Path $LogCsv)) { return 'No battery readings yet. Use the laptop on battery for a while first.' }
    $since = (Get-Date).AddDays(-$Days)
    $rows = @(Import-Csv $LogCsv | Where-Object { $_.OnAC -eq 'False' -and $_.AvgW -and [double]$_.AvgW -gt 0 -and [datetime]$_.Time -ge $since })
    if ($rows.Count -eq 0) { return "No battery readings in the last $Days days yet." }
    $fullWh = $null
    try { $fullWh = (Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -ErrorAction Stop | Select-Object -First 1).FullChargedCapacity / 1000 } catch {}
    $lines = @("Average drain on battery, last $Days days" + $(if ($fullWh) { " (battery holds $([math]::Round($fullWh,1)) Wh when full)" } else { '' }), '')
    foreach ($g in ($rows | Group-Object Mode)) {
        $w = ($g.Group | ForEach-Object { [double]$_.AvgW } | Measure-Object -Average).Average
        $h = if ($fullWh) { ", about $([math]::Round($fullWh / $w, 1)) h on a full battery" } else { '' }
        $lines += "$($g.Name):  $([math]::Round($w,1)) W$h  ($($g.Count) readings)"
    }
    $lines -join "`r`n"
}

# ---------------- YouTube night quality (browser userscript: Firefox, Chrome, Edge, Brave) ----------------
function Get-YouTubeScript($cfg) {
    $js = @'
// ==UserScript==
// @name        YouTube night quality (Power Scheduler)
// @description Lowers YouTube video quality during night hours to save battery.
// @match       https://www.youtube.com/*
// @grant       none
// @run-at      document-idle
// ==/UserScript==
(() => {
  const NIGHT_START = '__START__', NIGHT_END = '__END__';
  const NIGHT_QUALITY = '__Q__';   // large=480p, medium=360p, small=240p, tiny=144p
  const ORDER = ['highres', 'hd2160', 'hd1440', 'hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
  const toMin = s => { const [h, m] = s.split(':').map(Number); return h * 60 + m; };
  const isNight = () => {
    const d = new Date(), n = d.getHours() * 60 + d.getMinutes(), s = toMin(NIGHT_START), e = toMin(NIGHT_END);
    return s > e ? (n >= s || n < e) : (n >= s && n < e);
  };
  let done = '';
  function apply() {
    if (!isNight()) { done = ''; return; }
    const p = document.getElementById('movie_player');
    if (!p || typeof p.setPlaybackQualityRange !== 'function' || !p.getAvailableQualityLevels) return;
    const id = (p.getVideoData && p.getVideoData().video_id) || location.href;
    if (done === id) return;
    const levels = p.getAvailableQualityLevels();
    if (!levels || !levels.length) return;
    const want = ORDER.indexOf(NIGHT_QUALITY);
    const q = ORDER.slice(want).find(l => levels.includes(l)) || levels[levels.length - 2] || levels[0];
    p.setPlaybackQualityRange(q, q);
    if (p.setPlaybackQuality) p.setPlaybackQuality(q);
    done = id;
  }
  setInterval(apply, 3000);
  document.addEventListener('yt-navigate-finish', () => { done = ''; setTimeout(apply, 1000); });
})();
'@
    $q = $YtOptions[[string]$cfg.YouTubeQuality]; if (-not $q) { $q = 'medium' }
    $js.Replace('__START__', [string]$cfg.YouTubeStart).Replace('__END__', [string]$cfg.YouTubeEnd).Replace('__Q__', $q)
}

# ---------------- Background task ----------------
function Install-Task {
    $action = New-ScheduledTaskAction -Execute 'conhost.exe' `
        -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$AppPath`" -Worker"
    $cim = Get-CimClass -Namespace ROOT\Microsoft\Windows\TaskScheduler -ClassName MSFT_TaskEventTrigger
    $ev = {
        param($q) $x = New-CimInstance -CimClass $cim -ClientOnly; $x.Enabled = $true; $x.Subscription = $q; $x
    }
    $cfg = Get-Config
    $triggers = @(
        New-ScheduledTaskTrigger -Daily -At $cfg.NightEnd
        New-ScheduledTaskTrigger -Daily -At $cfg.NightStart
        New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
        (& $ev "<QueryList><Query Id='0' Path='System'><Select Path='System'>*[System[Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=105]]</Select></Query></QueryList>")
        (& $ev "<QueryList><Query Id='0' Path='System'><Select Path='System'>*[System[Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and EventID=1]]</Select></Query></QueryList>")
        New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 15)
    )
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 1)
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings -Principal $principal -Force | Out-Null
}
function Remove-Task { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue }

# ======================= Worker mode =======================
if ($Worker) {
    try { Invoke-Rules | Out-Null } catch { "Error: $($_.Exception.Message)" | Set-Content $StatusPath }
    return
}

# ======================= App mode =======================
# Needs admin (brightness + task). Relaunch elevated if needed.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$UiTask   = 'PowerSchedulerUI'
$Schtasks = "$env:SystemRoot\System32\schtasks.exe"
if (-not $isAdmin) {
    if (-not ($Uninstall -or $Setup)) {
        # Normal launch: start through the admin task, so Windows doesn't ask for permission each time
        & $Schtasks /run /tn $UiTask 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { return }
    }
    $extra = ''
    if ($Uninstall) { $extra += ' -Uninstall' }; if ($Setup) { $extra += ' -Setup' }; if ($Quiet) { $extra += ' -Quiet' }
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSCommandPath`"$extra"
    return
}

$StartMenuLnk  = Join-Path ([Environment]::GetFolderPath('Programs')) 'Power Scheduler.lnk'
$UninstallLnk  = Join-Path ([Environment]::GetFolderPath('Programs')) 'Uninstall Power Scheduler.lnk'
$DesktopLnk    = Join-Path ([Environment]::GetFolderPath('Desktop'))  'Power Scheduler.lnk'

# ======================= Uninstall =======================
if ($Uninstall) {
    Add-Type -AssemblyName PresentationFramework
    if ((Test-Path "$AppDir\uninstall.exe") -and -not $Quiet) {
        # Installed with Setup.exe: let its uninstaller do the work
        Start-Process "$AppDir\uninstall.exe"; return
    }
    $ok = if ($Quiet) { 'Yes' } else { [System.Windows.MessageBox]::Show("Remove Power Scheduler?`r`n`r`nThis stops the background task, removes the shortcuts and deletes $AppDir (settings and battery log).`r`nYour current Windows power settings are left as they are.", 'Uninstall Power Scheduler', 'YesNo', 'Question') }
    if ($ok -ne 'Yes') { return }
    Remove-Task
    Unregister-ScheduledTask -TaskName $UiTask -Confirm:$false -ErrorAction SilentlyContinue
    foreach ($f in @($StartMenuLnk, $UninstallLnk, $DesktopLnk)) { Remove-Item $f -Force -ErrorAction SilentlyContinue }
    Remove-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\PowerScheduler' -Recurse -Force -ErrorAction SilentlyContinue
    if ($Quiet) { return }   # the installer's uninstaller removes the folder itself
    Set-Location $env:TEMP
    Remove-Item $AppDir -Recurse -Force -ErrorAction SilentlyContinue
    [System.Windows.MessageBox]::Show("Power Scheduler has been removed.`r`n`r`nIf you installed the YouTube script, remove it from Violentmonkey or Tampermonkey in your browser.", 'Uninstall Power Scheduler') | Out-Null
    return
}

# Install / update: app copy, icon, admin launch task and shortcuts
$IconData = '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'
function Invoke-Setup {
    New-Item -ItemType Directory -Path $AppDir -Force | Out-Null
    $iconPath = "$AppDir\PowerScheduler.ico"
    if (-not (Test-Path $iconPath)) { try { [IO.File]::WriteAllBytes($iconPath, [Convert]::FromBase64String($IconData)) } catch {} }
    if ($PSCommandPath -and ($PSCommandPath -ne $AppPath)) { Copy-Item $PSCommandPath $AppPath -Force }
    # Admin launch task: the shortcuts start the app through it, so there's no permission prompt each time
    $uiAction = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$AppPath`""
    $uiSet = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
    $uiPr  = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $UiTask -Action $uiAction -Settings $uiSet -Principal $uiPr -Force | Out-Null
    $wsh = New-Object -ComObject WScript.Shell
    $unTarget = if (Test-Path "$AppDir\uninstall.exe") { @("$AppDir\uninstall.exe", '') } else {
        @("$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe", "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$AppPath`" -Uninstall") }
    foreach ($item in @(@($StartMenuLnk, $Schtasks, "/run /tn $UiTask", 'Power Scheduler', 7),
                        @($DesktopLnk,   $Schtasks, "/run /tn $UiTask", 'Power Scheduler', 7),
                        @($UninstallLnk, $unTarget[0], $unTarget[1], 'Uninstall Power Scheduler', 1))) {
        $l = $wsh.CreateShortcut($item[0])
        $l.TargetPath = $item[1]; $l.Arguments = $item[2]; $l.Description = $item[3]; $l.WindowStyle = $item[4]
        $l.IconLocation = if (Test-Path $iconPath) { "$iconPath,0" } else { "$env:SystemRoot\System32\powercpl.dll,0" }
        $l.Save()
    }
    # Settings + background task (keeps existing settings on an update)
    Save-Config (Get-Config)
    if ((Get-Config).Enabled) { Install-Task }
}

if ($Setup) {
    try { Invoke-Setup; exit 0 } catch { "Setup error: $($_.Exception.Message)" | Set-Content "$env:TEMP\PowerScheduler-setup.log"; exit 1 }
}
$firstRun = -not (Test-Path $ConfigPath)
if ($firstRun -or ($PSCommandPath -and ($PSCommandPath -ne $AppPath))) { Invoke-Setup }



# ======================= Window (WPF, three selectable looks) =======================
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
# Own taskbar identity + pin details, so the taskbar (and pins) use the app's icon instead of PowerShell's
$AppId = 'PowerScheduler.App'
$ShellSrc = @"
using System; using System.Runtime.InteropServices;
namespace PSApp {
 [StructLayout(LayoutKind.Explicit)] public struct PV { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr p; [FieldOffset(16)] public IntPtr p2; }
 [StructLayout(LayoutKind.Sequential, Pack = 4)] public struct PK { public Guid f; public uint id; public PK(Guid g, uint i) { f = g; id = i; } }
 [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
 public interface IPropertyStore {
  [PreserveSig] int GetCount(out uint c); [PreserveSig] int GetAt(uint i, out PK k); [PreserveSig] int GetValue(ref PK k, out PV v);
  [PreserveSig] int SetValue(ref PK k, ref PV v); [PreserveSig] int Commit(); }
 [ComImport, Guid("0000010b-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
 public interface IPersistFile {
  void GetClassID(out Guid g); [PreserveSig] int IsDirty(); void Load([MarshalAs(UnmanagedType.LPWStr)] string f, uint m);
  void Save([MarshalAs(UnmanagedType.LPWStr)] string f, bool r); void SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string f);
  void GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string f); }
 [ComImport, Guid("00021401-0000-0000-C000-000000000046")] class ShellLink { }
 public static class Shell {
  static readonly Guid F = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
  [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);
  [DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(IntPtr h, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore s);
  [DllImport("ole32.dll")] static extern int PropVariantClear(ref PV v);
  static void Set(IPropertyStore s, uint id, string val) {
   PK k = new PK(F, id); PV v = new PV(); v.vt = 31; v.p = Marshal.StringToCoTaskMemUni(val);
   try { Marshal.ThrowExceptionForHR(s.SetValue(ref k, ref v)); } finally { PropVariantClear(ref v); } }
  public static void SetWindow(IntPtr h, string appId, string cmd, string icon, string name) {
   Guid iid = typeof(IPropertyStore).GUID; IPropertyStore s;
   Marshal.ThrowExceptionForHR(SHGetPropertyStoreForWindow(h, ref iid, out s));
   try { Set(s, 2, cmd); Set(s, 3, icon); Set(s, 4, name); Set(s, 5, appId); s.Commit(); } finally { Marshal.ReleaseComObject(s); } }
  public static void SetShortcut(string lnk, string appId) {
   object o = new ShellLink();
   try { ((IPersistFile)o).Load(lnk, 2); IPropertyStore s = (IPropertyStore)o; Set(s, 5, appId); s.Commit(); ((IPersistFile)o).Save(lnk, true); }
   finally { Marshal.ReleaseComObject(o); } }
 }
}
"@
$ShellDll = "$AppDir\PSShell-v1.dll"
$script:ShellOk = $false
try {
    if (-not (Test-Path $ShellDll)) { Add-Type -TypeDefinition $ShellSrc -OutputAssembly $ShellDll -OutputType Library -ErrorAction Stop }
    Add-Type -Path $ShellDll -ErrorAction Stop; $script:ShellOk = $true
} catch { try { Add-Type -TypeDefinition $ShellSrc -ErrorAction Stop; $script:ShellOk = $true } catch {} }
if ($script:ShellOk) {
    try { [PSApp.Shell]::SetCurrentProcessExplicitAppUserModelID($AppId) | Out-Null } catch {}
    foreach ($lnk in @((Join-Path ([Environment]::GetFolderPath('Programs')) 'Power Scheduler.lnk'), (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Power Scheduler.lnk'))) {
        if (Test-Path $lnk) { try { [PSApp.Shell]::SetShortcut($lnk, $AppId) } catch {} }
    }
}

$Themes = @{
    Light  = @{ Bg='#F3F3F3'; Card='#FFFFFF'; CardBorder='#E5E5E5'; Fg='#1B1B1B'; Muted='#5F5F5F'; CtrlBg='#FBFBFB'; CtrlBorder='#D1D1D1'; Pop='#FFFFFF'; Hover='#EAF2FB'; Accent='#005FB8'; OnAccent='#FFFFFF'; TrackOff='#C8C8C8'; Chip='#EAF2FB'; ChipFg='#003D7A'; Foot='#F3F3F3'; Warn='#C42B1C'; Radius='8';  Dark=$false }
    Dark   = @{ Bg='#161618'; Card='#232326'; CardBorder='#2E2E33'; Fg='#F2F2F2'; Muted='#A0A0A6'; CtrlBg='#2C2C30'; CtrlBorder='#3A3A40'; Pop='#2C2C30'; Hover='#3A3A40'; Accent='#3DD9B3'; OnAccent='#10201B'; TrackOff='#4A4A50'; Chip='#2C2C30'; ChipFg='#F2F2F2'; Foot='#161618'; Warn='#FF7A6B'; Radius='14'; Dark=$true }
    Flyout = @{ Bg='#2B2B2B'; Card='#333333'; CardBorder='#3D3D3D'; Fg='#FFFFFF'; Muted='#C5C5C5'; CtrlBg='#383838'; CtrlBorder='#454545'; Pop='#2F2F2F'; Hover='#454545'; Accent='#60CDFF'; OnAccent='#1A1A1A'; TrackOff='#5A5A5A'; Chip='#1F1F1F'; ChipFg='#FFFFFF'; Foot='#202020'; Warn='#FF99A4'; Radius='8';  Dark=$true }
}
$LookNames = [ordered]@{ Light = 'Windows 11 light'; Dark = 'Dark dashboard'; Flyout = 'Compact flyout' }
$KeyMap    = [ordered]@{ PluggedIn = 'PI'; BatteryDay = 'BD'; BatteryNight = 'BN' }
$SitNames  = @{ PluggedIn = 'Plugged in'; BatteryDay = 'Battery · day'; BatteryNight = 'Battery · night' }

$BoltPath = 'M13,2 L4,14 H11 L10,22 L19,10 H12 L13,2 Z'
$PlugPath = 'M9,2 V8 M15,2 V8 M6,8 H18 V12 A6,6 0 0 1 6,12 Z M12,18 V22'
$SunPath  = 'M12,2 V4 M12,20 V22 M4.9,4.9 L6.3,6.3 M17.7,17.7 L19.1,19.1 M2,12 H4 M20,12 H22 M4.9,19.1 L6.3,17.7 M17.7,6.3 L19.1,4.9'
$MoonPath = 'M21,12.8 A9,9 0 1 1 11.2,3 A7,7 0 0 0 21,12.8 Z'

function X-Icon([string]$data, [string]$color, [string]$extra = '') {
    "<Viewbox Width='20' Height='20' Margin='0,0,10,0' VerticalAlignment='Center'><Canvas Width='24' Height='24'>$extra<Path Data='$data' Stroke='$color' StrokeThickness='1.8' StrokeStartLineCap='Round' StrokeEndLineCap='Round' StrokeLineJoin='Round'/></Canvas></Viewbox>"
}
function X-SunIcon([string]$color) { X-Icon $SunPath $color "<Ellipse Canvas.Left='8' Canvas.Top='8' Width='8' Height='8' Stroke='$color' StrokeThickness='1.8'/>" }

function Get-ResXaml($t) {
@"
<Window.Resources>
 <SolidColorBrush x:Key='BBg' Color='$($t.Bg)'/>
 <SolidColorBrush x:Key='BCard' Color='$($t.Card)'/>
 <SolidColorBrush x:Key='BCardBorder' Color='$($t.CardBorder)'/>
 <SolidColorBrush x:Key='BFg' Color='$($t.Fg)'/>
 <SolidColorBrush x:Key='BMuted' Color='$($t.Muted)'/>
 <SolidColorBrush x:Key='BCtrl' Color='$($t.CtrlBg)'/>
 <SolidColorBrush x:Key='BCtrlBorder' Color='$($t.CtrlBorder)'/>
 <SolidColorBrush x:Key='BPop' Color='$($t.Pop)'/>
 <SolidColorBrush x:Key='BHover' Color='$($t.Hover)'/>
 <SolidColorBrush x:Key='BAccent' Color='$($t.Accent)'/>
 <SolidColorBrush x:Key='BOnAccent' Color='$($t.OnAccent)'/>
 <SolidColorBrush x:Key='BTrackOff' Color='$($t.TrackOff)'/>
 <SolidColorBrush x:Key='BChip' Color='$($t.Chip)'/>
 <SolidColorBrush x:Key='BChipFg' Color='$($t.ChipFg)'/>
 <SolidColorBrush x:Key='BFoot' Color='$($t.Foot)'/>
 <SolidColorBrush x:Key='BWarn' Color='$($t.Warn)'/>
 <Style x:Key='Card' TargetType='Border'>
  <Setter Property='Background' Value='{StaticResource BCard}'/>
  <Setter Property='BorderBrush' Value='{StaticResource BCardBorder}'/>
  <Setter Property='BorderThickness' Value='1'/>
  <Setter Property='CornerRadius' Value='$($t.Radius)'/>
  <Setter Property='Padding' Value='18'/>
 </Style>
 <Style x:Key='Muted' TargetType='TextBlock'>
  <Setter Property='Foreground' Value='{StaticResource BMuted}'/>
  <Setter Property='FontSize' Value='12'/>
 </Style>
 <Style TargetType='TextBox'>
  <Setter Property='Background' Value='{StaticResource BCtrl}'/>
  <Setter Property='Foreground' Value='{StaticResource BFg}'/>
  <Setter Property='BorderBrush' Value='{StaticResource BCtrlBorder}'/>
  <Setter Property='CaretBrush' Value='{StaticResource BFg}'/>
  <Setter Property='Padding' Value='4,5'/>
  <Setter Property='Width' Value='64'/>
  <Setter Property='HorizontalContentAlignment' Value='Center'/>
 </Style>
 <Style TargetType='Slider'>
  <Setter Property='Foreground' Value='{StaticResource BAccent}'/>
 </Style>
 <Style TargetType='ComboBoxItem'>
  <Setter Property='Foreground' Value='{StaticResource BFg}'/>
  <Setter Property='Template'><Setter.Value>
   <ControlTemplate TargetType='ComboBoxItem'>
    <Border x:Name='b' Padding='10,7' CornerRadius='4' Background='Transparent'><ContentPresenter/></Border>
    <ControlTemplate.Triggers>
     <Trigger Property='IsHighlighted' Value='True'><Setter TargetName='b' Property='Background' Value='{StaticResource BHover}'/></Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate>
  </Setter.Value></Setter>
 </Style>
 <Style TargetType='ComboBox'>
  <Setter Property='Foreground' Value='{StaticResource BFg}'/>
  <Setter Property='Height' Value='34'/>
  <Setter Property='Cursor' Value='Hand'/>
  <Setter Property='Template'><Setter.Value>
   <ControlTemplate TargetType='ComboBox'>
    <Grid>
     <ToggleButton Focusable='False' ClickMode='Press' IsChecked='{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}'>
      <ToggleButton.Template>
       <ControlTemplate TargetType='ToggleButton'>
        <Border x:Name='bd' Background='{StaticResource BCtrl}' BorderBrush='{StaticResource BCtrlBorder}' BorderThickness='1' CornerRadius='6'>
         <Path HorizontalAlignment='Right' VerticalAlignment='Center' Margin='0,0,12,0' Data='M0,0 L4,4 L8,0' Stroke='{StaticResource BMuted}' StrokeThickness='1.5'/>
        </Border>
        <ControlTemplate.Triggers>
         <Trigger Property='IsMouseOver' Value='True'><Setter TargetName='bd' Property='BorderBrush' Value='{StaticResource BAccent}'/></Trigger>
        </ControlTemplate.Triggers>
       </ControlTemplate>
      </ToggleButton.Template>
     </ToggleButton>
     <ContentPresenter IsHitTestVisible='False' Margin='10,0,30,0' VerticalAlignment='Center' Content='{TemplateBinding SelectionBoxItem}'/>
     <Popup IsOpen='{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}' Placement='Bottom' AllowsTransparency='True' Focusable='False' PopupAnimation='Fade'>
      <Border Background='{StaticResource BPop}' BorderBrush='{StaticResource BCtrlBorder}' BorderThickness='1' CornerRadius='6' Padding='4' Margin='0,4,0,0' MinWidth='{TemplateBinding ActualWidth}'>
       <StackPanel IsItemsHost='True'/>
      </Border>
     </Popup>
    </Grid>
   </ControlTemplate>
  </Setter.Value></Setter>
 </Style>
 <Style x:Key='Switch' TargetType='CheckBox'>
  <Setter Property='Foreground' Value='{StaticResource BFg}'/>
  <Setter Property='Cursor' Value='Hand'/>
  <Setter Property='Template'><Setter.Value>
   <ControlTemplate TargetType='CheckBox'>
    <StackPanel Orientation='Horizontal' Background='Transparent'>
     <Border x:Name='track' Width='40' Height='20' CornerRadius='10' Background='{StaticResource BTrackOff}' VerticalAlignment='Center'>
      <Ellipse x:Name='knob' Width='12' Height='12' Fill='{StaticResource BFg}' HorizontalAlignment='Left' Margin='4,0,0,0'/>
     </Border>
     <ContentPresenter Margin='10,0,0,0' VerticalAlignment='Center'/>
    </StackPanel>
    <ControlTemplate.Triggers>
     <Trigger Property='IsChecked' Value='True'>
      <Setter TargetName='track' Property='Background' Value='{StaticResource BAccent}'/>
      <Setter TargetName='knob' Property='HorizontalAlignment' Value='Right'/>
      <Setter TargetName='knob' Property='Margin' Value='0,0,4,0'/>
      <Setter TargetName='knob' Property='Fill' Value='{StaticResource BOnAccent}'/>
     </Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate>
  </Setter.Value></Setter>
 </Style>
 <Style x:Key='Primary' TargetType='Button'>
  <Setter Property='Foreground' Value='{StaticResource BOnAccent}'/>
  <Setter Property='FontWeight' Value='SemiBold'/>
  <Setter Property='Cursor' Value='Hand'/>
  <Setter Property='Template'><Setter.Value>
   <ControlTemplate TargetType='Button'>
    <Border x:Name='bd' Background='{StaticResource BAccent}' CornerRadius='6' Padding='20,9'><ContentPresenter HorizontalAlignment='Center'/></Border>
    <ControlTemplate.Triggers>
     <Trigger Property='IsMouseOver' Value='True'><Setter TargetName='bd' Property='Opacity' Value='0.88'/></Trigger>
     <Trigger Property='IsPressed' Value='True'><Setter TargetName='bd' Property='Opacity' Value='0.7'/><Setter TargetName='bd' Property='RenderTransformOrigin' Value='0.5,0.5'/><Setter TargetName='bd' Property='RenderTransform'><Setter.Value><ScaleTransform ScaleX='0.96' ScaleY='0.96'/></Setter.Value></Setter></Trigger>
     <Trigger Property='IsEnabled' Value='False'><Setter TargetName='bd' Property='Opacity' Value='0.6'/></Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate>
  </Setter.Value></Setter>
 </Style>
 <Style x:Key='Secondary' TargetType='Button'>
  <Setter Property='Foreground' Value='{StaticResource BFg}'/>
  <Setter Property='Cursor' Value='Hand'/>
  <Setter Property='Template'><Setter.Value>
   <ControlTemplate TargetType='Button'>
    <Border x:Name='bd' Background='{StaticResource BCtrl}' BorderBrush='{StaticResource BCtrlBorder}' BorderThickness='1' CornerRadius='6' Padding='16,8'><ContentPresenter HorizontalAlignment='Center'/></Border>
    <ControlTemplate.Triggers><Trigger Property='IsMouseOver' Value='True'><Setter TargetName='bd' Property='BorderBrush' Value='{StaticResource BAccent}'/></Trigger></ControlTemplate.Triggers>
   </ControlTemplate>
  </Setter.Value></Setter>
 </Style>
 <Style x:Key='Link' TargetType='Button'>
  <Setter Property='Foreground' Value='{StaticResource BAccent}'/>
  <Setter Property='Cursor' Value='Hand'/>
  <Setter Property='Template'><Setter.Value>
   <ControlTemplate TargetType='Button'>
    <Border x:Name='bd' Background='Transparent' Padding='0,8'><ContentPresenter/></Border>
    <ControlTemplate.Triggers><Trigger Property='IsMouseOver' Value='True'><Setter TargetName='bd' Property='Opacity' Value='0.75'/></Trigger></ControlTemplate.Triggers>
   </ControlTemplate>
  </Setter.Value></Setter>
 </Style>
 <Style x:Key='Seg' TargetType='RadioButton'>
  <Setter Property='Foreground' Value='{StaticResource BMuted}'/>
  <Setter Property='Cursor' Value='Hand'/>
  <Setter Property='FontSize' Value='13'/>
  <Setter Property='Template'><Setter.Value>
   <ControlTemplate TargetType='RadioButton'>
    <Border x:Name='bd' Background='Transparent' CornerRadius='6' Padding='6,8'><ContentPresenter HorizontalAlignment='Center'/></Border>
    <ControlTemplate.Triggers>
     <Trigger Property='IsChecked' Value='True'>
      <Setter TargetName='bd' Property='Background' Value='{StaticResource BAccent}'/>
      <Setter Property='Foreground' Value='{StaticResource BOnAccent}'/>
      <Setter Property='FontWeight' Value='SemiBold'/>
     </Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate>
  </Setter.Value></Setter>
 </Style>
</Window.Resources>
"@
}

function X-Profile($k) {
    $esVis = if ($k -eq 'PI') { 'Collapsed' } else { 'Visible' }
@"
<StackPanel>
 <TextBlock Style='{StaticResource Muted}' Text='Power mode' Margin='0,0,0,6'/>
 <ComboBox x:Name='${k}Mode' Margin='0,0,0,12'/>
 <TextBlock Style='{StaticResource Muted}' Text='Screen refresh' Margin='0,0,0,6'/>
 <ComboBox x:Name='${k}Hz' Margin='0,0,0,12'/>
 <TextBlock Style='{StaticResource Muted}' Text='Processor limit' Margin='0,0,0,6'/>
 <ComboBox x:Name='${k}Cpu' Margin='0,0,0,12'/>
 <Grid Margin='0,0,0,4'>
  <TextBlock Style='{StaticResource Muted}' Text='Max brightness'/>
  <TextBlock x:Name='${k}BrightVal' HorizontalAlignment='Right' FontSize='12' FontWeight='SemiBold'/>
 </Grid>
 <Slider x:Name='${k}Bright' Minimum='10' Maximum='100' TickFrequency='5' IsSnapToTickEnabled='True'/>
 <CheckBox x:Name='${k}ES' Style='{StaticResource Switch}' Content='Energy Saver' Margin='0,14,0,0' Visibility='$esVis'/>
</StackPanel>
"@
}

function X-BattBar([int]$h) {
@"
<Grid Height='$h' Margin='0,8,0,0'>
 <Grid.ColumnDefinitions><ColumnDefinition x:Name='BattFillCol' Width='50*'/><ColumnDefinition x:Name='BattRestCol' Width='50*'/></Grid.ColumnDefinitions>
 <Border Grid.ColumnSpan='2' Background='{StaticResource BTrackOff}' CornerRadius='$([int]($h/2))'/>
 <Border x:Name='BattFill' Background='{StaticResource BAccent}' CornerRadius='$([int]($h/2))'/>
</Grid>
"@
}

function X-YouTubeRow($label) {
@"
<StackPanel Orientation='Horizontal' VerticalAlignment='Center'>
 <TextBlock Text='$label' VerticalAlignment='Center' Margin='0,0,10,0'/>
 <ComboBox x:Name='YtQuality' Width='90' Margin='0,0,10,0'/>
 <TextBlock Text='from' VerticalAlignment='Center' Margin='0,0,8,0'/>
 <TextBox x:Name='YtStart'/>
 <TextBlock Text='to' VerticalAlignment='Center' Margin='8,0'/>
 <TextBox x:Name='YtEnd' Margin='0,0,12,0'/>
 <Button x:Name='BtnYt' Style='{StaticResource Link}' Content='Copy browser script'/>
</StackPanel>
"@
}

function X-NightRow($label) {
@"
<StackPanel Orientation='Horizontal' VerticalAlignment='Center'>
 <TextBlock Text='$label' VerticalAlignment='Center' Margin='0,0,10,0'/>
 <TextBox x:Name='NightStart'/>
 <TextBlock Text='to' VerticalAlignment='Center' Margin='10,0'/>
 <TextBox x:Name='NightEnd'/>
</StackPanel>
"@
}

# ---------- Look A: Windows 11 light ----------
function Get-LightXaml {
    $cards = ''
    $col = 0
    foreach ($k in 'PI', 'BD', 'BN') {
        $title = @{ PI = 'Plugged in'; BD = 'Battery · day'; BN = 'Battery · night' }[$k]
        $icon  = switch ($k) { 'PI' { X-Icon $PlugPath '#005FB8' } 'BD' { X-SunIcon '#9A5B00' } 'BN' { X-Icon $MoonPath '#4B3FA6' } }
        $cards += @"
<Border x:Name='Card$k' Grid.Column='$col' Style='{StaticResource Card}'>
 <StackPanel>
  <Grid Margin='0,0,0,14'>
   <StackPanel Orientation='Horizontal'>$icon<TextBlock Text='$title' FontSize='15' FontWeight='SemiBold' VerticalAlignment='Center'/></StackPanel>
   <Border x:Name='Badge$k' Background='{StaticResource BAccent}' CornerRadius='9' Padding='8,2' HorizontalAlignment='Right' VerticalAlignment='Center' Visibility='Collapsed'><TextBlock Text='ACTIVE' FontSize='10' FontWeight='Bold' Foreground='{StaticResource BOnAccent}'/></Border>
  </Grid>
  $(X-Profile $k)
 </StackPanel>
</Border>
"@
        $col += 2
    }
@"
<Border Padding='24,20,24,22'>
<StackPanel Width='880'>
 <Grid Margin='0,0,0,16'>
  <StackPanel Orientation='Horizontal' VerticalAlignment='Center'>$(X-Icon $BoltPath '#005FB8')<TextBlock Text='Power Scheduler' FontSize='20' FontWeight='SemiBold' VerticalAlignment='Center'/></StackPanel>
  <StackPanel Orientation='Horizontal' HorizontalAlignment='Right' VerticalAlignment='Center'>
   <TextBlock Style='{StaticResource Muted}' Text='Look' VerticalAlignment='Center' Margin='0,0,8,0'/>
   <ComboBox x:Name='LookPick' Width='180'/>
  </StackPanel>
 </Grid>
 <Border Style='{StaticResource Card}' Margin='0,0,0,16' Padding='22,18'>
  <Grid>
   <StackPanel>
    <TextBlock x:Name='TxtNow' Style='{StaticResource Muted}' FontWeight='SemiBold'/>
    <TextBlock x:Name='TxtSituation' FontSize='24' FontWeight='SemiBold' Margin='0,4,0,10'/>
    <StackPanel Orientation='Horizontal'>
     <Border Background='{StaticResource BChip}' CornerRadius='12' Padding='10,4' Margin='0,0,8,0'><TextBlock x:Name='ChipMode' FontSize='13' Foreground='{StaticResource BChipFg}'/></Border>
     <Border Background='{StaticResource BChip}' CornerRadius='12' Padding='10,4' Margin='0,0,8,0'><TextBlock x:Name='ChipHz' FontSize='13' Foreground='{StaticResource BChipFg}'/></Border>
     <Border Background='{StaticResource BChip}' CornerRadius='12' Padding='10,4'><TextBlock x:Name='ChipBright' FontSize='13' Foreground='{StaticResource BChipFg}'/></Border>
    </StackPanel>
    <TextBlock x:Name='TxtExtra' Style='{StaticResource Muted}' FontSize='13' Margin='0,8,0,0'/>
   </StackPanel>
   <StackPanel HorizontalAlignment='Right' VerticalAlignment='Center' Width='250'>
    <StackPanel Orientation='Horizontal' HorizontalAlignment='Right'>
     <TextBlock x:Name='TxtBattPct' FontSize='32' FontWeight='SemiBold'/>
     <TextBlock Style='{StaticResource Muted}' FontSize='13' Text='battery' VerticalAlignment='Bottom' Margin='6,0,0,8'/>
    </StackPanel>
    $(X-BattBar 8)
    <TextBlock x:Name='TxtDrain' Style='{StaticResource Muted}' FontSize='13' HorizontalAlignment='Right' Margin='0,8,0,0'/>
   </StackPanel>
  </Grid>
 </Border>
 <Grid Margin='0,0,0,16'>
  <Grid.ColumnDefinitions><ColumnDefinition Width='*'/><ColumnDefinition Width='12'/><ColumnDefinition Width='*'/><ColumnDefinition Width='12'/><ColumnDefinition Width='*'/></Grid.ColumnDefinitions>
  $cards
 </Grid>
 <Border Style='{StaticResource Card}' Padding='22,12' Margin='0,0,0,16'>
  <StackPanel>
   <Grid>
    $(X-NightRow 'Night runs from')
    <StackPanel Orientation='Horizontal' HorizontalAlignment='Right' VerticalAlignment='Center'>
     <CheckBox x:Name='ChkRun' Style='{StaticResource Switch}' Content='Run in background' Margin='0,0,24,0'/>
     <CheckBox x:Name='ChkLog' Style='{StaticResource Switch}' Content='Log battery drain'/>
    </StackPanel>
   </Grid>
   <Grid Margin='0,10,0,0'>
    $(X-YouTubeRow 'YouTube quality at night')
    <TextBlock Style='{StaticResource Muted}' Text='Needs Violentmonkey or Tampermonkey' HorizontalAlignment='Right' VerticalAlignment='Center'/>
   </Grid>
  </StackPanel>
 </Border>
 <Grid>
  <Button x:Name='BtnReset' Style='{StaticResource Link}' Content='Reset to defaults' HorizontalAlignment='Left'/>
  <StackPanel Orientation='Horizontal' HorizontalAlignment='Right'>
   <TextBlock x:Name='TxtStatus' Style='{StaticResource Muted}' VerticalAlignment='Center' Margin='0,0,16,0'/>
   <Button x:Name='BtnReport' Style='{StaticResource Secondary}' Content='Battery report' Margin='0,0,8,0'/>
   <Button x:Name='BtnSave' Style='{StaticResource Primary}' Content='Save &amp; apply'/>
  </StackPanel>
 </Grid>
</StackPanel>
</Border>
"@
}

# ---------- Look B: dark dashboard ----------
function X-Row($k, $label, $color, [switch]$Last) {
    $sep = if ($Last) { '' } else { "<Border Height='1' Background='{StaticResource BCardBorder}'/>" }
    $esVis = if ($k -eq 'PI') { 'Hidden' } else { 'Visible' }
@"
<Grid Margin='0,10,0,10'>
 <Grid.ColumnDefinitions><ColumnDefinition Width='110'/><ColumnDefinition Width='*'/><ColumnDefinition Width='12'/><ColumnDefinition Width='90'/><ColumnDefinition Width='12'/><ColumnDefinition Width='90'/><ColumnDefinition Width='12'/><ColumnDefinition Width='120'/><ColumnDefinition Width='12'/><ColumnDefinition Width='80'/></Grid.ColumnDefinitions>
 <TextBlock Text='$label' FontWeight='SemiBold' Foreground='$color' VerticalAlignment='Center'/>
 <ComboBox x:Name='${k}Mode' Grid.Column='1'/>
 <ComboBox x:Name='${k}Hz' Grid.Column='3'/>
 <ComboBox x:Name='${k}Cpu' Grid.Column='5'/>
 <CheckBox x:Name='${k}ES' Grid.Column='9' Style='{StaticResource Switch}' VerticalAlignment='Center' Visibility='$esVis'/>
 <Grid Grid.Column='7' VerticalAlignment='Center'>
  <Grid.ColumnDefinitions><ColumnDefinition Width='*'/><ColumnDefinition Width='46'/></Grid.ColumnDefinitions>
  <Slider x:Name='${k}Bright' Minimum='10' Maximum='100' TickFrequency='5' IsSnapToTickEnabled='True' VerticalAlignment='Center'/>
  <TextBlock x:Name='${k}BrightVal' Grid.Column='1' FontSize='12' HorizontalAlignment='Right' VerticalAlignment='Center'/>
 </Grid>
</Grid>
$sep
"@
}

function Get-DarkXaml {
@"
<Border Padding='24'>
<StackPanel Width='1080'>
 <Grid Margin='0,0,0,16'>
  <StackPanel Orientation='Horizontal'>
   <Border Width='36' Height='36' CornerRadius='10' Background='{StaticResource BAccent}' Margin='0,0,12,0'>
    <Viewbox Width='20' Height='20'><Canvas Width='24' Height='24'><Path Data='$BoltPath' Stroke='{StaticResource BOnAccent}' StrokeThickness='2.2' StrokeLineJoin='Round'/></Canvas></Viewbox>
   </Border>
   <StackPanel VerticalAlignment='Center'>
    <TextBlock Text='Power Scheduler' FontSize='18' FontWeight='Bold'/>
    <TextBlock Style='{StaticResource Muted}' Text='Power mode and screen, by charger and time of day'/>
   </StackPanel>
  </StackPanel>
  <StackPanel Orientation='Horizontal' HorizontalAlignment='Right' VerticalAlignment='Center'>
   <TextBlock x:Name='TxtNow' Style='{StaticResource Muted}' FontSize='13' VerticalAlignment='Center' Margin='0,0,16,0'/>
   <ComboBox x:Name='LookPick' Width='180'/>
  </StackPanel>
 </Grid>
 <Grid Margin='0,0,0,16'>
  <Grid.ColumnDefinitions><ColumnDefinition Width='280'/><ColumnDefinition Width='16'/><ColumnDefinition Width='*'/></Grid.ColumnDefinitions>
  <Border Style='{StaticResource Card}' Padding='20'>
   <StackPanel>
    <Grid Width='140' Height='140' HorizontalAlignment='Center' Margin='0,0,0,16'>
     <Ellipse Stroke='{StaticResource BTrackOff}' StrokeThickness='12' Margin='4'/>
     <Path x:Name='BattArc' Stroke='{StaticResource BAccent}' StrokeThickness='12' StrokeStartLineCap='Round' StrokeEndLineCap='Round'/>
     <StackPanel VerticalAlignment='Center' HorizontalAlignment='Center'>
      <TextBlock x:Name='TxtBattPct' FontSize='34' FontWeight='Bold' HorizontalAlignment='Center'/>
      <TextBlock x:Name='TxtBattSub' Style='{StaticResource Muted}' HorizontalAlignment='Center'/>
     </StackPanel>
    </Grid>
    <Grid Margin='0,0,0,16'>
     <Grid.ColumnDefinitions><ColumnDefinition Width='*'/><ColumnDefinition Width='10'/><ColumnDefinition Width='*'/></Grid.ColumnDefinitions>
     <Border Background='{StaticResource BCtrl}' CornerRadius='10' Padding='12,10'>
      <StackPanel><TextBlock Style='{StaticResource Muted}' FontSize='11' Text='Drain'/><TextBlock x:Name='TxtDrainW' FontSize='18' FontWeight='SemiBold'/></StackPanel>
     </Border>
     <Border Grid.Column='2' Background='{StaticResource BCtrl}' CornerRadius='10' Padding='12,10'>
      <StackPanel><TextBlock Style='{StaticResource Muted}' FontSize='11' Text='Time left'/><TextBlock x:Name='TxtTimeLeft' FontSize='18' FontWeight='SemiBold'/></StackPanel>
     </Border>
    </Grid>
    <TextBlock x:Name='TxtSituation' FontSize='15' FontWeight='SemiBold' Foreground='{StaticResource BAccent}'/>
    <TextBlock x:Name='TxtSummary' Style='{StaticResource Muted}' FontSize='13' TextWrapping='Wrap' Margin='0,4,0,0'/>
   </StackPanel>
  </Border>
  <StackPanel Grid.Column='2'>
   <Border Style='{StaticResource Card}' Padding='20,16' Margin='0,0,0,16'>
    <StackPanel>
     <Grid Margin='0,0,0,12'>
      <TextBlock Text='Your day on battery' FontWeight='SemiBold'/>
      <StackPanel Orientation='Horizontal' HorizontalAlignment='Right'>
       <Border Width='10' Height='10' CornerRadius='3' Background='#F5B544' Margin='0,0,6,0'/><TextBlock Style='{StaticResource Muted}' Text='Day' Margin='0,0,14,0'/>
       <Border Width='10' Height='10' CornerRadius='3' Background='#8B7CF6' Margin='0,0,6,0'/><TextBlock Style='{StaticResource Muted}' Text='Night'/>
      </StackPanel>
     </Grid>
     <Canvas x:Name='Timeline' Width='720' Height='26' HorizontalAlignment='Left' ClipToBounds='True'/>
     <Canvas x:Name='TimeLabels' Width='720' Height='18' HorizontalAlignment='Left' Margin='0,6,0,10'/>
     <Grid>
      $(X-NightRow 'Night from')
     </Grid>
     <Grid Margin='0,10,0,0'>
      $(X-YouTubeRow 'YouTube at night')
     </Grid>
    </StackPanel>
   </Border>
   <Border Style='{StaticResource Card}' Padding='20,6'>
    <StackPanel>
     <Grid Margin='0,8,0,0'>
      <Grid.ColumnDefinitions><ColumnDefinition Width='110'/><ColumnDefinition Width='*'/><ColumnDefinition Width='12'/><ColumnDefinition Width='90'/><ColumnDefinition Width='12'/><ColumnDefinition Width='90'/><ColumnDefinition Width='12'/><ColumnDefinition Width='120'/><ColumnDefinition Width='12'/><ColumnDefinition Width='80'/></Grid.ColumnDefinitions>
      <TextBlock Style='{StaticResource Muted}' FontSize='11' Text='SITUATION'/>
      <TextBlock Style='{StaticResource Muted}' FontSize='11' Text='POWER MODE' Grid.Column='1'/>
      <TextBlock Style='{StaticResource Muted}' FontSize='11' Text='REFRESH' Grid.Column='3'/>
      <TextBlock Style='{StaticResource Muted}' FontSize='11' Text='PROCESSOR' Grid.Column='5'/>
      <TextBlock Style='{StaticResource Muted}' FontSize='11' Text='MAX BRIGHTNESS' Grid.Column='7'/>
      <TextBlock Style='{StaticResource Muted}' FontSize='11' Text='ENERGY SAVER' Grid.Column='9'/>
     </Grid>
     $(X-Row 'PI' 'Plugged in' '#F2F2F2')
     $(X-Row 'BD' 'Battery · day' '#F5B544')
     $(X-Row 'BN' 'Battery · night' '#C4BBFF' -Last)
    </StackPanel>
   </Border>
  </StackPanel>
 </Grid>
 <Grid>
  <StackPanel Orientation='Horizontal' VerticalAlignment='Center'>
   <CheckBox x:Name='ChkRun' Style='{StaticResource Switch}' Content='Run in background' Margin='0,0,24,0'/>
   <CheckBox x:Name='ChkLog' Style='{StaticResource Switch}' Content='Log battery drain'/>
  </StackPanel>
  <StackPanel Orientation='Horizontal' HorizontalAlignment='Right'>
   <TextBlock x:Name='TxtStatus' Style='{StaticResource Muted}' VerticalAlignment='Center' Margin='0,0,16,0'/>
   <Button x:Name='BtnReset' Style='{StaticResource Secondary}' Content='Reset' Margin='0,0,8,0'/>
   <Button x:Name='BtnReport' Style='{StaticResource Secondary}' Content='Battery report' Margin='0,0,8,0'/>
   <Button x:Name='BtnSave' Style='{StaticResource Primary}' Content='Save &amp; apply'/>
  </StackPanel>
 </Grid>
</StackPanel>
</Border>
"@
}

# ---------- Look C: compact flyout ----------
function Get-FlyoutXaml {
@"
<StackPanel Width='380'>
 <StackPanel Margin='18,16,18,14'>
  <Grid Margin='0,0,0,14'>
   <StackPanel Orientation='Horizontal' VerticalAlignment='Center'>$(X-Icon $BoltPath '#60CDFF')<TextBlock Text='Power Scheduler' FontWeight='SemiBold' VerticalAlignment='Center'/></StackPanel>
   <ComboBox x:Name='LookPick' Width='160' HorizontalAlignment='Right'/>
  </Grid>
  <Border Style='{StaticResource Card}' Padding='14' Margin='0,0,0,14'>
   <StackPanel>
    <Grid>
     <TextBlock x:Name='TxtSituation' Style='{StaticResource Muted}' FontSize='13' VerticalAlignment='Bottom' Margin='0,0,0,4'/>
     <TextBlock x:Name='TxtBattPct' FontSize='26' FontWeight='SemiBold' HorizontalAlignment='Right'/>
    </Grid>
    $(X-BattBar 6)
    <TextBlock x:Name='TxtDrain' Style='{StaticResource Muted}' Margin='0,8,0,0'/>
    <TextBlock x:Name='TxtExtra' Style='{StaticResource Muted}' Margin='0,2,0,0'/>
   </StackPanel>
  </Border>
  <Border Background='{StaticResource BChip}' CornerRadius='8' Padding='4' Margin='0,0,0,14'>
   <UniformGrid Columns='3'>
    <RadioButton x:Name='TabPI' GroupName='tabs' Style='{StaticResource Seg}' Content='Plugged in'/>
    <RadioButton x:Name='TabBD' GroupName='tabs' Style='{StaticResource Seg}' Content='Day'/>
    <RadioButton x:Name='TabBN' GroupName='tabs' Style='{StaticResource Seg}' Content='Night'/>
   </UniformGrid>
  </Border>
  <Grid>
   <Border x:Name='PanelPI' Visibility='Collapsed'>$(X-Profile 'PI')</Border>
   <Border x:Name='PanelBD' Visibility='Collapsed'>$(X-Profile 'BD')</Border>
   <Border x:Name='PanelBN' Visibility='Collapsed'>$(X-Profile 'BN')</Border>
  </Grid>
  <Grid Margin='0,16,0,0'>
   <TextBlock Text='Night hours' Style='{StaticResource Muted}' FontSize='13' VerticalAlignment='Center'/>
   <StackPanel Orientation='Horizontal' HorizontalAlignment='Right'>
    <TextBox x:Name='NightStart'/>
    <TextBlock Text='–' Margin='8,0' VerticalAlignment='Center'/>
    <TextBox x:Name='NightEnd'/>
   </StackPanel>
  </Grid>
  <Grid Margin='0,10,0,0'>
   <TextBlock Text='YouTube at night' Style='{StaticResource Muted}' FontSize='13' VerticalAlignment='Center'/>
   <StackPanel Orientation='Horizontal' HorizontalAlignment='Right'>
    <ComboBox x:Name='YtQuality' Width='90' Margin='0,0,12,0'/>
    <Button x:Name='BtnYt' Style='{StaticResource Link}' Content='Copy script'/>
   </StackPanel>
  </Grid>
  <Grid Margin='0,10,0,0'>
   <TextBlock Text='YouTube hours' Style='{StaticResource Muted}' FontSize='13' VerticalAlignment='Center'/>
   <StackPanel Orientation='Horizontal' HorizontalAlignment='Right'>
    <TextBox x:Name='YtStart'/>
    <TextBlock Text='–' Margin='8,0' VerticalAlignment='Center'/>
    <TextBox x:Name='YtEnd'/>
   </StackPanel>
  </Grid>
 </StackPanel>
 <Border Background='{StaticResource BFoot}' BorderBrush='{StaticResource BCardBorder}' BorderThickness='0,1,0,0' Padding='18,14'>
  <StackPanel>
   <Grid Margin='0,0,0,10'><TextBlock Text='Run in background' VerticalAlignment='Center' FontSize='13'/><CheckBox x:Name='ChkRun' Style='{StaticResource Switch}' HorizontalAlignment='Right'/></Grid>
   <Grid Margin='0,0,0,10'><TextBlock Text='Log battery drain' VerticalAlignment='Center' FontSize='13'/><CheckBox x:Name='ChkLog' Style='{StaticResource Switch}' HorizontalAlignment='Right'/></Grid>
   <TextBlock x:Name='TxtStatus' Style='{StaticResource Muted}' TextWrapping='Wrap' Margin='0,0,0,6'/>
   <Grid>
    <StackPanel Orientation='Horizontal' VerticalAlignment='Center'>
     <Button x:Name='BtnReport' Style='{StaticResource Link}' Content='Battery report' Margin='0,0,16,0'/>
     <Button x:Name='BtnReset' Style='{StaticResource Link}' Content='Reset'/>
    </StackPanel>
    <Button x:Name='BtnSave' Style='{StaticResource Primary}' Content='Save &amp; apply' HorizontalAlignment='Right'/>
   </Grid>
  </StackPanel>
 </Border>
</StackPanel>
"@
}

function New-AppWindow($look) {
    $t = $Themes[$look]
    $body = switch ($look) { 'Dark' { Get-DarkXaml } 'Flyout' { Get-FlyoutXaml } default { Get-LightXaml } }
    $xaml = @"
<Window xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml'
 Title='Power Scheduler' SizeToContent='WidthAndHeight' ResizeMode='CanMinimize' WindowStartupLocation='CenterScreen'
 Background='$($t.Bg)' Foreground='$($t.Fg)' FontFamily='Segoe UI Variable Text, Segoe UI' FontSize='14' UseLayoutRounding='True'>
$(Get-ResXaml $t)
<Grid>
$body
<Border x:Name='Toast' Background='{StaticResource BAccent}' CornerRadius='8' Padding='18,10' HorizontalAlignment='Center' VerticalAlignment='Top' Margin='0,14,0,0' Visibility='Collapsed' IsHitTestVisible='False'>
 <Border.Effect><DropShadowEffect BlurRadius='18' ShadowDepth='2' Opacity='0.3'/></Border.Effect>
 <TextBlock x:Name='TxtToast' Foreground='{StaticResource BOnAccent}' FontWeight='SemiBold'/>
</Border>
</Grid>
</Window>
"@
    $w = [Windows.Markup.XamlReader]::Parse($xaml)
    $w.Add_SourceInitialized({ param($s, $e)
        if (-not $script:ShellOk) { return }
        try {
            $h = (New-Object System.Windows.Interop.WindowInteropHelper $s).Handle
            $cmd = "`"$Schtasks`" /run /tn $UiTask"
            [PSApp.Shell]::SetWindow($h, $AppId, $cmd, "$AppDir\PowerScheduler.ico,0", 'Power Scheduler')
        } catch {} })
    try { if (Test-Path "$AppDir\PowerScheduler.ico") { $w.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]"$AppDir\PowerScheduler.ico") } } catch {}
    if ($t.Dark) {
        $w.Add_SourceInitialized({ param($s, $e)
            try { [PSNative]::DarkTitle((New-Object System.Windows.Interop.WindowInteropHelper $s).Handle) | Out-Null } catch {} })
    }
    if ($look -eq 'Flyout') {
        $w.WindowStartupLocation = 'Manual'
        $w.Add_Loaded({ param($s, $e)
            $wa = [System.Windows.SystemParameters]::WorkArea
            $s.Left = $wa.Right - $s.ActualWidth - 12; $s.Top = $wa.Bottom - $s.ActualHeight - 12 })
    }
    $w
}

# ---------------- Window logic (shared by all looks) ----------------
$BrushConv = New-Object System.Windows.Media.BrushConverter
$DayBrush = $BrushConv.ConvertFromString('#F5B544'); $NightBrush = $BrushConv.ConvertFromString('#8B7CF6')

function E($n) { $script:win.FindName($n) }
function Set-Text($n, $v) { $e = E $n; if ($e) { $e.Text = [string]$v } }
function Res($k) { $script:win.Resources[$k] }
function Fmt-Hours($h) {
    if (-not $h) { return $null }
    $m = [int][math]::Round([double]$h * 60)
    '{0} h {1:00} m' -f [math]::Floor($m / 60), ($m % 60)
}
function Star([double]$v) { New-Object System.Windows.GridLength -ArgumentList $v, ([System.Windows.GridUnitType]::Star) }

function Update-BrightLabel($k) {
    $s = E "${k}Bright"; if (-not $s) { return }
    $v = [int]$s.Value
    Set-Text "${k}BrightVal" $(if ($v -ge 100) { 'No cap' } else { "$v%" })
}

function Show-Config($cfg) {
    $script:loading = $true
    foreach ($sit in $KeyMap.Keys) {
        $k = $KeyMap[$sit]; $p = $cfg.Profiles.$sit
        $m = E "${k}Mode"; $m.ItemsSource = [string[]]@($ModeGuids.Keys); $m.SelectedItem = [string]$p.PowerMode
        $h = E "${k}Hz";   $h.ItemsSource = [string[]]$RefreshOptions;   $h.SelectedItem = [string]$p.Refresh
        $cp = E "${k}Cpu"; $cp.ItemsSource = [string[]]$CpuOptions;      $cp.SelectedItem = [string]$p.CpuLimit
        (E "${k}ES").IsChecked = [bool]$p.EnergySaver
        (E "${k}Bright").Value = [double]$p.MaxBrightness
        Update-BrightLabel $k
    }
    (E 'NightStart').Text = [string]$cfg.NightStart
    (E 'NightEnd').Text   = [string]$cfg.NightEnd
    (E 'YtStart').Text    = [string]$cfg.YouTubeStart
    (E 'YtEnd').Text      = [string]$cfg.YouTubeEnd
    (E 'ChkRun').IsChecked = [bool]$cfg.Enabled
    (E 'ChkLog').IsChecked = [bool]$cfg.LogDrain
    $yq = E 'YtQuality'; $yq.ItemsSource = [string[]]@($YtOptions.Keys); $yq.SelectedItem = [string]$cfg.YouTubeQuality
    $lp = E 'LookPick'; $lp.ItemsSource = [string[]]@($LookNames.Values); $lp.SelectedItem = $LookNames[$script:Look]
    $script:loading = $false
}

function Read-Form {
    $re = '^([01]?\d|2[0-3]):[0-5]\d$'
    $ns = (E 'NightStart').Text.Trim(); $ne = (E 'NightEnd').Text.Trim()
    if ($ns -notmatch $re -or $ne -notmatch $re) { Set-Text TxtStatus 'Night times must look like 21:30'; return $null }
    $ys = (E 'YtStart').Text.Trim(); $ye = (E 'YtEnd').Text.Trim()
    if ($ys -notmatch $re -or $ye -notmatch $re) { Set-Text TxtStatus 'YouTube times must look like 22:30'; Show-Toast 'YouTube times must look like 22:30' -IsError; return $null }
    $cfg = Get-DefaultConfig
    foreach ($sit in $KeyMap.Keys) {
        $k = $KeyMap[$sit]
        $cfg.Profiles.$sit.PowerMode     = [string](E "${k}Mode").SelectedItem
        $cfg.Profiles.$sit.Refresh       = [string](E "${k}Hz").SelectedItem
        $cfg.Profiles.$sit.MaxBrightness = [int](E "${k}Bright").Value
        $cfg.Profiles.$sit.CpuLimit      = [string](E "${k}Cpu").SelectedItem
        $cfg.Profiles.$sit.EnergySaver   = ($k -ne 'PI') -and [bool](E "${k}ES").IsChecked
    }
    $cfg.NightStart = ([TimeSpan]$ns).ToString('hh\:mm')
    $cfg.NightEnd   = ([TimeSpan]$ne).ToString('hh\:mm')
    $cfg.Enabled    = [bool](E 'ChkRun').IsChecked
    $cfg.LogDrain   = [bool](E 'ChkLog').IsChecked
    $cfg.Look       = $script:Look
    $cfg.YouTubeQuality = [string](E 'YtQuality').SelectedItem
    $cfg.YouTubeStart   = ([TimeSpan]$ys).ToString('hh\:mm')
    $cfg.YouTubeEnd     = ([TimeSpan]$ye).ToString('hh\:mm')
    $cfg
}

function Get-ArcGeometry([double]$pct) {
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($pct -ge 99.5) { return [System.Windows.Media.Geometry]::Parse('M70,10 A60,60 0 1 1 69.99,10') }
    $a = [math]::Max($pct, 0.5) / 100 * 2 * [math]::PI
    $x = 70 + 60 * [math]::Sin($a); $y = 70 - 60 * [math]::Cos($a)
    $large = if ($pct -gt 50) { 1 } else { 0 }
    [System.Windows.Media.Geometry]::Parse([string]::Format($inv, 'M70,10 A60,60 0 {0} 1 {1:0.##},{2:0.##}', $large, $x, $y))
}

function Draw-Timeline {
    $c = E 'Timeline'; $lab = E 'TimeLabels'
    if (-not $c -or -not $lab) { return }
    $re = '^([01]?\d|2[0-3]):[0-5]\d$'
    $nsT = (E 'NightStart').Text.Trim(); $neT = (E 'NightEnd').Text.Trim()
    if ($nsT -notmatch $re -or $neT -notmatch $re) { return }
    $ns = ([TimeSpan]$nsT).TotalHours; $ne = ([TimeSpan]$neT).TotalHours
    $W = $c.Width; $H = $c.Height
    $c.Children.Clear(); $lab.Children.Clear()
    $segs = if ($ns -gt $ne) { @(@(0, $ne, 'n'), @($ne, $ns, 'd'), @($ns, 24, 'n')) } else { @(@(0, $ns, 'd'), @($ns, $ne, 'n'), @($ne, 24, 'd')) }
    foreach ($s in $segs) {
        if ($s[1] -le $s[0]) { continue }
        $r = New-Object System.Windows.Shapes.Rectangle
        $r.Width = ($s[1] - $s[0]) / 24 * $W; $r.Height = $H
        $r.Fill = if ($s[2] -eq 'n') { $NightBrush } else { $DayBrush }
        [System.Windows.Controls.Canvas]::SetLeft($r, $s[0] / 24 * $W)
        [void]$c.Children.Add($r)
    }
    $now = (Get-Date).TimeOfDay.TotalHours
    $mk = New-Object System.Windows.Shapes.Rectangle
    $mk.Width = 3; $mk.Height = $H; $mk.Fill = Res 'BFg'
    [System.Windows.Controls.Canvas]::SetLeft($mk, $now / 24 * $W - 1.5)
    [void]$c.Children.Add($mk)
    foreach ($h in (@(0, $ne, $ns, 24) | Sort-Object -Unique)) {
        $tb = New-Object System.Windows.Controls.TextBlock
        $tb.Text = if ($h -ge 24) { '24:00' } else { [TimeSpan]::FromHours($h).ToString('hh\:mm') }
        $tb.FontSize = 11; $tb.Foreground = Res 'BMuted'
        [System.Windows.Controls.Canvas]::SetLeft($tb, [math]::Min([math]::Max($h / 24 * $W - 16, 0), $W - 34))
        [void]$lab.Children.Add($tb)
    }
}

function Update-Live($i) {
    if (-not $i) { return }
    $low  = (-not $i.OnAC) -and ($i.Pct -lt 20)
    $fill = if ($low) { Res 'BWarn' } else { Res 'BAccent' }
    $left = Fmt-Hours $i.HoursLeft
    Set-Text TxtSituation $SitNames[$i.Situation]
    Set-Text TxtNow $(if ($script:Look -eq 'Dark') { (Get-Date).ToString('ddd d MMM · HH:mm') } else { 'RIGHT NOW · ' + (Get-Date).ToString('HH:mm') })
    Set-Text ChipMode $i.Mode
    Set-Text ChipHz "$($i.Hz) Hz"
    Set-Text ChipBright "Brightness $($i.Brightness)%"
    $cpuTxt = if ($i.CpuLimit -and $i.CpuLimit -ne 'No limit') { "processor max $($i.CpuLimit)" } else { 'no processor limit' }
    $extra  = $cpuTxt + ' · Energy Saver ' + $(if ($i.EnergySaver) { 'on' } else { 'off' })
    Set-Text TxtExtra ($extra.Substring(0, 1).ToUpper() + $extra.Substring(1))
    Set-Text TxtSummary "$($i.Mode) · $($i.Hz) Hz · brightness $($i.Brightness)% · $extra"
    Set-Text TxtBattPct "$($i.Pct)%"
    Set-Text TxtBattSub $(if ($i.OnAC) { 'charging' } else { 'on battery' })
    Set-Text TxtDrain $(if ($i.OnAC) { 'On charger' } elseif ($i.UseW) { "$($i.UseW) W drain · about $left left" } else { 'Measuring drain…' })
    Set-Text TxtDrainW $(if ($i.OnAC) { '–' } elseif ($i.UseW) { "$($i.UseW) W" } else { '…' })
    Set-Text TxtTimeLeft $(if ($i.OnAC) { 'Charging' } elseif ($left) { $left } else { '…' })
    $bf = E 'BattFill'; if ($bf) { $bf.Background = $fill }
    $fc = E 'BattFillCol'
    if ($fc) {
        $pct = [math]::Min([math]::Max([double]$i.Pct, 0), 100)
        $fc.Width = Star ([math]::Max($pct, 0.5)); (E 'BattRestCol').Width = Star ([math]::Max(100 - $pct, 0.01))
    }
    $arc = E 'BattArc'; if ($arc) { $arc.Data = Get-ArcGeometry ([double]$i.Pct); $arc.Stroke = $fill }
    foreach ($sit in $KeyMap.Keys) {
        $k = $KeyMap[$sit]; $card = E "Card$k"
        if ($card) {
            $act = $sit -eq $i.Situation
            $card.BorderBrush     = if ($act) { Res 'BAccent' } else { Res 'BCardBorder' }
            $card.BorderThickness = New-Object System.Windows.Thickness ($(if ($act) { 2 } else { 1 }))
            (E "Badge$k").Visibility = if ($act) { 'Visible' } else { 'Collapsed' }
        }
    }
    Draw-Timeline
}

function Show-Toast([string]$msg, [switch]$IsError) {
    $t = E 'Toast'; if (-not $t) { return }
    Set-Text TxtToast $msg
    $t.Background = if ($IsError) { Res 'BWarn' } else { Res 'BAccent' }
    $t.Visibility = 'Visible'
    $t.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Object System.Windows.Media.Animation.DoubleAnimation -ArgumentList ([double]0), ([double]1), (New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(180)))))
    if ($script:toastTimer) { $script:toastTimer.Stop() }
    $script:toastTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:toastTimer.Interval = [TimeSpan]::FromSeconds(3)
    $script:toastTimer.Add_Tick({ $script:toastTimer.Stop(); $tt = E 'Toast'; if ($tt) { $tt.Visibility = 'Collapsed' } })
    $script:toastTimer.Start()
}

function Refresh-Live([switch]$Force) {
    try { $i = if ($Force) { Invoke-Rules -ForceScreen -NoLog } else { Invoke-Rules -NoLog }; Update-Live $i; $i }
    catch { Set-Text TxtStatus "Error: $($_.Exception.Message)"; $null }
}

# ---------------- Main loop (re-opens the window when the look changes) ----------------
$script:reopen = $true; $script:pending = $null
while ($script:reopen) {
    $script:reopen = $false
    $cfg = if ($script:pending) { $script:pending } else { Get-Config }
    $script:pending = $null
    $script:Look = if ($Themes.ContainsKey([string]$cfg.Look)) { [string]$cfg.Look } else { 'Light' }
    $script:win = New-AppWindow $script:Look

    Show-Config $cfg

    foreach ($k in $KeyMap.Values) {
        $s = E "${k}Bright"; $s.Tag = $k
        $s.Add_ValueChanged({ param($sender, $e) Update-BrightLabel $sender.Tag })
        $tab = E "Tab$k"
        if ($tab) {
            $tab.Tag = $k
            $tab.Add_Checked({ param($sender, $e)
                foreach ($kk in 'PI', 'BD', 'BN') { (E "Panel$kk").Visibility = if ($kk -eq $sender.Tag) { 'Visible' } else { 'Collapsed' } } })
        }
    }
    (E 'NightStart').Add_TextChanged({ Draw-Timeline })
    (E 'NightEnd').Add_TextChanged({ Draw-Timeline })

    (E 'BtnSave').Add_Click({
        $b = E 'BtnSave'
        $c = Read-Form
        if (-not $c) { Show-Toast 'Check the night times – they should look like 21:30' -IsError; return }
        $b.IsEnabled = $false; $b.Content = 'Saving…'
        $script:win.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)   # show "Saving…" now
        try {
            Save-Config $c
            if ($c.Enabled) { Install-Task } else { Remove-Task }
            $i = Refresh-Live -Force
            $now = (Get-Date).ToString('HH:mm')
            Set-Text TxtStatus ('Saved and applied · ' + $now)
            $sit = if ($i) { $SitNames[$i.Situation] } else { 'current' }
            Show-Toast ("✓  Settings saved · $sit settings applied at $now")
            $b.Content = '✓  Saved'
        } catch {
            Set-Text TxtStatus "Could not apply: $($_.Exception.Message)"
            Show-Toast "Could not apply: $($_.Exception.Message)" -IsError
            $b.Content = 'Save & apply'
        }
        $b.IsEnabled = $true
        if ($script:btnTimer) { $script:btnTimer.Stop() }
        $script:btnTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:btnTimer.Interval = [TimeSpan]::FromSeconds(2.5)
        $script:btnTimer.Add_Tick({ $script:btnTimer.Stop(); $bb = E 'BtnSave'; if ($bb) { $bb.Content = 'Save & apply' } })
        $script:btnTimer.Start()
    })
    (E 'BtnReset').Add_Click({ Show-Config (Get-DefaultConfig); Draw-Timeline; Set-Text TxtStatus 'Defaults loaded – press Save & apply to use them'; Show-Toast 'Defaults loaded – press Save & apply to use them' })
    (E 'BtnYt').Add_Click({
        $c = Read-Form; if (-not $c) { return }
        $js = Get-YouTubeScript $c
        try { $js | Set-Content "$AppDir\youtube-night.user.js" -Encoding UTF8 } catch {}
        Set-Clipboard -Value $js
        $url = 'file:///' + ("$AppDir\youtube-night.user.js" -replace '\\', '/')
        [System.Windows.MessageBox]::Show("The YouTube script is copied to the clipboard, set to $($c.YouTubeQuality) from $($c.YouTubeStart) to $($c.YouTubeEnd).`r`n`r`nOne-time setup - install a userscript add-on:`r`n  Firefox: Violentmonkey (addons.mozilla.org)`r`n  Chrome, Edge, Brave: Tampermonkey (from your browser's extension store). In Chrome and Edge, open the extension's Details and turn on 'Allow User Scripts'.`r`n`r`nThen:`r`n1. Click the add-on's icon and create a new script`r`n2. Select all, paste, and press Ctrl+S`r`n`r`nOr open this address in the browser and click Install:`r`n$url`r`n(Firefox: turn on 'Access local files' for Violentmonkey in about:addons. Chrome/Edge/Brave: turn on 'Allow access to file URLs' in the add-on's Details.)`r`n`r`nAfter changing the YouTube times or quality, do this again - it replaces the old script.", 'YouTube at night') | Out-Null
    })
    (E 'BtnReport').Add_Click({ [System.Windows.MessageBox]::Show((Get-BatteryReport), 'Battery report') | Out-Null })
    (E 'LookPick').Add_SelectionChanged({ param($sender, $e)
        if ($script:loading) { return }
        $name = [string]$sender.SelectedItem
        $key = ($LookNames.GetEnumerator() | Where-Object { $_.Value -eq $name } | Select-Object -First 1).Key
        if (-not $key -or $key -eq $script:Look) { return }
        $p = Read-Form; if (-not $p) { $p = Get-Config }
        $p.Look = $key
        $disk = Get-Config; $disk.Look = $key; Save-Config $disk
        $script:pending = $p; $script:reopen = $true
        $script:win.Close()
    })

    $info = Refresh-Live
    $tabKey = if ($info) { $KeyMap[$info.Situation] } else { 'BD' }
    $tab = E ('Tab' + $tabKey); if ($tab) { $tab.IsChecked = $true }
    if ($firstRun) { Set-Text TxtStatus 'Installed with the default rules'; $firstRun = $false }

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds(60)
    $timer.Add_Tick({ Refresh-Live | Out-Null })
    $timer.Start()
    [void]$script:win.ShowDialog()
    $timer.Stop()
}
