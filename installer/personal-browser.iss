; Installer of Personal Browser (temporary name). Built in CI with Inno Setup 6.
; Parameters come from the command line: /DAppVersion= /DSourceDir= /DOutDir= /DOutName= /DIconFile=
#define AppName "Personal Browser"

[Setup]
AppId={{6E0B8F5C-3D1A-4B7E-9A52-7C4D2F1E8B60}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Personal Browser (неофициальная сборка на основе Firefox)
DefaultDirName={autopf}\{#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutDir}
OutputBaseFilename={#OutName}
SetupIconFile={#IconFile}
UninstallDisplayIcon={app}\pb.ico
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Languages]
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "Создать ярлык на рабочем столе"; GroupDescription: "Ярлыки:"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\firefox.exe"; Parameters: "-profile ""{userappdata}\PersonalBrowser\Profile"""; IconFilename: "{app}\pb.ico"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\firefox.exe"; Parameters: "-profile ""{userappdata}\PersonalBrowser\Profile"""; IconFilename: "{app}\pb.ico"; Tasks: desktopicon

[Run]
Filename: "{app}\firefox.exe"; Parameters: "-profile ""{userappdata}\PersonalBrowser\Profile"""; Description: "Запустить {#AppName}"; Flags: nowait postinstall skipifsilent
