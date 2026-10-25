; Sahra Windows installer (per-user, no admin rights needed)
#define AppVersion GetEnv("SAHRA_VERSION")

[Setup]
AppId={{6C1F1E52-7B7A-4E59-9C2B-5A1D2F0B8E11}
AppName=Sahra
AppVersion={#AppVersion}
AppPublisher=Ahmed Gamal
DefaultDirName={localappdata}\Programs\Sahra
DefaultGroupName=Sahra
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=Sahra-Setup
SetupIconFile=icons\app_icon.ico
UninstallDisplayIcon={app}\sahra.exe
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: checkedonce

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{group}\Sahra"; Filename: "{app}\sahra.exe"
Name: "{userdesktop}\Sahra"; Filename: "{app}\sahra.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\sahra.exe"; Description: "Launch Sahra"; Flags: nowait postinstall skipifsilent
