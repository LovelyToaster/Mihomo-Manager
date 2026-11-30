# 仓库贡献指南

## 项目结构

Mihomo Manager 是面向 Windows 和 Android 的 Flutter 应用。入口为 `lib/main.dart`，界面和 Riverpod 控制器位于 `lib/app/`。共享模型放在 `lib/domain/`，配置与服务逻辑放在 `lib/data/`，平台集成放在 `lib/platform/`。`windows/` 和 `android/` 存放各平台的原生项目。测试位于 `test/`，随应用打包的资源位于 `assets/`，Windows 安装包工具位于 `packaging/`。修改平台行为前，先查阅对应的运行时实现和回归测试。

## 构建、运行与静态分析

按 `README.md` 使用 Flutter 3.44.9 和 Dart 3.12.2。构建 Windows 版本需要安装 Visual Studio Build Tools，并包含 C++ 编译器、CMake 和 Windows SDK。

- `flutter pub get` 安装依赖。
- `flutter run -d windows` 启动桌面应用。在「设置」中选择 `mihomo.exe`，验证核心能否启动。
- `flutter analyze` 按 `analysis_options.yaml` 中配置的 `flutter_lints` 规则执行静态分析。
- `flutter build windows --debug` 验证 Windows 调试构建。`flutter build apk --release` 和 `flutter build appbundle --release` 使用本地签名文件生成 Android 发行包。

## 代码风格与命名

用 `dart format` 格式化修改过的 Dart 文件。使用两个空格缩进，文件名采用 `snake_case.dart`，类型名采用 `UpperCamelCase`，成员名采用 `lowerCamelCase`。读取配置时保留用户编写的 YAML 原文。将 WebDAV 密码保存在平台凭据存储中，避免将 Android 签名文件纳入版本控制。

## 测试

使用 `flutter_test`，测试文件命名为 `*_test.dart`，用例名称应说明预期行为。运行 `flutter test` 执行完整测试，或用 `flutter test test/sync_runtime_test.dart` 单独验证同步行为。将回归用例补充到对应的配置、同步或运行时测试中。需要检查覆盖率变化时，运行 `flutter test --coverage`。

## 提交与拉取请求

每次提交只包含一项可独立验证的改动，将纯格式调整与行为变更分开。提交标题采用 `<type>: <简短说明>`，例如 `fix: 处理 WebDAV 响应缺少 ETag`。常用类型包括 `feat`、`fix`、`refactor`、`test`、`docs` 和 `chore`。需要补充背景时，在正文说明修改原因。

提交前用 `git diff --staged` 检查暂存范围和敏感信息，并运行 `flutter analyze` 和 `flutter test`。在拉取请求中说明改动目的、受影响的平台和已执行的验证。有相关议题时附上链接，涉及可见界面变化时附截图。
