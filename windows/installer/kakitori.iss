; Windows 版のインストーラー（Inno Setup 6）。build.ps1 から版と入力フォルダを渡して作る。
; 管理者権限なしで、使っているユーザーにだけ入れる。設定・API キー・認識モデルは入れる場所と別のフォルダにあり、
; 更新では触らない。

#ifndef AppVersion
  #error AppVersion を渡す（build.ps1 を使う）
#endif

#define StopEvent "kakitori-quit"
#define RunningMutex "kakitori-single-instance"
#define RunKey "Software\Microsoft\Windows\CurrentVersion\Run"

[Setup]
; 上書き更新の相手を見分ける番号。変えると別のアプリとして入る
AppId={{6E1B7C52-3D0A-4F6B-9A37-58C2D4E9F013}
AppName=kakitori
AppVersion={#AppVersion}
AppVerName=kakitori {#AppVersion}
AppPublisher=guchi-apps
AppPublisherURL=https://github.com/guchi-apps/kakitori
VersionInfoVersion={#FileVersion}
PrivilegesRequired=lowest
DefaultDirName={autopf}\kakitori
DisableDirPage=yes
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
UninstallDisplayName=kakitori
UninstallDisplayIcon={app}\kakitori.exe
OutputBaseFilename=kakitori-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
; 開き直すのは最後の画面（[Run]）だけにする
RestartApplications=no

[Languages]
Name: "ja"; MessagesFile: "compiler:Languages\Japanese.isl"

[Tasks]
; 更新のときは聞かず、今の設定（アプリの「設定…」で変えられる）を変えない
Name: "startup"; Description: "Windows の起動時に kakitori を立ち上げる"; Check: not IsUpdate

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\kakitori"; Filename: "{app}\kakitori.exe"

[Registry]
; 値の形は Startup.cs と同じにする
Root: HKCU; Subkey: "{#RunKey}"; ValueType: string; ValueName: "kakitori"; ValueData: """{app}\kakitori.exe"""; Tasks: startup

[Run]
Filename: "{app}\kakitori.exe"; Description: "kakitori を起動する"; Flags: nowait postinstall skipifsilent

[Code]
const
  EVENT_MODIFY_STATE = $0002;
  StillRunning = 'kakitori を終了できませんでした。タスクトレイのアイコンを右クリックして「終了」を選んでから、もう一度実行してください。';

var
  AppExe: String;

function OpenEvent(Access: DWORD; Inherit: BOOL; Name: String): THandle;
  external 'OpenEventW@kernel32.dll stdcall';
function SetEvent(Handle: THandle): BOOL;
  external 'SetEvent@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';

function IsUpdate: Boolean;
begin
  Result := RegKeyExists(HKCU,
    'Software\Microsoft\Windows\CurrentVersion\Uninstall\{6E1B7C52-3D0A-4F6B-9A37-58C2D4E9F013}_is1');
end;

{ 動いている kakitori に終了を頼み、終わるのを待つ。ZIP から起動したものにも効く }
function StopRunning: Boolean;
var
  Handle: THandle;
  Waited: Integer;
begin
  Result := not CheckForMutexes('{#RunningMutex}');
  if Result then Exit;
  Handle := OpenEvent(EVENT_MODIFY_STATE, False, '{#StopEvent}');
  if Handle <> 0 then
  begin
    SetEvent(Handle);
    CloseHandle(Handle);
  end;
  Waited := 0;
  while CheckForMutexes('{#RunningMutex}') and (Waited < 10000) do
  begin
    Sleep(200);
    Waited := Waited + 200;
  end;
  Result := not CheckForMutexes('{#RunningMutex}');
  { ファイルが手放されるまでの余裕 }
  if Result then Sleep(1000);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  AppExe := ExpandConstant('{app}\kakitori.exe');
  if StopRunning then Result := '' else Result := StillRunning;
end;

{ アプリからの更新（Installation.cs）では、最後に起動し直す。1 はトレイだけ、2 はウィンドウも開く。
  Run セクションは失敗すると動かないので、入れ替えられずに前の版が残ったときも起動できるように、ここで行う }
procedure DeinitializeSetup;
var
  Code: Integer;
  Relaunch, Arguments: String;
begin
  Relaunch := ExpandConstant('{param:RELAUNCH|0}');
  if (AppExe = '') or ((Relaunch <> '1') and (Relaunch <> '2')) then Exit;
  if CheckForMutexes('{#RunningMutex}') or not FileExists(AppExe) then Exit;
  if Relaunch = '1' then Arguments := '--background' else Arguments := '';
  Exec(AppExe, Arguments, '', SW_SHOWNORMAL, ewNoWait, Code);
end;

function InitializeUninstall: Boolean;
begin
  Result := StopRunning;
  if not Result then SuppressibleMsgBox(StillRunning, mbError, MB_OK, IDOK);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep <> usPostUninstall then Exit;
  { アプリの「設定…」で後からオンにした分も消す }
  RegDeleteValue(HKCU, '{#RunKey}', 'kakitori');
  { 画面を出さないアンインストールでは聞かずに残す }
  if UninstallSilent then Exit;
  if MsgBox('設定・API キー・ChatGPT のログイン情報・履歴・単語帳・認識モデル（約574MB）も消しますか？' + #13#10 +
            '「いいえ」を選ぶと残り、入れ直したときにそのまま使えます。',
            mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
  begin
    DelTree(ExpandConstant('{userappdata}\kakitori'), True, True, True);
    DelTree(ExpandConstant('{localappdata}\kakitori'), True, True, True);
  end;
end;
