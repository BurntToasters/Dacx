#requires -Version 5.1
Set-StrictMode -Version Latest

function Get-DacxVisualStudioInstallations {
  $installs = New-Object System.Collections.Generic.List[object]
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (Test-Path -LiteralPath $vswhere) {
    # Out-String: vswhere JSON is multi-line; a raw string[] breaks ConvertFrom-Json.
    $raw = (& $vswhere -all -prerelease -products * -format json 2>$null | Out-String).Trim()
    if ($raw) {
      foreach ($entry in @($raw | ConvertFrom-Json)) {
        $path = [string]$entry.installationPath
        if (-not $path -or -not (Test-Path -LiteralPath $path)) { continue }
        $line = ''
        if ($entry.catalog -and $entry.catalog.productLineVersion) {
          $line = [string]$entry.catalog.productLineVersion
        }
        [void]$installs.Add(
          [pscustomobject]@{
            Path    = $path
            Version = [string]$entry.installationVersion
            Line    = $line
          }
        )
      }
    }
  }

  if ($installs.Count -eq 0) {
    foreach ($ver in @('18', '2026', '2022')) {
      $root = Join-Path $env:ProgramFiles "Microsoft Visual Studio\$ver"
      if (-not (Test-Path -LiteralPath $root)) { continue }
      foreach ($edition in (Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
        [void]$installs.Add(
          [pscustomobject]@{
            Path    = $edition.FullName
            Version = if ($ver -eq '2022') { '17.0.0' } else { '18.0.0' }
            Line    = $ver
          }
        )
      }
    }
    if (${env:ProgramFiles(x86)}) {
      $root2022 = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\2022'
      if (Test-Path -LiteralPath $root2022) {
        foreach ($edition in (Get-ChildItem -LiteralPath $root2022 -Directory -ErrorAction SilentlyContinue)) {
          [void]$installs.Add(
            [pscustomobject]@{
              Path    = $edition.FullName
              Version = '17.0.0'
              Line    = '2022'
            }
          )
        }
      }
    }
  }

  return @(
    $installs |
      Sort-Object {
        try { [version]$_.Version } catch { [version]'0.0.0' }
      } -Descending
  )
}

function Resolve-DacxVsDevShellLauncher {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (Test-Path -LiteralPath $vswhere) {
    $path = (& $vswhere -latest -prerelease -products * -property installationPath 2>$null | Out-String).Trim()
    if ($path -and (Test-Path -LiteralPath $path)) {
      $launch = Join-Path $path 'Common7\Tools\Launch-VsDevShell.ps1'
      if (Test-Path -LiteralPath $launch) { return $launch }
    }
  }

  foreach ($install in (Get-DacxVisualStudioInstallations)) {
    $launch = Join-Path $install.Path 'Common7\Tools\Launch-VsDevShell.ps1'
    if (Test-Path -LiteralPath $launch) { return $launch }
  }

  throw 'Could not find Launch-VsDevShell.ps1. Install Visual Studio 2022 or 2026 with the C++ workload.'
}
