# Copies the Microsoft Visual C++ runtime DLLs next to sahra.exe, so the
# app opens on a Windows PC that never installed the VC++ Redistributable.
# App-local deployment: no admin rights, works for the installer and the
# portable zip alike.
param([string]$Dest = "build\windows\x64\runner\Release")
$ErrorActionPreference = 'Stop'
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw "Visual Studio with C++ tools not found" }
$crt = Get-ChildItem "$vs\VC\Redist\MSVC" -Directory |
  Where-Object { $_.Name -match '^\d+(\.\d+)+$' } |
  Sort-Object { [version]$_.Name } -Descending |
  ForEach-Object { Get-ChildItem "$($_.FullName)\x64" -Directory -Filter 'Microsoft.VC14*.CRT' -ErrorAction SilentlyContinue } |
  Select-Object -First 1
if (-not $crt) { throw "VC++ runtime (x64 CRT) not found under $vs\VC\Redist\MSVC" }
Write-Host "Bundling VC++ runtime from $($crt.FullName)"
Copy-Item "$($crt.FullName)\*.dll" $Dest -Force
foreach ($need in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
  if (-not (Test-Path (Join-Path $Dest $need))) { throw "$need missing after copy" }
}
Get-ChildItem $Dest -Filter '*.dll' | Where-Object { $_.Name -match '^(msvcp|vcruntime|concrt|vccorlib)' } | Format-Table Name, Length | Out-Host
