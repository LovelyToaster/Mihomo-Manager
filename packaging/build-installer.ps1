$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$flutter = Get-Command flutter -ErrorAction Stop
$iscc = Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'
$installerScript = Join-Path $PSScriptRoot 'mihomo_manager.iss'
$pubspec = Join-Path $projectRoot 'pubspec.yaml'

$versionLine = Get-Content -LiteralPath $pubspec | Where-Object { $_ -match '^version:\s*([^+\s]+)' } | Select-Object -First 1
if (-not $versionLine -or $versionLine -notmatch '^version:\s*([^+\s]+)') {
    throw "无法从 pubspec.yaml 读取应用版本：$pubspec"
}
$appVersion = $Matches[1]

if (-not (Test-Path -LiteralPath $iscc)) {
    throw "找不到 Inno Setup 编译器：$iscc"
}

Push-Location $projectRoot
try {
    & $flutter.Source build windows --release
    if ($LASTEXITCODE -ne 0) {
        throw "Flutter Release 构建失败，退出码：$LASTEXITCODE"
    }

    & $iscc "/DMyAppVersion=$appVersion" $installerScript
    if ($LASTEXITCODE -ne 0) {
        throw "安装包编译失败，退出码：$LASTEXITCODE"
    }
}
finally {
    Pop-Location
}

$output = Join-Path $projectRoot "dist\MihomoManager-$appVersion-windows-x64-setup.exe"
if (-not (Test-Path -LiteralPath $output)) {
    throw "安装包未生成：$output"
}

Get-Item -LiteralPath $output | Select-Object FullName, Length, LastWriteTime
