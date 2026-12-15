# The one-command install as people run it (docs/install.ps1 from the site), in Windows PowerShell
# 5.1 and in PowerShell 7: Vzor gets installed, then it is uninstalled again.
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 'Programs\Vzor'
foreach ($shell in 'powershell.exe', 'pwsh.exe') {
  & $shell -NoProfile -Command 'irm https://nanomolydev.github.io/Vzor/install.ps1 | iex'
  if (-not (Test-Path (Join-Path $dir 'vzor.exe'))) { throw "FAILED: $shell did not install Vzor" }
  Write-Host "ok: installed by the one-command install in $shell"
  Get-Process vzor -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Process (Join-Path $dir 'unins000.exe') '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait
  Start-Sleep -Seconds 3
}
