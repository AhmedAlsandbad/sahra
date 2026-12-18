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
$notWindows = '^(vcruntime|msvcp|concrt|vccorlib|ucrtbased|vcomp|mfc|msvcr)'
$sys = "$env:WINDIR\System32"
$missing = @()
$binaries = Get-ChildItem $AppDir -Recurse -File -Include *.exe, *.dll
foreach ($bin in $binaries) {
  $out = & $dumpbin.FullName /nologo /dependents $bin.FullName
  foreach ($line in $out) {
    $dep = $line.Trim().ToLower()
    if ($dep -notmatch '^[\w\.\-]+\.dll$') { continue }
    if ($shipped.ContainsKey($dep)) { continue }
    if ($dep -match '^(api-ms-win-|ext-ms-)') { continue }
    if ($dep -notmatch $notWindows -and (Test-Path (Join-Path $sys $dep))) { continue }
    $missing += "$($bin.Name) -> $dep"
  }
}
Write-Host "Checked $($binaries.Count) files in $AppDir"
if ($missing.Count -gt 0) {
  $missing | ForEach-Object { Write-Host "::error::missing on a clean PC: $_" }
  throw "Sahra would not open on a clean Windows PC"
}
Write-Host "All imports ship with Sahra or come with Windows."
