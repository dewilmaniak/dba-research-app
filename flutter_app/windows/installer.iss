; Windows installer for DBA Companion (Inno Setup). Built by .github/workflows/flutter-windows.yml.
; Installs for the current user only, so no administrator rights are needed.

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

[Setup]
AppId={{7FAC8C44-2D58-4BF8-BB38-BC17C32DFAF4}
AppName=DBA Companion
AppVersion={#AppVersion}
AppPublisher=Dennis Wilsmann
DefaultDirName={localappdata}\Programs\DBA Companion
DefaultGroupName=DBA Companion
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\build\windows\installer
OutputBaseFilename=DBA-Companion-Setup
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayIcon={app}\dba_research.exe
WizardStyle=modern

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{autoprograms}\DBA Companion"; Filename: "{app}\dba_research.exe"
Name: "{autodesktop}\DBA Companion"; Filename: "{app}\dba_research.exe"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Run]
Filename: "{app}\dba_research.exe"; Description: "Start DBA Companion"; Flags: nowait postinstall skipifsilent
