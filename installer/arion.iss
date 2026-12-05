; Per-user Windows installer for Arion (no admin rights needed, so the
; in-app updater can replace it silently).
#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

[Setup]
AppId={{6E7A4B1C-2F2D-4C7B-9C51-A7A1E0B5C0DE}
AppName=Arion
AppVersion={#AppVersion}
AppPublisher=BakuretsuBaka
AppPublisherURL=https://github.com/BakuretsuBaka/Arion
DefaultDirName={localappdata}\Programs\Arion
DefaultGroupName=Arion
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=Arion-windows-x64-setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\arion.exe
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=force

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Additional shortcuts:"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Arion"; Filename: "{app}\arion.exe"
Name: "{autodesktop}\Arion"; Filename: "{app}\arion.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\arion.exe"; Description: "Launch Arion"; Flags: nowait postinstall
