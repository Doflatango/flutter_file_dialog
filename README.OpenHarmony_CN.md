[English](./README.OpenHarmony.md) | 中文

# flutter_file_dialog

用于在 Android、iOS 与 OpenHarmony 平台上通过系统文件选择器选取文件、选取目录、保存文件以及向已授权目录后台保存文件（支持自动创建多级子目录）的 Flutter 插件。

## 1. 示例代码

```dart
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';

Future<void> runFileDialogExample() async {
  // 1. 选取文件（默认复制到应用缓存目录，也可通过 copyFileToCacheDir: false 返回原始 URI）
  const OpenFileDialogParams pickParams = OpenFileDialogParams(
    fileExtensionsFilter: <String>['pdf', 'txt', 'png'],
    mimeTypesFilter: <String>['application/pdf', 'text/plain', 'image/png'],
    copyFileToCacheDir: true,
  );
  final String? pickedFilePath =
      await FlutterFileDialog.pickFile(params: pickParams);

  // 2. 通过系统保存弹窗保存字节数据或已有文件
  final Uint8List sampleBytes = Uint8List.fromList(<int>[72, 101, 108, 108, 111]);
  final SaveFileDialogParams saveParams = SaveFileDialogParams(
    data: sampleBytes,
    fileName: 'hello.txt',
  );
  final String? savedFilePath =
      await FlutterFileDialog.saveFile(params: saveParams);

  // 3. 选取目录并在后台保存文件（自动创建缺失的子目录，重名自动编号）
  final DirectoryLocation? pickedDirectory =
      await FlutterFileDialog.pickDirectory();
  if (pickedDirectory != null) {
    try {
      final String? savedInDirPath =
          await FlutterFileDialog.saveFileToDirectory(
        directory: pickedDirectory,
        data: sampleBytes,
        fileName: 'reports/2026/hello.txt',
        mimeType: 'text/plain',
      );
      // 使用 pickedFilePath / savedFilePath / savedInDirPath
      assert(pickedFilePath != null || savedFilePath != null || savedInDirPath != null);
    } on PlatformException catch (e) {
      // 处理 invalid_arguments / directory_create_failed / security_exception / save_file_failed 等错误码
      assert(e.code.isNotEmpty);
    }
  }
}
```

## 2. 约束与限制

### 2.1 兼容性

本插件 Dart 层约束保持 `sdk: ^3.8.0` 与 `flutter: ">=3.32.0"`，自动覆盖 Flutter 3.35 / 3.41 / 3.44；OpenHarmony 原生 HAR 模块仅使用 `@ohos.*` 导入与 API ≤ 12 基线能力。

已在以下环境完成编译与自动化测试验证：

- **Flutter OHOS**：`3.41.9+ohos-1.0.4`（Dart `3.11.5`）
- **DevEco Studio**：`26.0.1`
- **OpenHarmony SDK**：`API 26`（`26.0.1.120`）

### 2.2 权限要求

本插件在 OpenHarmony 端完全依赖系统 `DocumentViewPicker` 的临时授权机制与 `DOWNLOAD` 模式应用公共目录，**无需**在宿主工程的 `module.json5` 中声明任何额外权限，也不使用 `fileShare.persistPermission` / `activatePermission` 持久化授权。

### 2.3 平台差异与限制

1. **`pickDirectory()` 设备分层策略**：
   - 在 **2-in-1 / PC 设备** 或 **API 26 及以上设备** 且系统支持 `SystemCapability.FileManagement.UserFileService.FolderSelection` 时，调用 `DocumentViewPicker.select`（`DocumentSelectMode.FOLDER`）让用户自由选择目录，并校验返回项为目录；若运行时返回能力不支持错误（`801`），自动降级为 `DOWNLOAD` 模式。
   - 在其余设备（例如 HarmonyOS 5.0–6.1 / API 12–23 手机、平板及模拟器）上，调用 `DocumentViewPicker.save`（`DocumentPickerMode.DOWNLOAD`）免权限授权应用公共目录 `Download/<bundleName>/` 并返回其目录 URI。
2. **`saveFileToDirectory()` 行为说明**：
   - 与 Android 端对齐：当目标路径已存在同名文件或同名目录时，在目录级互斥锁下自动重命名为 `name (1).ext`、`name (2).ext` ...，不会覆盖已有文件或目录；`replace` 与 `onFileExists` 参数在 OHOS 端被忽略。
   - `mimeType` 参数在 OHOS 端为可选（传入时正常兼容，省略也不会报错）。
   - `fileName` 支持包含 `/` 的相对路径（如 `reports/2026/report.pdf`），缺失子目录会逐级自动创建；绝对路径、空段以及 `.` / `..` 路径段会被拒绝并返回 `invalid_arguments`。
3. **跨平台忽略参数**：
   - `OpenFileDialogParams` 与 `SaveFileDialogParams` 中的 `localOnly` 参数在 OHOS 端被忽略（鸿蒙 `DocumentViewPicker` 无仅限本地文件过滤选项）。
   - iOS 专属参数（`dialogType`、`sourceType`、`allowEditing`、`allowedUtiTypes`）在 OHOS 端被忽略。
4. **并发防重入与生命周期**：
   - 同一时刻仅允许一个系统文件/目录选择器弹窗处于活跃状态，重复调用将立即返回 `already_active` 错误；弹窗关闭后即释放槽位，后续异步缓存拷贝或文件写入不会阻塞新的弹窗。
   - 当插件从 `UIAbility` 解绑或重新绑定时，尚未完成的弹窗调用会以 `null`（取消）结束，避免 Dart 侧 `Future` 永久挂起。

## 3. API

### 3.1 `FlutterFileDialog` 方法

| 方法 | 说明 | Android平台支持 | iOS平台支持 | OHOS平台支持 |
| --- | --- | :---: | :---: | :---: |
| `pickFile({OpenFileDialogParams? params})` | 打开系统文件选择器选取单个文件，取消返回 `null` | ✅ | ✅ | ✅ |
| `pickDirectory()` | 打开系统目录选择器并返回 `DirectoryLocation`，取消返回 `null`（API < 26 手机/平板走 `DOWNLOAD` 公共目录降级） | ✅ | ✅ | ✅ |
| `isPickDirectorySupported()` | 已废弃，始终返回 `true` | ✅ | ✅ | ✅ |
| `saveFile({SaveFileDialogParams? params})` | 打开系统保存文件弹窗并将源文件或内存字节写入目标位置，取消返回 `null` | ✅ | ✅ | ✅ |
| `saveFileToDirectory(...)` | 向 `pickDirectory()` 返回的目录后台写入文件，支持相对路径自动创建多级子目录 | ✅ | ✅ | ✅ |

### 3.2 `OpenFileDialogParams` 参数

| 参数 | 类型 | 说明 | Android平台支持 | iOS平台支持 | OHOS平台支持 |
| --- | --- | --- | :---: | :---: | :---: |
| `dialogType` | `OpenFileDialogType` | 弹窗类型（`document` / `image`） | ❌（忽略） | ✅ | ❌（忽略） |
| `sourceType` | `SourceType` | 图像来源类型 | ❌（忽略） | ✅ | ❌（忽略） |
| `allowEditing` | `bool` | 是否允许编辑已选图片 | ❌（忽略） | ✅ | ❌（忽略） |
| `allowedUtiTypes` | `List<String>?` | 允许的 Apple UTI 列表 | ❌（忽略） | ✅ | ❌（忽略） |
| `fileExtensionsFilter` | `List<String>?` | 允许的文件扩展名列表（选前过滤 + 选后大小写不敏感二次校验） | ✅ | ✅ | ✅ |
| `mimeTypesFilter` | `List<String>?` | 允许的 MIME 类型列表（OHOS 端通过 UTD 与静态映射表转换为 `fileSuffixFilters`） | ✅ | ❌（忽略） | ✅ |
| `localOnly` | `bool` | 是否仅限本地设备文件 | ✅ | ❌（忽略） | ❌（忽略） |
| `copyFileToCacheDir` | `bool` | 是否将选中文件异步拷贝至应用缓存目录并返回路径（`false` 时返回原始 URI） | ✅ | ❌（忽略） | ✅ |

### 3.3 `SaveFileDialogParams` 参数

| 参数 | 类型 | 说明 | Android平台支持 | iOS平台支持 | OHOS平台支持 |
| --- | --- | --- | :---: | :---: | :---: |
| `sourceFilePath` | `String?` | 待保存源文件路径（与 `data` 二选一） | ✅ | ✅ | ✅ |
| `data` | `Uint8List?` | 待保存内存字节数据（与 `sourceFilePath` 二选一，需同时提供 `fileName`） | ✅ | ✅ | ✅ |
| `fileName` | `String?` | 建议保存文件名（传 `data` 时必填） | ✅ | ✅ | ✅ |
| `mimeTypesFilter` | `List<String>?` | 保存弹窗 MIME 类型过滤 | ✅ | ❌（忽略） | ❌（忽略） |
| `localOnly` | `bool` | 是否仅限本地保存位置 | ✅ | ❌（忽略） | ❌（忽略） |

### 3.4 `saveFileToDirectory` 参数

| 参数 | 类型 | 说明 | Android平台支持 | iOS平台支持 | OHOS平台支持 |
| --- | --- | --- | :---: | :---: | :---: |
| `directory` | `DirectoryLocation` | 由 `pickDirectory()` 返回的目标目录位置 | ✅ | ✅ | ✅ |
| `data` | `Uint8List` | 待写入的文件字节数据 | ✅ | ✅ | ✅ |
| `fileName` | `String` | 文件名或相对路径（如 `images/2026/a.png`），自动创建缺失子目录 | ✅ | ✅ | ✅ |
| `mimeType` | `String?` | 文件 MIME 类型（Android 必填，iOS / OHOS 可选） | ✅（必填） | ✅（可选） | ✅（可选） |
| `replace` | `bool` | 同名时是否覆盖已有文件（Android / OHOS 固定自动编号重命名，忽略此参数） | ❌（忽略） | ✅ | ❌（忽略） |
| `onFileExists` | `Future Function()?` | 同名回调（Android / OHOS 固定自动编号重命名，不触发此回调） | ❌（忽略） | ✅ | ❌（忽略） |

### 3.5 `PlatformException` 错误码

| 错误码 | 触发场景 | Android平台支持 | iOS平台支持 | OHOS平台支持 |
| --- | --- | :---: | :---: | :---: |
| `init_failed` | 插件尚未绑定到宿主 `Activity` / `UIAbility` | ✅ | ❌ | ✅ |
| `internal_error` | 宿主上下文不可用或系统选择器返回异常状态 | ✅ | ✅ | ✅ |
| `already_active` | 上一个文件/目录选择器弹窗尚未关闭时重复调用 | ✅ | ❌ | ✅ |
| `activity_not_found` | 设备缺少可处理系统文件/目录选择器请求的组件或能力 | ✅ | ❌ | ✅ |
| `invalid_arguments` | 缺少必填参数或 `saveFileToDirectory` 传入非法相对路径 | ✅ | ✅ | ✅ |
| `file_not_found` | `saveFile` 传入的 `sourceFilePath` 不存在 | ✅ | ✅ | ✅ |
| `invalid_file_extension` | `pickFile` 选中文件的扩展名不满足 `fileExtensionsFilter` | ✅ | ✅ | ✅ |
| `file_copy_failed` | `pickFile` 拷贝文件到应用缓存目录失败 | ✅ | ❌ | ✅ |
| `directory_create_failed` | `saveFileToDirectory` 根目录无效、中间路径段为普通文件或子目录创建失败 | ✅ | ✅ | ✅ |
| `security_exception` | 读写目标 URI / 文件时发生系统权限拒绝 | ✅ | ❌ | ✅ |
| `save_file_failed` | 创建或写入目标文件失败 | ✅ | ✅ | ✅ |

## 4. 开源协议

本项目遵循 BSD 3-Clause 开源协议，详见 [LICENSE](./LICENSE)。
