# Packs a built Windows app folder into the zip and the installer:
#   pwsh .github/windows-package.ps1 -Src <folder with vzor.exe> -Version 2.9.20 -Out <folder> [-Name Vzor]
# Writes <Name>-windows.zip and <Name>-windows-setup.exe (.github/windows-setup.iss).
# The Visual C++ runtime goes next to vzor.exe: Flutter and the plugins need it, and a fresh
# Windows without it says "VCRUNTIME140_1.dll was not found" (app-local copies are allowed by
# Microsoft for exactly this).
param(
  [Parameter(Mandatory)] [string] $Src,
  [Parameter(Mandatory)] [string] $Version,
  [Parameter(Mandatory)] [string] $Out,
  [string] $Name = 'Vzor'
)
$ErrorActionPreference = 'Stop'
$Src = (Resolve-Path $Src).Path
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path

foreach ($dll in 'msvcp140.dll', 'msvcp140_1.dll', 'msvcp140_2.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
  $from = Join-Path $env:WINDIR "System32\$dll"
  if (-not (Test-Path (Join-Path $Src $dll)) -and (Test-Path $from)) { Copy-Item $from $Src }
}

$zip = Join-Path $Out "$Name-windows.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path "$Src\*" -DestinationPath $zip

$iscc = (Get-Command iscc.exe -ErrorAction SilentlyContinue).Source
if (-not $iscc) { $iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe" }
if (-not (Test-Path $iscc)) {
  choco install innosetup -y --no-progress | Out-Null
  $iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
}
$icon = Join-Path $PSScriptRoot '..\app\windows\runner\resources\app_icon.ico'
& $iscc /Q "/DVzorVer=$Version" "/DVzorSrc=$Src" "/DVzorOut=$Out" "/DVzorIcon=$((Resolve-Path $icon).Path)" (Join-Path $PSScriptRoot 'windows-setup.iss')
if ($LASTEXITCODE -ne 0) { throw "ISCC failed ($LASTEXITCODE)" }
if ($Name -ne 'Vzor') { Move-Item -Force (Join-Path $Out 'Vzor-windows-setup.exe') (Join-Path $Out "$Name-windows-setup.exe") }
Get-ChildItem $Out | Format-Table Name, Length
