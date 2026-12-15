# Checks a built installer on the CI machine: silent install (as the updater and winget run it),
# the files, the uninstall entry and the shortcut, Vzor starts, an install over it, the uninstall.
#   pwsh .github/windows-setup-check.ps1 <Vzor-windows-setup.exe>
param([Parameter(Mandatory)] [string] $Setup)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 'Programs\Vzor'
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{98EE938B-FB9D-4B4F-B0B9-87EB0E7E2D2E}_is1'
function Run($exe, $a) {
  $p = Start-Process -FilePath $exe -ArgumentList $a -Wait -PassThru
  if ($p.ExitCode -ne 0) { throw "$exe $a exited with $($p.ExitCode)" }
}
function Need($ok, $what) { if (-not $ok) { throw "FAILED: $what" }; Write-Host "ok: $what" }

Run $Setup '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
foreach ($f in 'vzor.exe', 'flutter_windows.dll', 'vzortorrent.dll', 'vcruntime140_1.dll', 'msvcp140.dll', 'data\app.so') {
  Need (Test-Path (Join-Path $dir $f)) "installed $f"
}
$entry = Get-ItemProperty $key
Need ($entry.DisplayName -eq 'Vzor') "uninstall entry ($($entry.DisplayName) $($entry.DisplayVersion))"
Need (Test-Path (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Vzor.lnk')) 'Start menu shortcut'

$app = Start-Process -FilePath (Join-Path $dir 'vzor.exe') -PassThru
Start-Sleep -Seconds 8
Need (-not $app.HasExited) "Vzor runs (exit code $(if ($app.HasExited) { $app.ExitCode }))"
# Over the running app, as an update does (the installer closes it).
Run $Setup '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
Need (Test-Path (Join-Path $dir 'vzor.exe')) 'installed over the running app'
Get-Process vzor -ErrorAction SilentlyContinue | Stop-Process -Force

Run (Join-Path $dir 'unins000.exe') '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
Start-Sleep -Seconds 3
Need (-not (Test-Path (Join-Path $dir 'vzor.exe'))) 'uninstalled'
Need (-not (Test-Path $key)) 'uninstall entry removed'
