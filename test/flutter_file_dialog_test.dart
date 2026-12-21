import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('flutter_file_dialog');
  final List<MethodCall> log = <MethodCall>[];
  Future<Object?> Function(MethodCall methodCall)? handler;

  setUp(() {
    log.clear();
    handler = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
      log.add(methodCall);
      if (handler != null) {
        return handler!(methodCall);
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('pickFile', () {
    test('invokes pickFile with null arguments when params is omitted',
        () async {
      handler = (_) async => '/cache/file.txt';

      final String? result = await FlutterFileDialog.pickFile();

      expect(result, '/cache/file.txt');
      expect(log, hasLength(1));
      expect(log.single.method, 'pickFile');
      expect(log.single.arguments, isNull);
    });

    test('serializes OpenFileDialogParams accurately', () async {
      handler = (_) async => '/cache/photo.png';

      const OpenFileDialogParams params = OpenFileDialogParams(
        dialogType: OpenFileDialogType.image,
        sourceType: SourceType.camera,
        allowEditing: true,
        allowedUtiTypes: <String>['public.png'],
        fileExtensionsFilter: <String>['png', 'jpg'],
        mimeTypesFilter: <String>['image/png', 'image/jpeg'],
        localOnly: true,
        copyFileToCacheDir: false,
      );

      final String? result = await FlutterFileDialog.pickFile(params: params);

      expect(result, '/cache/photo.png');
      expect(log, hasLength(1));
      expect(log.single.method, 'pickFile');
      expect(log.single.arguments, <String, Object?>{
        'dialogType': 'image',
        'sourceType': 'camera',
        'allowEditing': true,
        'allowedUtiTypes': <String>['public.png'],
        'fileExtensionsFilter': <String>['png', 'jpg'],
        'mimeTypesFilter': <String>['image/png', 'image/jpeg'],
        'localOnly': true,
        'copyFileToCacheDir': false,
      });
    });

    test('serializes default OpenFileDialogParams values', () async {
      handler = (_) async => null;

      final String? result = await FlutterFileDialog.pickFile(
        params: const OpenFileDialogParams(),
      );

      expect(result, isNull);
      expect(log.single.arguments, <String, Object?>{
        'dialogType': 'document',
        'sourceType': 'photoLibrary',
        'allowEditing': false,
        'allowedUtiTypes': null,
        'fileExtensionsFilter': null,
        'mimeTypesFilter': null,
        'localOnly': false,
        'copyFileToCacheDir': true,
      });
    });

    test('propagates PlatformException from channel', () async {
      handler = (_) async {
        throw PlatformException(
          code: 'invalid_file_extension',
          message: 'Invalid file type was picked',
        );
      };

      await expectLater(
        FlutterFileDialog.pickFile(),
        throwsA(
          isA<PlatformException>().having(
            (PlatformException e) => e.code,
            'code',
            'invalid_file_extension',
          ),
        ),
      );
    });
  });

  group('pickDirectory', () {
    test('returns DirectoryLocation wrapping raw URI', () async {
      const String uri = 'file://docs/storage/Users/currentUser/Download/app';
      handler = (_) async => uri;

      final DirectoryLocation? directory =
          await FlutterFileDialog.pickDirectory();

      expect(directory, isNotNull);
      expect(directory.toString(), uri);
      expect(log, hasLength(1));
      expect(log.single.method, 'pickDirectory');
      expect(log.single.arguments, isNull);
    });

    test('returns null when user cancels', () async {
      handler = (_) async => null;

      final DirectoryLocation? directory =
          await FlutterFileDialog.pickDirectory();

      expect(directory, isNull);
      expect(log.single.method, 'pickDirectory');
    });

    test('isPickDirectorySupported returns true', () async {
      // ignore: deprecated_member_use_from_same_package
      expect(await FlutterFileDialog.isPickDirectorySupported(), isTrue);
    });
  });

  group('saveFile', () {
    test('serializes sourceFilePath params', () async {
      handler = (_) async => '/saved/doc.pdf';

      const SaveFileDialogParams params = SaveFileDialogParams(
        sourceFilePath: '/tmp/doc.pdf',
        fileName: 'custom.pdf',
        mimeTypesFilter: <String>['application/pdf'],
        localOnly: true,
      );

      final String? savedPath = await FlutterFileDialog.saveFile(params: params);

      expect(savedPath, '/saved/doc.pdf');
      expect(log.single.method, 'saveFile');
      expect(log.single.arguments, <String, Object?>{
        'sourceFilePath': '/tmp/doc.pdf',
        'data': null,
        'fileName': 'custom.pdf',
        'mimeTypesFilter': <String>['application/pdf'],
        'localOnly': true,
      });
    });

    test('serializes data and fileName params', () async {
      handler = (_) async => '/saved/notes.txt';
      final Uint8List bytes = Uint8List.fromList(<int>[1, 2, 3, 4]);

      final SaveFileDialogParams params = SaveFileDialogParams(
        data: bytes,
        fileName: 'notes.txt',
      );

      final String? savedPath = await FlutterFileDialog.saveFile(params: params);

      expect(savedPath, '/saved/notes.txt');
      expect(log.single.method, 'saveFile');
      expect(log.single.arguments, <String, Object?>{
        'sourceFilePath': null,
        'data': bytes,
        'fileName': 'notes.txt',
        'mimeTypesFilter': null,
        'localOnly': false,
      });
    });

    test('returns null when cancelled', () async {
      handler = (_) async => null;

      final String? savedPath = await FlutterFileDialog.saveFile(
        params: const SaveFileDialogParams(sourceFilePath: '/tmp/doc.pdf'),
      );

      expect(savedPath, isNull);
    });

    test('enforces SaveFileDialogParams constructor assertions', () {
      expect(
        () => SaveFileDialogParams(),
        throwsAssertionError,
      );
      expect(
        () => SaveFileDialogParams(
          sourceFilePath: '/tmp/a.txt',
          data: Uint8List.fromList(<int>[1]),
          fileName: 'a.txt',
        ),
        throwsAssertionError,
      );
      expect(
        () => SaveFileDialogParams(
          data: Uint8List.fromList(<int>[1]),
        ),
        throwsAssertionError,
      );
      expect(
        () => SaveFileDialogParams(
          data: Uint8List.fromList(<int>[1]),
          fileName: '',
        ),
        throwsAssertionError,
      );
    });
  });

  group('saveFileToDirectory', () {
    test('serializes arguments including subdirectory fileName and optional mimeType',
        () async {
      const String dirUri = 'file://docs/storage/Users/currentUser/Download/app';
      final Uint8List bytes = Uint8List.fromList(<int>[10, 20, 30]);
      handler = (MethodCall call) async {
        if (call.method == 'pickDirectory') {
          return dirUri;
        }
        return '/storage/Users/currentUser/Download/app/reports/2026/report.pdf';
      };

      final DirectoryLocation? directory =
          await FlutterFileDialog.pickDirectory();
      expect(directory, isNotNull);

      final String? savedPath = await FlutterFileDialog.saveFileToDirectory(
        directory: directory!,
        data: bytes,
        fileName: 'reports/2026/report.pdf',
        mimeType: null,
        replace: true,
      );

      expect(
        savedPath,
        '/storage/Users/currentUser/Download/app/reports/2026/report.pdf',
      );
      expect(log, hasLength(2));
      expect(log[1].method, 'saveFileToDirectory');
      expect(log[1].arguments, <String, Object?>{
        'directory': dirUri,
        'data': bytes,
        'fileName': 'reports/2026/report.pdf',
        'mimeType': null,
        'replace': true,
      });
    });

    test('invokes onFileExists and returns null on file_already_exists',
        () async {
      const String dirUri = 'file://docs/dir';
      bool callbackInvoked = false;
      handler = (MethodCall call) async {
        if (call.method == 'pickDirectory') {
          return dirUri;
        }
        throw PlatformException(code: 'file_already_exists');
      };

      final DirectoryLocation? directory =
          await FlutterFileDialog.pickDirectory();
      final String? result = await FlutterFileDialog.saveFileToDirectory(
        directory: directory!,
        data: Uint8List.fromList(<int>[1]),
        fileName: 'dup.txt',
        mimeType: 'text/plain',
        onFileExists: () async {
          callbackInvoked = true;
        },
      );

      expect(result, isNull);
      expect(callbackInvoked, isTrue);
    });

    test('returns null on file_already_exists when onFileExists is null',
        () async {
      handler = (MethodCall call) async {
        if (call.method == 'pickDirectory') {
          return 'file://docs/dir';
        }
        throw PlatformException(code: 'file_already_exists');
      };

      final DirectoryLocation? directory =
          await FlutterFileDialog.pickDirectory();
      final String? result = await FlutterFileDialog.saveFileToDirectory(
        directory: directory!,
        data: Uint8List.fromList(<int>[1]),
        fileName: 'dup.txt',
      );

      expect(result, isNull);
    });

    test('rethrows non-file_already_exists PlatformException', () async {
      handler = (MethodCall call) async {
        if (call.method == 'pickDirectory') {
          return 'file://docs/dir';
        }
        throw PlatformException(
          code: 'directory_create_failed',
          message: 'Failed to create the target directory',
        );
      };

      final DirectoryLocation? directory =
          await FlutterFileDialog.pickDirectory();

      await expectLater(
        FlutterFileDialog.saveFileToDirectory(
          directory: directory!,
          data: Uint8List.fromList(<int>[1]),
          fileName: 'sub/file.txt',
        ),
        throwsA(
          isA<PlatformException>().having(
            (PlatformException e) => e.code,
            'code',
            'directory_create_failed',
          ),
        ),
      );
    });
  });
}
