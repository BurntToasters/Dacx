#requires -Version 5.1
# Windows-only E2E for open-file handoff (see test/e2e/audit13_windows_handoff.failures.md).
# Starts a main window and a --new-instance window, then checks which process
# serves the open-file pipe. Writes a JSON report. Stops only the pids it started.
#
#   -Exe build\windows\x64\runner\Debug\dacx.exe
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Exe,
  [int]$WindowSeconds = 60,
  [int]$CloseSeconds = 30,
  [int]$PipeSeconds = 10,
  [int]$PipeProbes = 20,
  [string]$Out = 'test-results/e2e/windows-latest/windows-handoff.json'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class OpenFileHandoff {
  delegate bool EnumProc(IntPtr hwnd, IntPtr lparam);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", SetLastError = true)] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  public static extern IntPtr CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr template);
  [DllImport("kernel32.dll", SetLastError = true)]
  public static extern bool GetNamedPipeServerProcessId(IntPtr pipe, out uint pid);
  [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CloseHandle(IntPtr h);
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool GetUserName(StringBuilder buffer, ref int size);
  public static IntPtr Find(int pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows(delegate(IntPtr h, IntPtr l) {
      uint owner;
      GetWindowThreadProcessId(h, out owner);
      if (owner != (uint)pid || !IsWindowVisible(h)) return true;
      StringBuilder name = new StringBuilder(256);
      GetClassName(h, name, 256);
      if (name.ToString() != "FLUTTER_RUNNER_WIN32_WINDOW") return true;
      found = h;
      return false;
    }, IntPtr.Zero);
    return found;
  }
  public static string UserSuffix() {
    int len = 256;
    StringBuilder buf = new StringBuilder(len);
    if (!GetUserName(buf, ref len) || len <= 1) return "";
    string name = buf.ToString();
    char[] chars = name.ToCharArray();
    for (int i = 0; i < chars.Length; i++) {
      char c = chars[i];
      if (c == '\\' || c == '/' || c == ':' || c == ' ') chars[i] = '_';
    }
    return new string(chars);
  }
}
'@

$Exe = (Resolve-Path -LiteralPath $Exe).Path
$exeDir = Split-Path -Parent $Exe
$exeName = [IO.Path]::GetFileNameWithoutExtension($Exe)
$Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
New-Item -ItemType Directory -Force (Split-Path $Out) | Out-Null

$suffix = [OpenFileHandoff]::UserSuffix()
$pipeName = '\\.\pipe\run.rosie.dacx.openfile'
if ($suffix) { $pipeName = "$pipeName.$suffix" }

$started = New-Object System.Collections.Generic.List[object]
$problems = New-Object System.Collections.Generic.List[string]
$pipePids = @()
$pidA = $null
$pidB = $null
$pidC = $null
$cAlive = $false
$cWindow = $false
$cPipePid = @()

function Start-Dacx([string[]]$Arguments) {
  $start = @{
    FilePath = $Exe
    WorkingDirectory = $exeDir
    PassThru = $true
  }
  if ($Arguments) { $start.ArgumentList = $Arguments }
  $process = Start-Process @start
  $null = $process.Handle
  $started.Add($process) | Out-Null
  return $process
}

function Wait-Window($Process, [int]$Seconds) {
  $watch = [Diagnostics.Stopwatch]::StartNew()
  while ($watch.Elapsed.TotalSeconds -lt $Seconds -and -not $Process.HasExited) {
    $hwnd = [OpenFileHandoff]::Find($Process.Id)
    if ($hwnd -ne [IntPtr]::Zero) { return $hwnd }
    Start-Sleep -Milliseconds 50
  }
  return [IntPtr]::Zero
}

function Wait-Exit($Process, [int]$Seconds) {
  $watch = [Diagnostics.Stopwatch]::StartNew()
  while ($watch.Elapsed.TotalSeconds -lt $Seconds) {
    if ($Process.HasExited) { return $true }
    Start-Sleep -Milliseconds 50
  }
  return $Process.HasExited
}

function Read-PipeServerPid([int]$Seconds) {
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $genericWrite = [uint32]0x40000000
  while ($watch.Elapsed.TotalSeconds -lt $Seconds) {
    $handle = [OpenFileHandoff]::CreateFile(
      $pipeName, $genericWrite, [uint32]0, [IntPtr]::Zero, [uint32]3, [uint32]0, [IntPtr]::Zero)
    if ($handle -ne [IntPtr]::new(-1)) {
      $serverPid = [uint32]0
      $ok = [OpenFileHandoff]::GetNamedPipeServerProcessId($handle, [ref]$serverPid)
      [void][OpenFileHandoff]::CloseHandle($handle)
      if ($ok -and $serverPid -ne 0) { return [int]$serverPid }
    }
    Start-Sleep -Milliseconds 50
  }
  return $null
}

function Send-Close([IntPtr]$Hwnd) {
  if (-not [OpenFileHandoff]::PostMessage($Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)) {
    throw 'WM_CLOSE could not be posted. Run the script at the same privilege level as Dacx.'
  }
}

try {
  $running = @(Get-Process -Name $exeName -ErrorAction SilentlyContinue)
  if ($running.Count) {
    throw 'Close every running Dacx before this test.'
  }

  $appA = Start-Dacx $null
  $pidA = $appA.Id
  $hwndA = Wait-Window $appA $WindowSeconds
  if ($hwndA -eq [IntPtr]::Zero) { throw 'Main window A never showed its window.' }

  $appB = Start-Dacx @('--new-instance')
  $pidB = $appB.Id
  $hwndB = Wait-Window $appB $WindowSeconds
  if ($hwndB -eq [IntPtr]::Zero) { throw 'Secondary window B never showed its window.' }

  for ($i = 1; $i -le $PipeProbes; $i++) {
    $serverPid = Read-PipeServerPid $PipeSeconds
    $pipePids += $serverPid
    if ($null -eq $serverPid) {
      $problems.Add("pipe probe $i did not connect") | Out-Null
    } elseif ($serverPid -ne $pidA) {
      $problems.Add("pipe probe $i was served by pid $serverPid, not A ($pidA)") | Out-Null
    }
  }

  Send-Close $hwndA
  if (-not (Wait-Exit $appA $CloseSeconds)) {
    throw 'Main window A did not exit after WM_CLOSE.'
  }
  if ($appB.HasExited) { throw 'Secondary window B exited when A closed.' }

  $appC = Start-Dacx $null
  $pidC = $appC.Id
  $hwndC = Wait-Window $appC $WindowSeconds
  $cAlive = -not $appC.HasExited
  $cWindow = $hwndC -ne [IntPtr]::Zero
  if (-not $cAlive) { $problems.Add('C exited instead of staying alive') | Out-Null }
  if (-not $cWindow) { $problems.Add('C never showed a window') | Out-Null }
  if ($cAlive -and $cWindow) {
    $cPipePids = @()
    for ($i = 1; $i -le $PipeProbes; $i++) {
      $serverPid = Read-PipeServerPid $PipeSeconds
      $cPipePids += $serverPid
      if ($null -eq $serverPid) {
        $problems.Add("after A closed, pipe probe $i did not connect") | Out-Null
      } elseif ($serverPid -ne $pidC) {
        $problems.Add("after A closed, pipe probe $i was served by pid $serverPid, not C ($pidC)") | Out-Null
      }
    }
    $cPipePid = $cPipePids
  }
} catch {
  $problems.Add($_.Exception.Message) | Out-Null
} finally {
  foreach ($process in $started) {
    if ($null -ne $process -and -not $process.HasExited) {
      Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
    }
  }
}

$failed = $problems.Count -gt 0
$report = [ordered]@{
  schema = 'dacx.e2e.windows-handoff.v1'
  exeSha256 = (Get-FileHash -LiteralPath $Exe -Algorithm SHA256).Hash
  exeVersion = (Get-Item -LiteralPath $Exe).VersionInfo.ProductVersion
  windows = [Environment]::OSVersion.Version.ToString()
  pipeName = $pipeName
  pidA = $pidA
  pidB = $pidB
  pidC = $pidC
  pipePids = $pipePids
  cAlive = $cAlive
  cWindow = $cWindow
  cPipePids = $cPipePid
  problems = @($problems)
  status = if ($failed) { 'failed' } else { 'passed' }
}
$report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $Out -Encoding UTF8
Write-Host "$($report.status): $Out"
exit [int]$failed
