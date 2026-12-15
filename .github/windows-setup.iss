; The Windows installer (Inno Setup 6), built by .github/windows-package.ps1:
;   ISCC /DVzorVer=2.9.20 /DVzorSrc=<built app folder> /DVzorOut=<output folder> /DVzorIcon=<app_icon.ico> windows-setup.iss
; Installs for the current user only (no administrator prompt) into
; %LOCALAPPDATA%\Programs\Vzor, with a Start menu shortcut and an uninstaller in "Apps".
; A newer installer run over it replaces the files in place (same AppId); lists, history and
; downloads live in the user's app data, not here, so they stay.
; The app's updater runs it as: Vzor-windows-setup.exe /SILENT /SUPPRESSMSGBOXES /NORESTART /LAUNCH=1
; (/LAUNCH=1 opens Vzor again when the silent install finishes). winget runs it with /VERYSILENT.

#ifndef VzorVer
  #error Pass the version: /DVzorVer=x.y.z
#endif

[Setup]
AppId={{98EE938B-FB9D-4B4F-B0B9-87EB0E7E2D2E}
AppName=Vzor
AppVersion={#VzorVer}
AppVerName=Vzor {#VzorVer}
AppPublisher=nanomolydev
AppPublisherURL=https://nanomolydev.github.io/Vzor/
AppSupportURL=https://github.com/nanomolydev/Vzor/issues
AppUpdatesURL=https://github.com/nanomolydev/Vzor/releases
VersionInfoVersion={#VzorVer}
DefaultDirName={localappdata}\Programs\Vzor
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir={#VzorOut}
OutputBaseFilename=Vzor-windows-setup
SetupIconFile={#VzorIcon}
UninstallDisplayIcon={app}\vzor.exe
UninstallDisplayName=Vzor
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=force
RestartApplications=no
ShowLanguageDialog=no

[Languages]
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "en"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[InstallDelete]
; Flutter's assets of the old version (renamed or removed files would stay otherwise).
Type: filesandordirs; Name: "{app}\data"

[Files]
Source: "{#VzorSrc}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Registry]
; vzor:// room links (lib/core/links.dart registers them on start): removed with the app.
Root: HKCU; Subkey: "Software\Classes\vzor"; Flags: uninsdeletekey dontcreatekey

[Icons]
Name: "{autoprograms}\Vzor"; Filename: "{app}\vzor.exe"
Name: "{autodesktop}\Vzor"; Filename: "{app}\vzor.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\vzor.exe"; Description: "{cm:LaunchProgram,Vzor}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\vzor.exe"; Flags: nowait; Check: LaunchAfterSilent

[Code]
function LaunchAfterSilent: Boolean;
begin
  Result := WizardSilent and (ExpandConstant('{param:LAUNCH|0}') = '1');
end;
