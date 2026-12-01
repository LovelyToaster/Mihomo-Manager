# Mihomo Manager

Mihomo Manager 是面向 Windows x64 和 Android arm64 的本地 Mihomo 管理工具。用它导入现有 YAML 配置、切换配置、启停核心，并通过 WebDAV 在设备间同步指定的配置。节点、订阅、规则和策略组继续在自己的 YAML 中维护，应用以只读方式解析配置并运行导入后的副本。

## 快速开始

1. **准备核心。** Windows 安装包按当前用户安装，需在「设置」中选择已有的 `mihomo.exe`。Android 安装包内置 arm64 核心，安装后即可使用。Android 核心随应用版本更新。
2. **导入配置。** 在「配置」页选择「读取目录」或「添加文件」。目录扫描识别第一层的 `.yaml` 和 `.yml` 文件。Android 使用系统文件选择器授权访问。应用将配置复制到私有工作区，并检查 YAML 语法。
3. **启动。** 在「概览」启动当前配置，或在配置卡片上选择「切换并启动」。配置启用 TUN 时，Windows 会在启动核心时请求 UAC 授权，Android 会请求系统 VPN 授权。

## 配置同步与维护

- **WebDAV 同步。** 在「WebDAV」页配置账户，在配置卡片上填写对应的远端 YAML 路径。每次应用进程启动后会检查已绑定的配置。远端内容变化且通过校验时，应用先备份再替换本地副本。出现冲突时保留本地文件，运行中的核心也不会因同步而自动重启。同步范围限于明确绑定的 YAML。
- **Geo 资源。** 在「Geo」页检查当前配置的资源状态。资源缺失且配置提供对应的 `geox-url` 时，可手动下载缺失项。已有文件会保留。
- **核心管理。** Windows 可从 MetaCubeX 的公开发布源检查并下载核心。替换前校验 SHA-256，旧核心保留为 `.bak`，更新后启动失败时恢复旧版本。Android 可添加快捷设置磁贴，在完成必要授权后启停上次使用的配置。
- **跨设备迁移。** 在「设置」中导出或导入设置备份。迁移包包含配置、相对资源和可迁移设置。导入时会重建本机路径并合并重复配置，WebDAV 密码和 Mihomo 核心需在目标设备单独准备，原设备的运行状态也不会随包迁移。

Windows 应用数据位于 `%LOCALAPPDATA%\MihomoManager`，卸载应用后仍保留。Android 使用应用私有目录。WebDAV 密码由 Windows 凭据管理器或 Android Keystore 保护，与 `state.json` 分开存储。

## 本地开发

使用 Flutter 3.44.9 和 Dart 3.12.2。构建 Windows 版本需要 Visual Studio Build Tools 中的 C++ 编译器、CMake 和 Windows SDK。构建 Android 版本需要 Android SDK、NDK、CMake 3.22.1 和 JDK 17。

```powershell
flutter pub get
flutter run -d windows
flutter analyze
flutter test
flutter build windows --debug
```

### Windows x64 安装包

将 Inno Setup 6 安装到脚本读取的位置 `%LOCALAPPDATA%\Programs\Inno Setup 6`，然后在仓库根目录运行以下命令。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File packaging\build-installer.ps1
```

脚本先构建 Windows Release，再从 `pubspec.yaml` 读取版本并生成 `dist\MihomoManager-<version>-windows-x64-setup.exe`。只需要 Windows Release 构建产物时，运行 `flutter build windows --release`。

### Android arm64 发行包

构建前确认 `android/app/src/main/jniLibs/arm64-v8a/libmihomo.so` 与 `assets/mihomo.version` 对应，并准备本地的 `android/key.properties` 和签名密钥库。签名文件应单独备份，后续覆盖安装需使用同一签名。

```powershell
flutter build apk --release --target-platform android-arm64
flutter build appbundle --release --target-platform android-arm64
```

## GitHub 发版与应用内更新

将代码推送到用于分发的公开 GitHub 仓库。普通 PR 和手动运行「双端打包与发布」会生成用于验证的制品。正式发布由 `vX.Y.Z` 标签触发，标签与 `pubspec.yaml` 的版本名一致。应用版本名须高于最新应用正式版，Android 构建号须高于已发布的正式 APK 和内核周更 APK。首次发布用 `v1.0.7` 与构建号 `8`。已有用户先用安装包覆盖安装一次，之后可在「设置 → 关于与更新」检查、下载并安装新版。

在 GitHub 的 `release` 环境配置以下签名信息。变量和证书指纹可在已签名安装包中核对。

| 平台 | 需要配置 |
| --- | --- |
| Android | Secrets `ANDROID_KEYSTORE_BASE64`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`、`ANDROID_STORE_PASSWORD`。变量 `ANDROID_SIGNER_SHA256` 填现有 APK 的证书 SHA-256 指纹。 |
| Windows | 若使用 Authenticode，配置变量 `WINDOWS_SIGNER_SHA1` 及 Secrets `WINDOWS_PFX_BASE64`、`WINDOWS_PFX_PASSWORD`。未配置证书时，Windows 制品使用 GitHub 发布摘要校验，安装仍遵循系统提示。 |

正式 Release 包含当前用户 Windows x64 安装 EXE、签名 Android arm64 APK、AAB 和 `SHA256SUMS`。发布前先上传到草稿并核验资产。应用比较正式版本，并在交给系统安装器前重新校验安装包。

「每周检查 Android 内核更新」在默认分支每周一 00:00（北京时间）运行，GitHub Actions 可能延迟调度。首个应用正式版发布后，有新内核时从最新应用正式版的标签构建 Android arm64 APK，并应用 TUN 补丁。若应用正式版是 `1.0.7`、新内核是 `v1.19.34`，APK 的实际 `versionName` 为 `1.0.7-v1.19.34`，构建号独立递增，例如由 `8` 升到 `9`。

内核包通过独立的 GitHub Release 发布，标签例如 `android-v1.0.7-b9-core-v1.19.34`，并附带对应的已打补丁源代码。GitHub 将这类发布归为预发布，应用内更新器仅在 Android 上识别这种标签并比较构建号，内核仍取自 MetaCubeX 的正式发布。补丁、编译或验签失败时终止发布。手动运行每周工作流可预演并下载制品。

## 项目文档

- [贡献指南](AGENTS.md)

应用的中英文界面字体为 Noto Sans SC。字体随应用分发，许可证为 SIL Open Font License 1.1。[字体来源](https://github.com/google/fonts/tree/2894aab31764f10f29c421bdfd2340d3b382d384/ofl/notosanssc) · [许可证](assets/fonts/NotoSansSC-OFL.txt)
