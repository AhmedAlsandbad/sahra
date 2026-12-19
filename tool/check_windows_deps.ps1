# Clean-PC check: every DLL that Sahra's exe and DLLs import must ship in
# the app folder or be part of Windows itself. The VC++ runtime counts as
# NOT part of Windows (a fresh PC doesn't have it), even though this build
# machine has it installed.
param([Parameter(Mandatory = $true)][string]$AppDir)
$ErrorActionPreference = 'Stop'
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$dumpbin = Get-ChildItem "$vs\VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe" | Select-Object -Last 1
if (-not $dumpbin) { throw "dumpbin not found" }
$shipped = @{}
Get-ChildItem $AppDir -Recurse -File | ForEach-Object { $shipped[$_.Name.ToLower()] = $true }
# msvcr\d+ (old VC runtimes) only: plain msvcrt.dll is part of Windows.
$notWindows = '^(vcruntime|msvcp|concrt|vccorlib|ucrtbased|vcomp|mfc|msvcr\d)'
$sys = "$env:WINDIR\System32"
# Two DLLs ship but never load on Windows, so their missing imports don't
# matter. Each is allowed only while no shipped file imports it; if one
# does, the check fails.
# - zlib.dll: a debug build in media_kit's ANGLE bundle (needs the debug
#   VC++ runtime).
# - dartjni.dll: the jni plugin, pulled in by path_provider_android. Dart
#   opens it only on Android. Its /DELAYLOAD for jvm.dll doesn't apply (the
#   plugin sets it on an empty target name), so it imports jvm.dll directly.
$unusedOk = @('zlib.dll', 'dartjni.dll')
$missing = @()
$imports = @{}
$binaries = Get-ChildItem $AppDir -Recurse -File -Include *.exe, *.dll
foreach ($bin in $binaries) {
  $out = & $dumpbin.FullName /nologo /dependents $bin.FullName
  # Only the normal imports count: delay-loaded ones load only if the code
  # that needs them runs.
  $inNormal = $false
  $deps = @()
  foreach ($line in $out) {
    if ($line -match 'Image has the following dependencies') { $inNormal = $true; continue }
    if ($line -match 'delay load dependencies|^\s*Summary') { $inNormal = $false; continue }
    if (-not $inNormal) { continue }
    $dep = $line.Trim().ToLower()
    if ($dep -match '^[\w\.\-]+\.dll$') { $deps += $dep }
  }
  $imports[$bin.Name.ToLower()] = $deps
}
foreach ($bin in $binaries) {
  $name = $bin.Name.ToLower()
  foreach ($dep in $imports[$name]) {
    if ($shipped.ContainsKey($dep)) { continue }
    if ($dep -match '^(api-ms-win-|ext-ms-)') { continue }
    if ($dep -notmatch $notWindows -and (Test-Path (Join-Path $sys $dep))) { continue }
    $users = @($imports.Keys | Where-Object { $imports[$_] -contains $name })
    if ($unusedOk -contains $name -and $users.Count -eq 0) {
      Write-Host "::warning::$name needs $dep but no file in Sahra loads it"
      continue
    }
    $missing += "$($bin.Name) -> $dep"
  }
}
Write-Host "Checked $($binaries.Count) files in $AppDir"
if ($missing.Count -gt 0) {
  $missing | ForEach-Object { Write-Host "::error::missing on a clean PC: $_" }
  throw "Sahra would not open on a clean Windows PC"
}
Write-Host "All imports ship with Sahra or come with Windows."
