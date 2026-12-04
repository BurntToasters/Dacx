#requires -Version 5.1
# Windows-only E2E for `npm run wc` (see launch-vs-devshell.failures.md).
# Opens a fresh console, drives the dev shell with real console input and a
# console Ctrl+C event, and writes a JSON report plus its SHA-256.
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Repo,
  [Parameter(Mandatory = $true)][string]$Out,
  [switch]$InConsole
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Repo = (Resolve-Path -LiteralPath $Repo).Path
if (-not $InConsole) {
  $Out = [IO.Path]::GetFullPath($Out)
  New-Item -ItemType Directory -Force (Split-Path $Out) | Out-Null
  Remove-Item -LiteralPath $Out, "$Out.error" -ErrorAction SilentlyContinue
  # WaitForExit, not -Wait: -Wait also waits for orphaned descendants.
  $child = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -PassThru -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"",
    '-Repo', "`"$Repo`"", '-Out', "`"$Out`"", '-InConsole'
  )
  $child.WaitForExit()
  if (-not (Test-Path -LiteralPath $Out)) {
    $detail = Get-Content -Raw -LiteralPath "$Out.error" -ErrorAction SilentlyContinue
    throw "E2E console exited $($child.ExitCode) without a report. $detail"
  }
  Get-Content -Raw -LiteralPath $Out
  exit $child.ExitCode
}

trap {
  [IO.File]::WriteAllText("$Out.error", ($_ | Out-String))
  exit 2
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class DacxWcConsole {
  [StructLayout(LayoutKind.Explicit, CharSet = CharSet.Unicode)]
  struct INPUT_RECORD {
    [FieldOffset(0)] public ushort EventType;
    [FieldOffset(4)] public int KeyDown;
    [FieldOffset(8)] public ushort RepeatCount;
    [FieldOffset(10)] public ushort VirtualKeyCode;
    [FieldOffset(12)] public ushort VirtualScanCode;
    [FieldOffset(14)] public char UnicodeChar;
    [FieldOffset(16)] public uint ControlKeyState;
  }
  [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
  [DllImport("kernel32.dll")] static extern bool GetConsoleMode(IntPtr h, out uint m);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
  static extern bool WriteConsoleInputW(IntPtr h, INPUT_RECORD[] r, uint n, out uint written);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern short VkKeyScanW(char c);
  [DllImport("kernel32.dll")] public static extern bool GenerateConsoleCtrlEvent(uint ev, uint group);
  [DllImport("kernel32.dll")] public static extern bool SetConsoleCtrlHandler(IntPtr h, bool add);
  [DllImport("kernel32.dll")] static extern uint GetConsoleProcessList(uint[] ids, uint n);

  public static uint InputMode() {
    uint mode; GetConsoleMode(GetStdHandle(-10), out mode); return mode;
  }
  public static uint[] AttachedProcesses() {
    uint[] ids = new uint[256];
    uint n = GetConsoleProcessList(ids, 256);
    Array.Resize(ref ids, (int)n);
    return ids;
  }
  static INPUT_RECORD Key(char c, ushort vk, uint ctrl, bool down) {
    INPUT_RECORD r = new INPUT_RECORD();
    r.EventType = 1; r.KeyDown = down ? 1 : 0; r.RepeatCount = 1;
    r.VirtualKeyCode = vk; r.UnicodeChar = c; r.ControlKeyState = ctrl;
    return r;
  }
  public static void Type(string text) {
    foreach (char c in text) {
      ushort vk; uint ctrl = 0;
      if (c == '\r') { vk = 0x0D; }
      else if (c == '\x03') { vk = 0x43; ctrl = 0x0008; }
      else {
        short scan = VkKeyScanW(c);
        vk = (ushort)(scan & 0xFF);
        if ((scan & 0x100) != 0) ctrl |= 0x0010;
      }
      INPUT_RECORD[] pair = { Key(c, vk, ctrl, true), Key(c, vk, ctrl, false) };
      uint written;
      if (!WriteConsoleInputW(GetStdHandle(-10), pair, 2, out written) || written != 2)
        throw new InvalidOperationException("WriteConsoleInput failed");
    }
  }
}
'@

$work = Join-Path (Split-Path $Out) 'wc-e2e-work'
Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null
$npm = Join-Path $env:ProgramFiles 'nodejs\npm.cmd'
$checks = New-Object System.Collections.Generic.List[object]
$initialMode = [DacxWcConsole]::InputMode()

function Find-DevShells {
  @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" |
      Where-Object { $_.CommandLine -like '*launch-vs-devshell.ps1*' })
}
# Never touch dev shells that were open before this run, such as the caller's.
$preexistingShells = @(Find-DevShells | ForEach-Object { [int]$_.ProcessId })
function Get-DevShells {
  @(Find-DevShells | Where-Object { $preexistingShells -notcontains [int]$_.ProcessId })
}

function Get-Descendants([int]$Id) {
  $all = @(Get-CimInstance Win32_Process)
  $found = New-Object System.Collections.Generic.List[object]
  $queue = New-Object System.Collections.Generic.Queue[int]
  $queue.Enqueue($Id)
  while ($queue.Count) {
    $parent = $queue.Dequeue()
    foreach ($p in $all | Where-Object { [int]$_.ParentProcessId -eq $parent }) {
      $found.Add($p); $queue.Enqueue([int]$p.ProcessId)
    }
  }
  $found
}

function Test-Alive([int]$Id) { [bool](Get-Process -Id $Id -ErrorAction SilentlyContinue) }

function Wait-Until([scriptblock]$Condition, [int]$Seconds) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
    if (& $Condition) { return $true }
    Start-Sleep -Milliseconds 200
  }
  return [bool](& $Condition)
}

$launchers = New-Object System.Collections.Generic.List[int]

function Stop-Leftovers {
  foreach ($id in $launchers) { & $env:ComSpec /d /c "taskkill /T /F /PID $id >nul 2>&1" }
  $launchers.Clear()
  foreach ($shell in Get-DevShells) { Stop-Process -Id $shell.ProcessId -Force -ErrorAction SilentlyContinue }
  Get-Process ping -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

# Starts a dev shell (through npm or directly) and proves it reads console input.
function Start-DevShell([string]$Name, [switch]$Direct) {
  Stop-Leftovers
  $ready = Join-Path $work "$Name.ready"
  if ($Direct) {
    $launcher = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -NoNewWindow -PassThru -WorkingDirectory $Repo `
      -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File scripts\launch-vs-devshell.ps1 -Arch x64'
  } else {
    $launcher = Start-Process -FilePath $env:ComSpec -NoNewWindow -PassThru -WorkingDirectory $Repo `
      -ArgumentList "/d /c `"`"$npm`" run wc`""
  }
  [void]$launcher.Handle
  $launchers.Add($launcher.Id)
  if (-not (Wait-Until { @(Get-DevShells).Count -eq 1 } 60)) { throw "$Name`: dev shell did not start" }
  $shell = @(Get-DevShells)[0]
  Start-Sleep -Seconds 3
  [DacxWcConsole]::Type("Set-Content -LiteralPath '$ready' -Value `$env:VSCMD_ARG_TGT_ARCH`r")
  if (-not (Wait-Until { Test-Path -LiteralPath $ready } 90)) { throw "$Name`: dev shell never accepted input" }
  [pscustomobject]@{ Launcher = $launcher; ShellId = [int]$shell.ProcessId; Arch = (Get-Content -LiteralPath $ready).Trim() }
}

function Send-ConsoleCtrlC {
  [void][DacxWcConsole]::SetConsoleCtrlHandler([IntPtr]::Zero, $true)
  [void][DacxWcConsole]::GenerateConsoleCtrlEvent(0, 0)
  Start-Sleep -Milliseconds 500
  [void][DacxWcConsole]::SetConsoleCtrlHandler([IntPtr]::Zero, $false)
}

function Add-Check([string]$Name, [bool]$Passed, [hashtable]$Detail) {
  $checks.Add([pscustomobject](@{ name = $Name; status = if ($Passed) { 'passed' } else { 'failed' } } + $Detail))
}

function Get-AttachedNames {
  @([DacxWcConsole]::AttachedProcesses() | Where-Object { $_ -ne $PID } | ForEach-Object {
      $p = Get-Process -Id $_ -ErrorAction SilentlyContinue
      if ($p) { "$($p.ProcessName):$_" }
    })
}

try {
  # 1/2: Ctrl+C on a running command under npm.
  $s = Start-DevShell 'npm-ctrlc-running'
  [DacxWcConsole]::Type("ping -n 120 127.0.0.1`r")
  $pinging = Wait-Until { [bool](Get-Process ping -ErrorAction SilentlyContinue) } 15
  # Only this launcher's npm processes; a caller such as `npm run test:wc` stays running.
  $npmIds = @(Get-Descendants $s.Launcher.Id | Where-Object { $_.CommandLine -like '*npm-cli.js*' } | ForEach-Object { [int]$_.ProcessId })
  Send-ConsoleCtrlC
  # npm forwards Ctrl+C by terminating its script shells, so npm itself exits.
  $npmExited = ($npmIds.Count -gt 0) -and (Wait-Until { @($npmIds | Where-Object { Test-Alive $_ }).Count -eq 0 } 15)
  $shellExited = Wait-Until { -not (Test-Alive $s.ShellId) } 10
  $attachedAfter = Get-AttachedNames
  # The outer cmd (the SSH shell's stand-in) asks "Terminate batch job (Y/N)?" for npm.cmd.
  [DacxWcConsole]::Type("y`r")
  $outerReturned = Wait-Until { $s.Launcher.HasExited } 15
  $modeAfter = [DacxWcConsole]::InputMode()
  Add-Check 'ctrl+c on a running command under npm leaves no orphaned dev shell' ($pinging -and $npmExited -and $shellExited -and $outerReturned) @{
    arch = $s.Arch; command_was_running = $pinging; npm_exited = $npmExited; dev_shell_exited = $shellExited
    outer_shell_returned = $outerReturned; console_processes_after = $attachedAfter
  }
  # Processed, line, and echo input (0x7) must be back on for the caller's shell.
  Add-Check 'console line input is restored after the dev shell ends' (($modeAfter -band 0x7) -eq 0x7) @{
    initial_mode = $initialMode; mode_after = $modeAfter
  }

  # 3: Ctrl+C typed at an idle prompt is input, not a signal.
  $s = Start-DevShell 'npm-ctrlc-idle'
  [DacxWcConsole]::Type([string][char]3)
  Start-Sleep -Seconds 3
  $alive = (Test-Alive $s.ShellId) -and -not $s.Launcher.HasExited
  [DacxWcConsole]::Type("exit`r")
  $null = Wait-Until { $s.Launcher.HasExited } 15
  Add-Check 'ctrl+c at an idle prompt keeps the dev shell open' $alive @{ arch = $s.Arch }

  # 4: opened directly, a console Ctrl+C on a running command keeps the shell.
  $s = Start-DevShell 'direct-ctrlc-running' -Direct
  [DacxWcConsole]::Type("ping -n 120 127.0.0.1`r")
  $pinging = Wait-Until { [bool](Get-Process ping -ErrorAction SilentlyContinue) } 15
  Send-ConsoleCtrlC
  Start-Sleep -Seconds 3
  $alive = Test-Alive $s.ShellId
  [DacxWcConsole]::Type("exit`r")
  $null = Wait-Until { $s.Launcher.HasExited } 15
  Add-Check 'a directly opened dev shell survives ctrl+c while its parent lives' ($pinging -and $alive) @{ arch = $s.Arch }

  # 6/7: `exit` returns 0 through npm, and wc targets x64.
  $s = Start-DevShell 'npm-exit'
  [DacxWcConsole]::Type("exit`r")
  $npmExited = Wait-Until { $s.Launcher.HasExited } 15
  $code = if ($npmExited) { $s.Launcher.ExitCode } else { $null }
  Add-Check 'exit in the dev shell returns 0 through npm' ($npmExited -and $code -eq 0) @{ exit_code = $code }
  Add-Check 'npm run wc targets x64' ($s.Arch -eq 'x64') @{ arch = $s.Arch }
} catch {
  Add-Check 'harness' $false @{ error = $_.Exception.Message }
} finally {
  Stop-Leftovers
}

$failed = @($checks | Where-Object status -ne 'passed').Count
$report = [ordered]@{
  schema = 'dacx.wc.e2e.v1'
  status = if ($failed) { 'failed' } else { 'passed' }
  launcher_sha256 = (Get-FileHash -Algorithm SHA256 (Join-Path $Repo 'scripts\launch-vs-devshell.ps1')).Hash.ToLowerInvariant()
  npm = (& $npm -v).Trim()
  checks = $checks
}
$json = $report | ConvertTo-Json -Depth 6
[IO.File]::WriteAllText($Out, $json + "`n")
$hash = (Get-FileHash -Algorithm SHA256 $Out).Hash.ToLowerInvariant()
[IO.File]::WriteAllText("$Out.sha256", "$hash  $(Split-Path -Leaf $Out)`n")
exit [int]($failed -gt 0)
