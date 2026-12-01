param(
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    [ValidateRange(1, 2147483647)][int]$BuildNumber,
    [ValidatePattern('^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$')][string]$ReleaseRepository,
    [ValidatePattern('^[A-Fa-f0-9]{40}$')][string]$WindowsSigner,
    [string]$IsccPath = (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'),
    [switch]$Overwrite
)

$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$flutter = Get-Command flutter -ErrorAction Stop
$installerScript = Join-Path $PSScriptRoot 'mihomo_manager.iss'
$pubspec = Join-Path $projectRoot 'pubspec.yaml'

$versionLine = Get-Content -LiteralPath $pubspec | Where-Object { $_ -match '^version:' } | Select-Object -First 1
if ($versionLine -notmatch '^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$') {
    throw "无法从 pubspec.yaml 读取应用版本：$pubspec"
}
$appVersion = if ($Version) { $Version } else { $Matches[1] }
$appBuild = if ($BuildNumber) { $BuildNumber } else { [int]$Matches[2] }
$output = Join-Path $projectRoot "dist\MihomoManager-$appVersion-windows-x64-setup.exe"
if ((Test-Path -LiteralPath $output) -and !$Overwrite) {
    throw "已有同版本安装包：$output。需要替换时传入 -Overwrite。"
}

if (-not (Test-Path -LiteralPath $IsccPath)) {
    throw "找不到 Inno Setup 编译器：$IsccPath"
}

Push-Location $projectRoot
try {
    $buildArgs = @('build', 'windows', '--release', "--build-name=$appVersion", "--build-number=$appBuild", "--dart-define=APP_RELEASE_VERSION=$appVersion")
    if ($ReleaseRepository) { $buildArgs += "--dart-define=APP_RELEASE_REPOSITORY=$ReleaseRepository" }
    if ($WindowsSigner) { $buildArgs += "--dart-define=APP_WINDOWS_SIGNER=$WindowsSigner" }
    & $flutter.Source @buildArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Flutter Release 构建失败，退出码：$LASTEXITCODE"
    }

    & $IsccPath "/DMyAppVersion=$appVersion" $installerScript
    if ($LASTEXITCODE -ne 0) {
        throw "安装包编译失败，退出码：$LASTEXITCODE"
    }
}
finally {
    Pop-Location
}

if (-not (Test-Path -LiteralPath $output)) {
    throw "安装包未生成：$output"
}

Get-Item -LiteralPath $output | Select-Object FullName, Length, LastWriteTime
