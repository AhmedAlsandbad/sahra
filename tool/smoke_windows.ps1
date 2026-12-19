# Starts sahra.exe from [AppDir] and checks it is still running after a
# few seconds (it didn't crash at startup), then closes it.
param([Parameter(Mandatory = $true)][string]$AppDir)
$ErrorActionPreference = 'Stop'
$exe = Join-Path $AppDir 'sahra.exe'
if (-not (Test-Path $exe)) { throw "sahra.exe not found in $AppDir" }
$env:APPDATA = Join-Path $env:RUNNER_TEMP "sahra-smoke-$([guid]::NewGuid())"
New-Item -ItemType Directory -Force $env:APPDATA | Out-Null
$p = Start-Process $exe -WorkingDirectory $AppDir -PassThru
Start-Sleep -Seconds 12
if ($p.HasExited) { throw "Sahra exited at startup with code $($p.ExitCode)" }
Write-Host "Sahra started from $AppDir and is running."
Stop-Process -Id $p.Id -Force
