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
RestartApplications=no

[Languages]
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "Создать ярлык на рабочем столе"; GroupDescription: "Ярлыки:"; Flags: unchecked

[Dirs]
; The profile folder is created here so that a start without any arguments (taskbar pin, default-browser link) finds it.
; It is never removed by the uninstaller: passwords, bookmarks and settings stay.
Name: "{userappdata}\PersonalBrowser\Profile"; Flags: uninsneveruninstall

[INI]
; Tells the browser which profile is the default one, whatever way it is started. Existing keys are never changed.
Filename: "{userappdata}\PersonalBrowser\profiles.ini"; Section: "General"; Key: "StartWithLastProfile"; String: "1"; Flags: createkeyifdoesntexist
Filename: "{userappdata}\PersonalBrowser\profiles.ini"; Section: "General"; Key: "Version"; String: "2"; Flags: createkeyifdoesntexist
Filename: "{userappdata}\PersonalBrowser\profiles.ini"; Section: "Profile0"; Key: "Name"; String: "default"; Flags: createkeyifdoesntexist
Filename: "{userappdata}\PersonalBrowser\profiles.ini"; Section: "Profile0"; Key: "IsRelative"; String: "1"; Flags: createkeyifdoesntexist
Filename: "{userappdata}\PersonalBrowser\profiles.ini"; Section: "Profile0"; Key: "Path"; String: "Profile"; Flags: createkeyifdoesntexist
Filename: "{userappdata}\PersonalBrowser\profiles.ini"; Section: "Profile0"; Key: "Default"; String: "1"; Flags: createkeyifdoesntexist
; A brand-new profile folder needs this file, otherwise the browser does not treat the folder as a used profile and makes another one.
Filename: "{userappdata}\PersonalBrowser\Profile\compatibility.ini"; Section: "Compatibility"; Key: "LastVersion"; String: "0"; Flags: createkeyifdoesntexist

[InstallDelete]
; On an update, program files of the old version that the new one does not have are removed first.
; Only program folders and program file types are listed. The profile lives in %APPDATA%\PersonalBrowser and is not touched.
Type: filesandordirs; Name: "{app}\browser"; Check: IsUpgrade
Type: filesandordirs; Name: "{app}\defaults"; Check: IsUpgrade
Type: filesandordirs; Name: "{app}\distribution"; Check: IsUpgrade
Type: filesandordirs; Name: "{app}\gmp-clearkey"; Check: IsUpgrade
Type: filesandordirs; Name: "{app}\fonts"; Check: IsUpgrade
Type: files; Name: "{app}\*.dll"; Check: IsUpgrade
Type: files; Name: "{app}\*.ja"; Check: IsUpgrade
Type: files; Name: "{app}\*.ini"; Check: IsUpgrade
Type: files; Name: "{app}\*.list"; Check: IsUpgrade
Type: files; Name: "{app}\*.chk"; Check: IsUpgrade
Type: files; Name: "{app}\*.manifest"; Check: IsUpgrade

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\firefox.exe"; IconFilename: "{app}\pb.ico"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\firefox.exe"; IconFilename: "{app}\pb.ico"; Tasks: desktopicon

[Run]
Filename: "{app}\firefox.exe"; Description: "Запустить {#AppName}"; Flags: nowait postinstall skipifsilent
; Started by the built-in updater (it passes /RELAUNCH): the browser comes back after a silent update.
Filename: "{app}\firefox.exe"; Flags: nowait; Check: WantsRelaunch

[Code]
// An installation made by this installer: the uninstaller and the main files are there.
function IsUpgrade: Boolean;
begin
  Result := FileExists(ExpandConstant('{app}\unins000.exe')) and FileExists(ExpandConstant('{app}\firefox.exe')) and FileExists(ExpandConstant('{app}\application.ini'));
end;

function WantsRelaunch: Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), '/RELAUNCH') = 0 then
      Result := True;
end;
