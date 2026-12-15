# Vzor for Windows in one command (PowerShell):
#   irm https://nanomolydev.github.io/Vzor/install.ps1 | iex
# Downloads the latest installer from GitHub and installs Vzor for this user (no administrator
# prompt, %LOCALAPPDATA%\Programs\Vzor), then opens it. Run it again to update.
# Source: https://github.com/nanomolydev/Vzor (docs/install.ps1, .github/windows-setup.iss).
& {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  if (-not [Environment]::Is64BitOperatingSystem) { Write-Host 'Vzor needs 64-bit Windows 10 or 11.' -ForegroundColor Red; return }
  $url = 'https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-windows-setup.exe'
  $setup = Join-Path $env:TEMP 'Vzor-windows-setup.exe'
  Write-Host 'Vzor: downloading...'
  Invoke-WebRequest -Uri $url -OutFile $setup -UseBasicParsing
  Write-Host 'Vzor: installing...'
  # Not -Wait: it would also wait for Vzor, which the installer opens at the end.
  $p = Start-Process -FilePath $setup -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LAUNCH=1' -PassThru
  $p.WaitForExit()
  Remove-Item $setup -ErrorAction SilentlyContinue
  if ($p.ExitCode -ne 0) { Write-Host "Vzor: the installer failed (code $($p.ExitCode))." -ForegroundColor Red; return }
  Write-Host 'Vzor: installed. Start menu: Vzor.' -ForegroundColor Green
}
