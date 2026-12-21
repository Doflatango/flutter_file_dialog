English | [中文](./README.OpenHarmony_CN.md)

# flutter_file_dialog

A Flutter plugin for picking files, picking directories, saving files via system dialogs, and saving files in the background to a picked directory (with automatic subdirectory creation) on Android, iOS, and OpenHarmony.

## 1. Example

```dart
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';

Future<void> runFileDialogExample() async {
  // 1. Pick a file (copied to the app cache directory by default, or set copyFileToCacheDir: false for the raw URI)
  const OpenFileDialogParams pickParams = OpenFileDialogParams(
    fileExtensionsFilter: <String>['pdf', 'txt', 'png'],
    mimeTypesFilter: <String>['application/pdf', 'text/plain', 'image/png'],
    copyFileToCacheDir: true,
  );
  final String? pickedFilePath =
      await FlutterFileDialog.pickFile(params: pickParams);

  // 2. Save in-memory bytes or an existing file via the system save dialog
  final Uint8List sampleBytes = Uint8List.fromList(<int>[72, 101, 108, 108, 111]);
  final SaveFileDialogParams saveParams = SaveFileDialogParams(
    data: sampleBytes,
    fileName: 'hello.txt',
  );
  final String? savedFilePath =
      await FlutterFileDialog.saveFile(params: saveParams);

  // 3. Pick a directory and save a file in the background (auto-creating missing subdirectories and auto-renaming duplicates)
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
      // Use pickedFilePath / savedFilePath / savedInDirPath
      assert(pickedFilePath != null || savedFilePath != null || savedInDirPath != null);
    } on PlatformException catch (e) {
      // Handle invalid_arguments / directory_create_failed / security_exception / save_file_failed, etc.
      assert(e.code.isNotEmpty);
    }
  }
}
```

## 2. Constraints and Limitations

### 2.1 Compatibility

The plugin keeps the upstream Dart/Flutter SDK constraints (`sdk: ^3.8.0` and `flutter: ">=3.32.0"`), automatically covering Flutter 3.35 / 3.41 / 3.44. The OpenHarmony native HAR module uses only `@ohos.*` module imports and API ≤ 12 baseline interfaces.

Verified with the following build and automated test environment:

- **Flutter OHOS**: `3.41.9+ohos-1.0.4` (Dart `3.11.5`)
- **DevEco Studio**: `26.0.1`
- **OpenHarmony SDK**: `API 26` (`26.0.1.120`)

### 2.2 Permissions

On OpenHarmony, this plugin relies solely on the system `DocumentViewPicker` temporary URI grants and the `DOWNLOAD` mode public app directory. **No** additional permissions need to be declared in the host application's `module.json5`, and `fileShare.persistPermission` / `activatePermission` is not used.

### 2.3 Platform Differences and Limitations

1. **`pickDirectory()` device strategy**:
   - On **2-in-1 / PC devices** or **API 26+ devices** where `SystemCapability.FileManagement.UserFileService.FolderSelection` is available, `DocumentViewPicker.select` (`DocumentSelectMode.FOLDER`) is used for free folder selection and the returned path is validated with `stat.isDirectory()`. If the runtime throws capability-unsupported error `801`, it automatically falls back to `DOWNLOAD` mode.
   - On other devices (such as HarmonyOS 5.0–6.1 / API 12–23 phones, tablets, and emulators), `DocumentViewPicker.save` (`DocumentPickerMode.DOWNLOAD`) is used to grant permissionless access to the public app directory `Download/<bundleName>/` and return its directory URI.
2. **`saveFileToDirectory()` behavior**:
   - Aligned with Android: when a file or directory with the same name already exists, a directory-scoped mutex automatically renames the new file to `name (1).ext`, `name (2).ext`, etc., without overwriting existing files or directories. `replace` and `onFileExists` are ignored on OHOS.
   - `mimeType` is optional on OHOS (providing it remains fully compatible; omitting it does not fail).
   - `fileName` may contain `/` relative subdirectories (e.g. `reports/2026/report.pdf`), creating missing subdirectories automatically; absolute paths, empty segments, and `.` / `..` segments are rejected with `invalid_arguments`.
3. **Ignored cross-platform parameters**:
   - `localOnly` in `OpenFileDialogParams` and `SaveFileDialogParams` is ignored on OHOS (`DocumentViewPicker` has no local-only filter option).
   - iOS-only parameters (`dialogType`, `sourceType`, `allowEditing`, `allowedUtiTypes`) are ignored on OHOS.
4. **Concurrency guard and lifecycle**:
   - Only one system file/directory picker dialog may be active at a time; concurrent calls immediately fail with `already_active`. The active slot is released as soon as the picker closes so asynchronous cache copies or writes do not block subsequent dialogs.
   - When the plugin detaches from or re-attaches to a `UIAbility`, any pending dialog result resolves with `null` (cancelled) so Dart futures never hang indefinitely.

## 3. API

### 3.1 `FlutterFileDialog` Methods

| Method | Description | Android Support | iOS Support | OHOS Support |
| --- | --- | :---: | :---: | :---: |
| `pickFile({OpenFileDialogParams? params})` | Opens the system file picker for a single file; returns `null` when cancelled | ✅ | ✅ | ✅ |
| `pickDirectory()` | Opens the system directory picker and returns a `DirectoryLocation`, or `null` when cancelled (falls back to `DOWNLOAD` public directory on API < 26 phones/tablets) | ✅ | ✅ | ✅ |
| `isPickDirectorySupported()` | Deprecated; always returns `true` | ✅ | ✅ | ✅ |
| `saveFile({SaveFileDialogParams? params})` | Opens the system save dialog and writes the source file or in-memory bytes to the chosen location; returns `null` when cancelled | ✅ | ✅ | ✅ |
| `saveFileToDirectory(...)` | Saves bytes in the background to a directory returned by `pickDirectory()`, automatically creating missing relative subdirectories | ✅ | ✅ | ✅ |

### 3.2 `OpenFileDialogParams` Parameters

| Parameter | Type | Description | Android Support | iOS Support | OHOS Support |
| --- | --- | --- | :---: | :---: | :---: |
| `dialogType` | `OpenFileDialogType` | Dialog type (`document` / `image`) | ❌ (ignored) | ✅ | ❌ (ignored) |
| `sourceType` | `SourceType` | Image source type | ❌ (ignored) | ✅ | ❌ (ignored) |
| `allowEditing` | `bool` | Allow editing the picked image | ❌ (ignored) | ✅ | ❌ (ignored) |
| `allowedUtiTypes` | `List<String>?` | Allowed Apple UTI types | ❌ (ignored) | ✅ | ❌ (ignored) |
| `fileExtensionsFilter` | `List<String>?` | Allowed file extensions (pre-pick filter + case-insensitive post-pick validation) | ✅ | ✅ | ✅ |
| `mimeTypesFilter` | `List<String>?` | Allowed MIME types (mapped on OHOS to `fileSuffixFilters` via UTD and static fallback table) | ✅ | ❌ (ignored) | ✅ |
| `localOnly` | `bool` | Restrict picking to local device files only | ✅ | ❌ (ignored) | ❌ (ignored) |
| `copyFileToCacheDir` | `bool` | Copy picked file asynchronously to the app cache directory and return its path (`false` returns raw URI) | ✅ | ❌ (ignored) | ✅ |

### 3.3 `SaveFileDialogParams` Parameters

| Parameter | Type | Description | Android Support | iOS Support | OHOS Support |
| --- | --- | --- | :---: | :---: | :---: |
| `sourceFilePath` | `String?` | Path of the source file to save (mutually exclusive with `data`) | ✅ | ✅ | ✅ |
| `data` | `Uint8List?` | In-memory bytes to save (mutually exclusive with `sourceFilePath`; requires `fileName`) | ✅ | ✅ | ✅ |
| `fileName` | `String?` | Suggested file name (required when `data` is provided) | ✅ | ✅ | ✅ |
| `mimeTypesFilter` | `List<String>?` | Save dialog MIME type filter | ✅ | ❌ (ignored) | ❌ (ignored) |
| `localOnly` | `bool` | Restrict saving to local device storage only | ✅ | ❌ (ignored) | ❌ (ignored) |

### 3.4 `saveFileToDirectory` Parameters

| Parameter | Type | Description | Android Support | iOS Support | OHOS Support |
| --- | --- | --- | :---: | :---: | :---: |
| `directory` | `DirectoryLocation` | Target directory returned by `pickDirectory()` | ✅ | ✅ | ✅ |
| `data` | `Uint8List` | File bytes to write | ✅ | ✅ | ✅ |
| `fileName` | `String` | File name or relative path (e.g. `images/2026/a.png`); missing subdirectories are created automatically | ✅ | ✅ | ✅ |
| `mimeType` | `String?` | File MIME type (required on Android; optional on iOS and OHOS) | ✅ (required) | ✅ (optional) | ✅ (optional) |
| `replace` | `bool` | Whether to replace an existing file (Android and OHOS always auto-rename; ignored) | ❌ (ignored) | ✅ | ❌ (ignored) |
| `onFileExists` | `Future Function()?` | Callback invoked when a file exists (Android and OHOS always auto-rename; not invoked) | ❌ (ignored) | ✅ | ❌ (ignored) |

### 3.5 `PlatformException` Error Codes

| Error Code | Condition | Android Support | iOS Support | OHOS Support |
| --- | --- | :---: | :---: | :---: |
| `init_failed` | Plugin is not attached to a host `Activity` / `UIAbility` | ✅ | ❌ | ✅ |
| `internal_error` | Host context is unavailable or the system picker returned an unexpected state | ✅ | ✅ | ✅ |
| `already_active` | Another file/directory picker dialog is already active | ✅ | ❌ | ✅ |
| `activity_not_found` | No system component or capability is available to handle the picker request | ✅ | ❌ | ✅ |
| `invalid_arguments` | Missing required arguments or invalid relative path in `saveFileToDirectory` | ✅ | ✅ | ✅ |
| `file_not_found` | `sourceFilePath` passed to `saveFile` does not exist | ✅ | ✅ | ✅ |
| `invalid_file_extension` | Picked file's extension does not match `fileExtensionsFilter` | ✅ | ✅ | ✅ |
| `file_copy_failed` | Copying the picked file into the app cache directory failed | ✅ | ❌ | ✅ |
| `directory_create_failed` | Target root directory is invalid, an intermediate segment is a regular file, or subdirectory creation failed | ✅ | ✅ | ✅ |
| `security_exception` | System permission denied while accessing the destination URI or file | ✅ | ❌ | ✅ |
| `save_file_failed` | Creating or writing the target file failed | ✅ | ✅ | ✅ |

## 4. License

This project is licensed under the BSD 3-Clause License. See [LICENSE](./LICENSE) for details.
