# インストーラーを実際に動かして確かめる（CI 用）。
# 今のユーザーへ入れて消すので、kakitori を使っている PC では実行しない。
param([Parameter(Mandatory)][string]$Setup)
$ErrorActionPreference = "Stop"

$app = "$env:LOCALAPPDATA\Programs\kakitori"
$shortcut = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\kakitori.lnk"
$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$uninstallKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{6E1B7C52-3D0A-4F6B-9A37-58C2D4E9F013}_is1"
$settings = "$env:APPDATA\kakitori\mode.txt"
$local = "$env:LOCALAPPDATA\kakitori"
# アプリが使う名前で仮のモデルを置き、本物（約574MB）の取得を始めさせない（SpeechModel.Default と同じ名前）
$model = "$local\models\ggml-large-v3-turbo-q5_0.bin"

function Assert([bool]$condition, [string]$what) {
    if (-not $condition) { throw "NG: $what" }
    Write-Host "OK: $what"
}
function Run([string]$file, [string[]]$arguments) {
    $process = Start-Process $file -ArgumentList ($arguments + "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART") -PassThru
    if (-not $process.WaitForExit(90000)) { $process.Kill(); throw "NG: $file が終わらない" }
    Assert ($process.ExitCode -eq 0) "$(Split-Path $file -Leaf) の終了コードが 0（$($process.ExitCode)）"
}
function StartupValue { (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).kakitori }
function StartApp {
    $process = Start-Process "$app\kakitori.exe" -PassThru
    for ($i = 0; $i -lt 100; $i++) {
        $handle = $null
        if ([System.Threading.EventWaitHandle]::TryOpenExisting("kakitori-quit", [ref]$handle)) {
            $handle.Dispose()
            Start-Sleep 1
            Assert (-not $process.HasExited) "kakitori が起動した"
            # 仮のモデルの名前がアプリと食い違うと、取得が始まって .part ができる
            Assert (-not (Test-Path "$local\models\*.part")) "認識モデルの取得が始まっていない"
            return $process
        }
        Start-Sleep -Milliseconds 200
    }
    throw "NG: kakitori が起動しない"
}

if ((Test-Path $app) -or (Test-Path "$env:APPDATA\kakitori") -or (Test-Path "$env:LOCALAPPDATA\kakitori")) {
    throw "kakitori がすでに入っているので中止する"
}

Write-Host "--- 新しく入れる"
Run $Setup @("/LOG=install.log")
Assert (Test-Path "$app\kakitori.exe") "管理者権限の要らない場所に入った"
Assert (Test-Path $shortcut) "スタートメニューに出る"
Assert (Test-Path $uninstallKey) "Windows の設定のアプリ一覧に出る"
Assert ((StartupValue) -eq "`"$app\kakitori.exe`"") "Windows の起動時に立ち上がる"

Write-Host "--- 起動中に上書きする"
New-Item (Split-Path $settings), (Split-Path $model) -ItemType Directory -Force | Out-Null
Set-Content $settings "Memo" -NoNewline
Set-Content $model "model" -NoNewline
# ランナーでは GPU のドライバーに触らない
Set-Content "$local\gpu-off" "" -NoNewline
# 試している途中で、公開済みの版へ自動更新させない
Set-Content "$local\no-auto-update" "" -NoNewline
Remove-ItemProperty $runKey kakitori
$process = StartApp
Run $Setup @("/LOG=update.log")
Assert ($process.WaitForExit(1000)) "起動中の kakitori が終わった"
Assert ($process.ExitCode -eq 0) "強制終了ではない"
Assert (Test-Path "$app\kakitori.exe") "上書きできた"
Assert ($null -eq (StartupValue)) "オフにした自動起動は、更新してもオフのまま"
Assert ((Get-Content $settings) -eq "Memo") "設定が残る"
Assert (Test-Path $model) "認識モデルが残る"

Assert ($null -eq (Get-Process kakitori -ErrorAction SilentlyContinue)) "手で上書きしたときは、画面なしでは起動し直さない"

Write-Host "--- アプリからの自動更新と同じ引数で上書きする"
$process = StartApp
Run $Setup @("/LOG=auto-update.log", "/RELAUNCH=1")
Assert ($process.WaitForExit(1000)) "起動中の kakitori が終わった"
for ($i = 0; $i -lt 50 -and -not ($process = Get-Process kakitori -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 200 }
Start-Sleep 3
Assert ($process -and -not $process.HasExited) "入れ替えた後に起動し直した"
Assert ($process.MainWindowHandle -eq 0) "起動し直したときは、ウィンドウを開かない"
Assert ($null -eq (StartupValue)) "自動更新でも、自動起動の設定を変えない"

Write-Host "--- ウィンドウからの更新と同じ引数で上書きする"
Run $Setup @("/LOG=window-update.log", "/RELAUNCH=2")
Assert ($process.WaitForExit(1000)) "起動中の kakitori が終わった"
for ($i = 0; $i -lt 50 -and -not ($process = Get-Process kakitori -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 200 }
Start-Sleep 3
if ($process) { $process.Refresh() }
Assert ($process -and -not $process.HasExited) "入れ替えた後に起動し直した"
Assert ($process.MainWindowHandle -ne 0) "起動し直したときに、ウィンドウを開く"

Write-Host "--- 起動中にアンインストールする"
Set-ItemProperty $runKey kakitori "`"$app\kakitori.exe`""
Run "$app\unins000.exe" @()
# 本体は一時フォルダへ写ってから消すので、少し待つ
for ($i = 0; $i -lt 50 -and ((Test-Path $app) -or (Test-Path $uninstallKey)); $i++) { Start-Sleep -Milliseconds 200 }
Assert ($process.WaitForExit(1000)) "起動中の kakitori が終わった"
Assert (-not (Test-Path $app)) "アプリのフォルダが消えた"
Assert (-not (Test-Path $shortcut)) "スタートメニューから消えた"
Assert (-not (Test-Path $uninstallKey)) "アプリ一覧から消えた"
Assert ($null -eq (StartupValue)) "自動起動の登録が消えた"
Assert ((Test-Path $settings) -and (Test-Path $model)) "画面なしのアンインストールでは、設定と認識モデルが残る"
