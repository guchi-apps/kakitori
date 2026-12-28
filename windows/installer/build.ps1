# Windows 版を発行し、インストーラー（kakitori-setup.exe）を作る。CI とリリースの両方で使う。
# 版は version.json から読む。-Suffix を付けると、版の後ろに足して表示する（リリース前の版の見分け用）。
param(
    [string]$Suffix = "",
    [string]$Output = "installer-output"
)
$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $true

$root = Resolve-Path "$PSScriptRoot/../.."
$version = (Get-Content "$root/version.json" -Raw | ConvertFrom-Json).version
$iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
if (-not (Test-Path $iscc)) { throw "Inno Setup 6 がありません: $iscc" }

$publish = Join-Path $root "publish"
dotnet publish "$root/windows/Kakitori" -c Release -r win-x64 --self-contained -o $publish "-p:Version=$version"
& $iscc /Qp "/DAppVersion=$version$Suffix" "/DFileVersion=$version" "/DSourceDir=$publish" "/O$(Join-Path $root $Output)" "$PSScriptRoot/kakitori.iss"
Get-ChildItem (Join-Path $root $Output)
