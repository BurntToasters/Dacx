#requires -Version 5.1
[CmdletBinding()]
param(
  [ValidateSet('x64', 'arm64')]
  [string]$Arch = 'x64'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'windows-vs-toolchain.ps1')

# On Ctrl+C, npm terminates the cmd.exe that started this shell and exits, which
# orphans this shell on the console beside the caller's shell, so keystrokes
# alternate between the two. Exit when that parent does, restoring the console
# input mode first. See launch-vs-devshell.failures.md.
Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
public static class DacxDevShellGuard {
  [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
  [DllImport("kernel32.dll")] static extern bool GetConsoleMode(IntPtr h, out uint mode);
  [DllImport("kernel32.dll")] static extern bool SetConsoleMode(IntPtr h, uint mode);
  [DllImport("kernel32.dll")] static extern void ExitProcess(uint code);

  public static bool ExitWithParent(int parentId) {
    Process parent;
    try {
      parent = Process.GetProcessById(parentId);
      // A PID reused after the real parent exited would start later than this shell.
      if (parent.StartTime > Process.GetCurrentProcess().StartTime) return false;
    } catch (Exception) {
      return false;
    }
    IntPtr input = GetStdHandle(-10);
    uint mode;
    bool haveMode = GetConsoleMode(input, out mode);
    Thread watcher = new Thread(() => {
      parent.WaitForExit();
      if (haveMode) SetConsoleMode(input, mode);
      ExitProcess(130);
    });
    watcher.IsBackground = true;
    watcher.Start();
    return true;
  }
}
'@
$parentId = [int](Get-CimInstance Win32_Process -Filter "ProcessId = $PID").ParentProcessId
if (-not [DacxDevShellGuard]::ExitWithParent($parentId)) {
  Write-Warning 'Could not watch the parent process; close this shell before its caller.'
}

$launch = Resolve-DacxVsDevShellLauncher
Write-Host "Launching VS developer environment: $launch"
if ($Arch -eq 'arm64') {
  & $launch -SkipAutomaticLocation -Arch arm64 -HostArch amd64
} else {
  # Launch-VsDevShell targets x86 when -Arch is omitted.
  & $launch -SkipAutomaticLocation -Arch amd64 -HostArch amd64
}
