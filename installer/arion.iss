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

[Registry]
; "Open in Arion" on shared playlist pages (arion: links).
Root: HKCU; Subkey: "Software\Classes\arion"; ValueType: string; ValueName: ""; ValueData: "URL:Arion"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\arion"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\arion\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\arion.exe,0"
Root: HKCU; Subkey: "Software\Classes\arion\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\arion.exe"" ""%1"""

; Audio files: Arion shows up in "Open with" and in Settings → Default apps.
Root: HKCU; Subkey: "Software\Classes\Arion.AudioFile"; ValueType: string; ValueName: ""; ValueData: "Audio file"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Arion.AudioFile\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\arion.exe,0"
; Opened together, up to 100 files; without this Explorer offers 15.
Root: HKCU; Subkey: "Software\Classes\Arion.AudioFile\shell\open"; ValueType: string; ValueName: "MultiSelectModel"; ValueData: "Player"
Root: HKCU; Subkey: "Software\Classes\Arion.AudioFile\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\arion.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Arion\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "Arion"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Arion\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Music player"
Root: HKCU; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "Arion"; ValueData: "Software\Arion\Capabilities"; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".mp3"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".m4a"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".m4b"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".aac"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".flac"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".ogg"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".opus"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".wav"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".wma"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".alac"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".aiff"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Arion\Capabilities\FileAssociations"; ValueType: string; ValueName: ".aif"; ValueData: "Arion.AudioFile"
Root: HKCU; Subkey: "Software\Classes\.mp3\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.m4a\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.m4b\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.aac\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.flac\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.ogg\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.opus\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.wav\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.wma\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.alac\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.aiff\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.aif\OpenWithProgids"; ValueType: string; ValueName: "Arion.AudioFile"; ValueData: ""; Flags: uninsdeletevalue

[Run]
Filename: "{app}\arion.exe"; Description: "Launch Arion"; Flags: nowait postinstall
