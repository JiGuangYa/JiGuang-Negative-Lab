#define AppName "JiGuang Negative Lab"
#define Binary "JiGuangNegativeLabWindows.exe"
#define Version GetEnv("JNL_INSTALL_VERSION")
#define Stage GetEnv("JNL_INSTALL_STAGE")
#define Product "JiGuang.NegativeLab.Image"

[Setup]
AppId=JiGuang.NegativeLab
AppName={#AppName}
AppVersion={#Version}
AppPublisher=JiGuang
VersionInfoVersion={#Version}.{#GetEnv("JNL_BUILD_NUMBER")}
DefaultDirName={localappdata}\Programs\{#AppName}
PrivilegesRequired=lowest
DisableProgramGroupPage=yes
DisableDirPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
SetupIconFile=JNL.ico
UninstallDisplayIcon={app}\{#Binary}
ChangesAssociations=yes
WizardStyle=modern
OutputDir={#GetEnv("JNL_INSTALL_OUT")}
OutputBaseFilename=JiGuang-Negative-Lab-{#Version}-Windows-x64-Setup
Compression=lzma2/fast
SolidCompression=yes
CloseApplications=yes

[InstallDelete]
; The UI contains hashed chunks. Never mix chunks from two builds.
Type: filesandordirs; Name: "{app}\ui"

[Files]
Source: "{#Stage}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\{#AppName}"; Filename: "{app}\{#Binary}"; WorkingDir: "{app}"

[Registry]
Root: HKCU; Subkey: "Software\Classes\{#Product}"; ValueType: string; ValueData: "{#AppName}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\{#Product}\DefaultIcon"; ValueType: string; ValueData: """{app}\{#Binary}"",0"
Root: HKCU; Subkey: "Software\Classes\{#Product}\shell\open\command"; ValueType: string; ValueData: """{app}\{#Binary}"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\Applications\{#Binary}"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "{#AppName}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\{#Binary}\shell\open\command"; ValueType: string; ValueData: """{app}\{#Binary}"" ""%1"""
#include "associations.iss"

[Code]
function HasRuntime(Root: Integer): Boolean;
var
  Version: String;
begin
  Result := RegQueryStringValue(Root,
    'Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Version)
    and (Version <> '') and (Version <> '0.0.0.0');
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
begin
  Result := '';
  if not (HasRuntime(HKLM32) or HasRuntime(HKCU)) then begin
    Result := 'Install the Microsoft Edge WebView2 Evergreen Runtime before installing JiGuang Negative Lab.';
    if SuppressibleMsgBox(Result + #13#10 + 'Download the installer from Microsoft?',
      mbConfirmation, MB_YESNO, IDNO) = IDYES then
      ShellExec('open', 'https://go.microsoft.com/fwlink/p/?LinkId=2124703', '', '', SW_SHOWNORMAL,
        ewNoWait, Code);
  end;
end;
