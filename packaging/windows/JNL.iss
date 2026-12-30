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
WizardImageFile=Wizard.bmp
WizardSmallImageFile=Mark.bmp
DisableWelcomePage=no
ShowLanguageDialog=auto
LanguageDetectionMethod=uilanguage
OutputDir={#GetEnv("JNL_INSTALL_OUT")}
OutputBaseFilename=JiGuang-Negative-Lab-{#Version}-Windows-x64-Setup
; A 32 MiB dictionary lets solid compression reuse more of the shared Swift code across executables.
Compression=lzma2/ultra
SolidCompression=yes
CloseApplications=yes
RestartApplications=no
UsePreviousTasks=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "zhHans"; MessagesFile: "ChineseSimplified.isl"
Name: "zhHant"; MessagesFile: "ChineseTraditional.isl"
Name: "japanese"; MessagesFile: "compiler:Languages\Japanese.isl"

[LangOptions]
english.DialogFontName=Segoe UI
english.WelcomeFontName=Segoe UI
zhHans.DialogFontName=Microsoft YaHei UI
zhHans.WelcomeFontName=Microsoft YaHei UI
zhHant.DialogFontName=Microsoft JhengHei UI
zhHant.WelcomeFontName=Microsoft JhengHei UI
japanese.DialogFontName=Yu Gothic UI
japanese.WelcomeFontName=Yu Gothic UI
DialogFontSize=9
WelcomeFontSize=14

[Messages]
english.WelcomeLabel1=Install [name]
zhHans.WelcomeLabel1=安装 [name]
zhHant.WelcomeLabel1=安裝 [name]
japanese.WelcomeLabel1=[name] をインストール
english.WelcomeLabel2=Setup will install [name/ver] for your Windows account.%n%nClose JiGuang Negative Lab before continuing. Your library, edits and original photos will stay in place.
zhHans.WelcomeLabel2=即将为当前 Windows 账户安装 [name/ver]。%n%n请先关闭正在运行的 JiGuang Negative Lab。安装会保留您的图库、编辑记录和原片。
zhHant.WelcomeLabel2=即將為目前 Windows 帳戶安裝 [name/ver]。%n%n請先關閉正在執行的 JiGuang Negative Lab。安裝會保留您的圖庫、編輯記錄和原始照片。
japanese.WelcomeLabel2=この Windows アカウントに [name/ver] をインストールします。%n%n続行する前に JiGuang Negative Lab を終了してください。ライブラリ、編集内容、元の写真はそのまま残ります。
english.FinishedHeadingLabel=[name] is ready
zhHans.FinishedHeadingLabel=[name] 已安装
zhHant.FinishedHeadingLabel=已安裝 [name]
japanese.FinishedHeadingLabel=[name] を使用できます

[CustomMessages]
english.RuntimeError=WebView2 Evergreen could not be installed. Connect to the Internet and run Setup again.
zhHans.RuntimeError=无法安装 WebView2 Evergreen。请连接网络后重新运行安装程序。
zhHant.RuntimeError=無法安裝 WebView2 Evergreen。請連線網路後重新執行安裝程式。
japanese.RuntimeError=WebView2 Evergreen をインストールできませんでした。インターネットに接続して、セットアップをもう一度実行してください。
english.CloseError=JiGuang Negative Lab is still saving. Close it and retry the update.
zhHans.CloseError=JiGuang Negative Lab 仍在保存。请关闭应用后重新更新。
zhHant.CloseError=JiGuang Negative Lab 仍在儲存。請關閉應用程式後重新更新。
japanese.CloseError=JiGuang Negative Lab はまだ保存中です。アプリを終了してから更新を再試行してください。
english.RemoveLibrary=Also delete your local JNL catalog and its backup? This removes edits, ratings and rolls. Original photos are kept. Choose No to keep your library.
zhHans.RemoveLibrary=同时删除 JNL 默认图库和备份吗？这会删除编辑记录、评分和胶卷，保留所有原片。选择“否”可保留图库。
zhHant.RemoveLibrary=同時刪除 JNL 預設圖庫和備份嗎？這會刪除編輯記錄、評分和膠卷，但會保留原始照片。選擇「否」可保留圖庫。
japanese.RemoveLibrary=JNL の既定ライブラリとバックアップも削除しますか？編集内容、評価、ロールは削除されますが、元の写真は残ります。「いいえ」を選ぶとライブラリを保持します。
english.RemovalError=The catalog could not be removed. Close JNL and check the library folder.
zhHans.RemovalError=无法移除图库。请关闭 JNL 并检查图库文件夹。
zhHant.RemovalError=無法移除圖庫。請關閉 JNL 並檢查圖庫資料夾。
japanese.RemovalError=ライブラリを削除できませんでした。JNL を終了してライブラリフォルダーを確認してください。

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
; The UI contains hashed chunks. Never mix chunks from two builds.
Type: filesandordirs; Name: "{app}\ui"

[UninstallDelete]
; Caches only: staged and partial update installers and the WebView2 profile.
; The library, presets, LUTs, templates and exports are never listed here.
Type: filesandordirs; Name: "{localappdata}\{#AppName}\Updates"
Type: filesandordirs; Name: "{localappdata}\{#AppName}\WebView2"

[Files]
Source: "{#GetEnv("JNL_BOOTSTRAP")}"; Flags: dontcopy
Source: "{#Stage}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\{#AppName}"; Filename: "{app}\{#Binary}"; WorkingDir: "{app}"

Name: "{userdesktop}\{#AppName}"; Filename: "{app}\{#Binary}"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#Binary}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
#ifdef JNL_INSTALLATION_PROBE
; Compiled only in the isolated lifecycle diagnostic. Avoid starting a
; production workspace, and record completion of the real child process.
Filename: "{app}\{#Binary}"; Parameters: "--self-test"; Flags: waituntilterminated skipifnotsilent; Check: RestartRequested; AfterInstall: ProbeFinished
#else
Filename: "{app}\{#Binary}"; Flags: nowait skipifnotsilent; Check: RestartRequested
#endif

[Registry]
Root: HKCU; Subkey: "Software\Classes\{#Product}"; ValueType: string; ValueData: "{#AppName}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\{#Product}\DefaultIcon"; ValueType: string; ValueData: """{app}\{#Binary}"",0"
Root: HKCU; Subkey: "Software\Classes\{#Product}\shell\open\command"; ValueType: string; ValueData: """{app}\{#Binary}"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\Applications\{#Binary}"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "{#AppName}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\{#Binary}\shell\open\command"; ValueType: string; ValueData: """{app}\{#Binary}"" ""%1"""
; Our own file type opens with JNL, unless another program was chosen for it.
Root: HKCU; Subkey: "Software\Classes\.jnlroll"; ValueType: string; ValueData: "{#Product}"; Flags: createvalueifdoesntexist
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

#ifdef JNL_INSTALLATION_PROBE
procedure ProbeFinished;
begin
  SaveStringToFile(ExpandConstant('{app}\relaunch.txt'), 'completed', False);
end;
#endif

function RestartRequested: Boolean;
begin
  Result := ExpandConstant('{param:JNLRESTART|0}') = '1';
end;

function OpenProcess(Access: LongWord; Inherit: Boolean; PID: LongWord): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function WaitForSingleObject(Handle: THandle; Milliseconds: LongWord): LongWord;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code, PID: Integer;
  Process: THandle;
begin
  Result := '';
  PID := StrToIntDef(ExpandConstant('{param:JNLWAIT|0}'), 0);
  if PID > 0 then begin
    Process := OpenProcess($00100000, False, PID);
    if Process <> 0 then begin
      try
        if WaitForSingleObject(Process, 90000) <> 0 then begin
          Result := CustomMessage('CloseError');
          Exit;
        end;
      finally
        CloseHandle(Process);
      end;
    end;
  end;
  if not (HasRuntime(HKLM32) or HasRuntime(HKCU)) then begin
    ExtractTemporaryFile('MicrosoftEdgeWebview2Setup.exe');
    if not Exec(ExpandConstant('{tmp}\MicrosoftEdgeWebview2Setup.exe'), '/silent /install',
      '', SW_HIDE, ewWaitUntilTerminated, Code) or (Code <> 0) or
      not (HasRuntime(HKLM32) or HasRuntime(HKCU)) then
      Result := CustomMessage('RuntimeError');
  end;
end;

procedure CurUninstallStepChanged(Step: TUninstallStep);
var
  Catalog, Backup, Handler: String;
begin
  { Before the entries go: the key is removed with them when it is empty. }
  if (Step = usUninstall) and RegQueryStringValue(HKCU, 'Software\Classes\.jnlroll', '', Handler) and (Handler = '{#Product}') then
    RegDeleteValue(HKCU, 'Software\Classes\.jnlroll', '');
  if (Step <> usPostUninstall) or UninstallSilent then Exit;
  { Never recurse into the library folder, follow catalog links to photos,
    or delete custom library paths. Silent removal always keeps both files. }
  { The app keeps its default library in Local AppData (jnl_path kind 3). }
  Catalog := ExpandConstant('{localappdata}\{#AppName}\library.json');
  Backup := ExpandConstant('{localappdata}\{#AppName}\library.backup.json');
  if not (FileExists(Catalog) or FileExists(Backup)) then Exit;
  if MsgBox(CustomMessage('RemoveLibrary'), mbConfirmation, MB_YESNO or MB_DEFBUTTON2) <> IDYES then Exit;
  if (FileExists(Catalog) and not DeleteFile(Catalog)) or (FileExists(Backup) and not DeleteFile(Backup)) then
    MsgBox(CustomMessage('RemovalError'), mbError, MB_OK);
end;
