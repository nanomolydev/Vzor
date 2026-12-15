# The one-command install as people run it (docs/install.ps1 from the site), in Windows PowerShell
# 5.1 and in PowerShell 7: Vzor gets installed, then it is uninstalled again.
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 'Programs\Vzor'
foreach ($shell in 'powershell.exe', 'pwsh.exe') {
  # Must come back on its own while Vzor (opened by the installer) keeps running.
  $job = Start-Job { & $using:shell -NoProfile -Command 'irm https://nanomolydev.github.io/Vzor/install.ps1 | iex' }
  if (-not (Wait-Job $job -Timeout 300)) { throw "FAILED: $shell did not return within 5 minutes" }
  Receive-Job $job
  if (-not (Test-Path (Join-Path $dir 'vzor.exe'))) { throw "FAILED: $shell did not install Vzor" }
  Write-Host "ok: installed by the one-command install in $shell"
  Get-Process vzor -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Process (Join-Path $dir 'unins000.exe') '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait
  Start-Sleep -Seconds 3
}
