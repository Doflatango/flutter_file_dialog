// Copyright (c) 2026 KineApps. All rights reserved.
//
// This source code is licensed under the BSD-style license found in the
// LICENSE file in the root directory of this source tree.

import assert from 'node:assert/strict';
import fs from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import path from 'node:path';
import { describe, it } from 'node:test';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const PLUGIN_SRC_DIR = path.resolve(
  __dirname,
  '../src/main/ets/components/plugin'
);

/**
 * Loads an ArkTS (.ets) source file by stripping TypeScript types and executing
 * it with controlled mocks for @ohos.* / @ohos/flutter_ohos dependencies.
 */
function loadEtsModule(fileName, mocks, options = {}) {
  const fullPath = path.join(PLUGIN_SRC_DIR, fileName);
  const rawSource = fs.readFileSync(fullPath, 'utf8');
  let jsSource = stripTypeScriptTypes(rawSource, { mode: 'strip' });

  // Convert ESM import/export statements into a lightweight module wrapper
  // suitable for vm execution without any external bundler.
  jsSource = jsSource
    .replace(
      /import\s+\{([^}]+)\}\s+from\s+['"]([^'"]+)['"];?/g,
      (_, imports, spec) => {
        const cleaned = imports
          .split(',')
          .map((s) => s.trim())
          .filter((s) => s.length > 0 && !s.startsWith('type '))
          .join(', ');
        if (cleaned.length === 0) {
          return '';
        }
        return `const { ${cleaned} } = __require(${JSON.stringify(spec)});`;
      }
    )
    .replace(
      /import\s+(\w+)\s+from\s+['"]([^'"]+)['"];?/g,
      (_, name, spec) => `const ${name} = __require(${JSON.stringify(spec)}).default;`
    )
    .replace(/export\s+default\s+class\s+(\w+)/g, 'exports.default = class $1')
    .replace(/export\s+class\s+(\w+)/g, 'class $1')
    .replace(/export\s+async\s+function\s+(\w+)/g, 'async function $1')
    .replace(/export\s+function\s+(\w+)/g, 'function $1')
    .replace(/export\s+const\s+(\w+)/g, 'const $1');

  // Collect exported identifiers from original source
  const exportedNames = new Set();
  for (const match of rawSource.matchAll(
    /export\s+(?:async\s+)?(?:function|class|const)\s+(\w+)/g
  )) {
    exportedNames.add(match[1]);
  }
  const exportFooter = Array.from(exportedNames)
    .map((name) => `exports.${name} = ${name};`)
    .join('\n');

  const exportsObj = {};
  const wrapped = `(function(exports, __require, canIUse) {\n${jsSource}\n${exportFooter}\n})`;
  const fn = vm.runInThisContext(wrapped, { filename: fullPath });
  const canIUseFn = options.canIUse || (() => false);
  fn(
    exportsObj,
    (spec) => {
      if (Object.prototype.hasOwnProperty.call(mocks, spec)) {
        return mocks[spec];
      }
      throw new Error(`Unexpected import '${spec}' in ${fileName}`);
    },
    canIUseFn
  );
  return exportsObj;
}

const OPEN_MODE = {
  READ_ONLY: 0o0,
  WRITE_ONLY: 0o1,
  READ_WRITE: 0o2,
  CREATE: 0o100,
  TRUNC: 0o1000,
};

const silentFlutterOhos = {
  Log: {
    d() {},
    i() {},
    w() {},
    e() {},
  },
  MethodChannel: class MockMethodChannel {
    constructor(messenger, name) {
      this.messenger = messenger;
      this.name = name;
      this.handler = null;
    }
    setMethodCallHandler(handler) {
      this.handler = handler;
    }
  },
};

function createFakeMethodResult() {
  let resolveDone;
  const done = new Promise((resolve) => {
    resolveDone = resolve;
  });
  return {
    done,
    successCount: 0,
    errorCount: 0,
    notImplementedCount: 0,
    lastSuccessValue: undefined,
    lastErrorCode: undefined,
    lastErrorMessage: undefined,
    lastErrorDetails: undefined,
    get completionCount() {
      return this.successCount + this.errorCount + this.notImplementedCount;
    },
    success(value) {
      this.successCount += 1;
      this.lastSuccessValue = value;
      resolveDone();
    },
    error(code, message, details) {
      this.errorCount += 1;
      this.lastErrorCode = code;
      this.lastErrorMessage = message;
      this.lastErrorDetails = details;
      resolveDone();
    },
    notImplemented() {
      this.notImplementedCount += 1;
      resolveDone();
    },
  };
}

function createMethodCall(method, args = null) {
  return {
    method,
    args,
    hasArgument(key) {
      return args !== null && Object.prototype.hasOwnProperty.call(args, key);
    },
    argument(key) {
      if (args === null) return null;
      return args[key];
    },
  };
}

function makeBizError(code, message) {
  return { code, message };
}

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

// In-memory virtual filesystem mock for @ohos.file.fs
function createMockFs() {
  const dirs = new Set(['/']);
  const files = new Map(); // path -> Uint8Array
  const openFds = new Map(); // fd -> { path, offset, mode }
  let nextFd = 100;

  const hooks = {
    onAccess: null,
    onStat: null,
    onMkdir: null,
    onOpen: null,
    onRead: null,
    onWrite: null,
    onTruncate: null,
    onFsync: null,
    onClose: null,
    onUnlink: null,
    onRmdir: null,
  };

  function parentOf(p) {
    const idx = p.lastIndexOf('/');
    if (idx <= 0) return '/';
    return p.slice(0, idx);
  }

  function normalize(p) {
    if (p.startsWith('file://docs/')) {
      return decodeURIComponent('/' + p.slice('file://docs/'.length));
    }
    return p;
  }

  function addDir(dirPath) {
    const parts = dirPath.split('/').filter(Boolean);
    let cur = '';
    for (const part of parts) {
      cur += '/' + part;
      dirs.add(cur);
    }
  }

  function addFile(filePath, content) {
    addDir(parentOf(filePath));
    files.set(
      filePath,
      content instanceof Uint8Array ? new Uint8Array(content) : new TextEncoder().encode(content)
    );
  }

  const fsApi = {
    OpenMode: OPEN_MODE,
    async access(p) {
      if (hooks.onAccess) return await hooks.onAccess(p);
      const np = normalize(p);
      return dirs.has(np) || files.has(np);
    },
    async stat(p) {
      if (hooks.onStat) return await hooks.onStat(p);
      if (dirs.has(p)) {
        return { isDirectory: () => true, isFile: () => false };
      }
      if (files.has(p)) {
        return { isDirectory: () => false, isFile: () => true };
      }
      throw makeBizError(13900002, 'No such file or directory');
    },
    async mkdir(p) {
      if (hooks.onMkdir) {
        const handled = await hooks.onMkdir(p);
        if (handled !== undefined) return handled;
      }
      if (dirs.has(p) || files.has(p)) {
        throw makeBizError(13900015, 'File exists');
      }
      const parent = parentOf(p);
      if (!dirs.has(parent)) {
        throw makeBizError(13900002, 'No such file or directory');
      }
      dirs.add(p);
    },
    async open(p, mode = OPEN_MODE.READ_ONLY) {
      if (hooks.onOpen) {
        const res = await hooks.onOpen(p, mode);
        if (res !== undefined) return res;
      }
      const np = normalize(p);
      if (dirs.has(np)) {
        throw makeBizError(13900019, 'Is a directory');
      }
      const exists = files.has(np);
      if (!exists) {
        if ((mode & OPEN_MODE.CREATE) === 0) {
          throw makeBizError(13900002, 'No such file or directory');
        }
        const parent = parentOf(np);
        if (!dirs.has(parent)) {
          throw makeBizError(13900002, 'No such file or directory');
        }
        files.set(np, new Uint8Array(0));
      } else if ((mode & OPEN_MODE.TRUNC) !== 0) {
        files.set(np, new Uint8Array(0));
      }
      const fd = nextFd++;
      openFds.set(fd, { path: np, offset: 0, mode });
      return { fd, path: np };
    },
    async read(fd, buffer) {
      if (hooks.onRead) return await hooks.onRead(fd, buffer);
      const entry = openFds.get(fd);
      if (!entry) throw makeBizError(13900008, 'Bad file descriptor');
      const data = files.get(entry.path) || new Uint8Array(0);
      const remaining = data.byteLength - entry.offset;
      if (remaining <= 0) return 0;
      const toRead = Math.min(remaining, buffer.byteLength);
      new Uint8Array(buffer).set(data.subarray(entry.offset, entry.offset + toRead));
      entry.offset += toRead;
      return toRead;
    },
    async write(fd, buffer, options = {}) {
      if (hooks.onWrite) return await hooks.onWrite(fd, buffer, options);
      const entry = openFds.get(fd);
      if (!entry) throw makeBizError(13900008, 'Bad file descriptor');
      const length = options.length !== undefined ? options.length : buffer.byteLength;
      const chunk = new Uint8Array(buffer, 0, length);
      const existing = files.get(entry.path) || new Uint8Array(0);
      const newSize = Math.max(existing.byteLength, entry.offset + length);
      const merged = new Uint8Array(newSize);
      merged.set(existing);
      merged.set(chunk, entry.offset);
      files.set(entry.path, merged);
      entry.offset += length;
      return length;
    },
    async truncate(fd, len = 0) {
      if (hooks.onTruncate) return await hooks.onTruncate(fd, len);
      const entry = openFds.get(fd);
      if (!entry) throw makeBizError(13900008, 'Bad file descriptor');
      const existing = files.get(entry.path) || new Uint8Array(0);
      files.set(entry.path, existing.slice(0, len));
      if (entry.offset > len) entry.offset = len;
    },
    async fsync(fd) {
      if (hooks.onFsync) return await hooks.onFsync(fd);
      if (!openFds.has(fd)) throw makeBizError(13900008, 'Bad file descriptor');
    },
    async close(fd) {
      if (hooks.onClose) await hooks.onClose(fd);
      openFds.delete(fd);
    },
    async unlink(p) {
      if (hooks.onUnlink) return await hooks.onUnlink(p);
      const np = normalize(p);
      if (!files.has(np)) throw makeBizError(13900002, 'No such file or directory');
      files.delete(np);
    },
    async rmdir(p) {
      if (hooks.onRmdir) return await hooks.onRmdir(p);
      const np = normalize(p);
      if (!dirs.has(np)) throw makeBizError(13900002, 'No such file or directory');
      dirs.delete(np);
    },
  };

  return { fsApi, dirs, files, openFds, hooks, addDir, addFile };
}

// Controllable UTD and FileUri mocks for PathUtils.ets
const mockUtdMap = new Map([
  ['application/x-utd-only', ['.utdext']],
]);

const pathUtilsMocks = {
  '@ohos.data.uniformTypeDescriptor': {
    default: {
      getUniformDataTypeByMIMEType(mimeType) {
        return mockUtdMap.has(mimeType) ? `utd.${mimeType}` : '';
      },
      getTypeDescriptor(typeId) {
        const mime = typeId.startsWith('utd.') ? typeId.slice(4) : '';
        const exts = mockUtdMap.get(mime);
        return exts ? { filenameExtensions: exts } : null;
      },
    },
  },
  '@ohos.file.fileuri': {
    default: {
      FileUri: class MockFileUri {
        constructor(uriOrPath) {
          if (uriOrPath.startsWith('bad://')) {
            throw new Error('Invalid URI');
          }
          if (uriOrPath.startsWith('file://docs/')) {
            this.path = decodeURIComponent('/' + uriOrPath.slice('file://docs/'.length));
          } else {
            this.path = uriOrPath;
          }
          const idx = this.path.lastIndexOf('/');
          this.name = idx >= 0 ? this.path.slice(idx + 1) : this.path;
        }
      },
    },
  },
};

const PathUtils = loadEtsModule('PathUtils.ets', pathUtilsMocks);
const SingleCompletionModule = loadEtsModule(
  'SingleCompletionResult.ets',
  { '@ohos/flutter_ohos': silentFlutterOhos }
);
const { SingleCompletionResult } = SingleCompletionModule;

function loadDocumentSaver(mockFs) {
  return loadEtsModule('DocumentSaver.ets', {
    '@ohos.base': {},
    '@ohos.file.fs': { default: mockFs.fsApi },
    '@ohos/flutter_ohos': silentFlutterOhos,
    './SingleCompletionResult': SingleCompletionModule,
  });
}

function createPluginHarness(options = {}) {
  const mockFs = createMockFs();
  const deviceInfo = {
    deviceType: options.deviceType ?? 'phone',
    sdkApiVersion: options.sdkApiVersion ?? 12,
  };
  let uuidSeq = 1;
  const pickerCalls = { select: [], save: [] };
  const pickerBehavior = {
    select: options.onPickerSelect || (async () => []),
    save: options.onPickerSave || (async () => []),
  };

  class MockDocumentSelectOptions {}
  class MockDocumentSaveOptions {}
  class MockDocumentViewPicker {
    constructor(ctx) {
      this.ctx = ctx;
    }
    async select(opts) {
      pickerCalls.select.push(opts);
      return await pickerBehavior.select(opts);
    }
    async save(opts) {
      pickerCalls.save.push(opts);
      return await pickerBehavior.save(opts);
    }
  }

  const pickerMock = {
    default: {
      DocumentSelectMode: { FILE: 0, FOLDER: 1, MIXED: 2 },
      DocumentPickerMode: { DEFAULT: 0, DOWNLOAD: 1 },
      DocumentSelectOptions: MockDocumentSelectOptions,
      DocumentSaveOptions: MockDocumentSaveOptions,
      DocumentViewPicker: MockDocumentViewPicker,
    },
  };

  const documentSaver = loadDocumentSaver(mockFs);
  const fileDialogModule = loadEtsModule(
    'FileDialog.ets',
    {
      '@ohos.app.ability.common': { default: {} },
      '@ohos.deviceInfo': { default: deviceInfo },
      '@ohos.file.fs': { default: mockFs.fsApi },
      '@ohos.file.picker': pickerMock,
      '@ohos.util': { default: { generateRandomUUID: () => `uuid-${uuidSeq++}` } },
      '@ohos/flutter_ohos': silentFlutterOhos,
      './DocumentSaver': documentSaver,
      './PathUtils': PathUtils,
      './SingleCompletionResult': SingleCompletionModule,
    },
    { canIUse: options.canIUse || (() => false) }
  );

  const pluginModule = loadEtsModule('FlutterFileDialogPlugin.ets', {
    '@ohos.app.ability.common': { default: {} },
    '@ohos.file.fs': { default: mockFs.fsApi },
    '@ohos/flutter_ohos': silentFlutterOhos,
    './DocumentSaver': documentSaver,
    './FileDialog': fileDialogModule,
    './PathUtils': PathUtils,
  });

  return {
    mockFs,
    deviceInfo,
    pickerCalls,
    pickerBehavior,
    DocumentSaver: documentSaver,
    FileDialog: fileDialogModule.FileDialog,
    FlutterFileDialogPlugin: pluginModule.default,
  };
}

// ============================================================================
// PathUtils tests
// ============================================================================

describe('PathUtils.parseRelativePath', () => {
  it('accepts flat and nested relative paths', () => {
    assert.deepEqual(PathUtils.parseRelativePath('file.txt'), ['file.txt']);
    assert.deepEqual(PathUtils.parseRelativePath('reports/2026/file.txt'), [
      'reports',
      '2026',
      'file.txt',
    ]);
    assert.deepEqual(PathUtils.parseRelativePath('中文目录/子目录/测试.pdf'), [
      '中文目录',
      '子目录',
      '测试.pdf',
    ]);
  });

  it('rejects empty, absolute, dot, dot-dot, double-slash, and trailing-slash paths', () => {
    assert.equal(PathUtils.parseRelativePath(''), null);
    assert.equal(PathUtils.parseRelativePath('.'), null);
    assert.equal(PathUtils.parseRelativePath('..'), null);
    assert.equal(PathUtils.parseRelativePath('/file.txt'), null);
    assert.equal(PathUtils.parseRelativePath('reports//file.txt'), null);
    assert.equal(PathUtils.parseRelativePath('reports/./file.txt'), null);
    assert.equal(PathUtils.parseRelativePath('reports/../file.txt'), null);
    assert.equal(PathUtils.parseRelativePath('reports/'), null);
  });
});

describe('PathUtils.cleanupFileName', () => {
  it('returns null for null input', () => {
    assert.equal(PathUtils.cleanupFileName(null), null);
  });

  it('preserves safe names and replaces disallowed characters with underscores', () => {
    assert.equal(PathUtils.cleanupFileName('report_2026.pdf'), 'report_2026.pdf');
    assert.equal(PathUtils.cleanupFileName('测试 报告.pdf'), '测试 报告.pdf');
    assert.equal(
      PathUtils.cleanupFileName('a\\b/c:d*e?f"g<h>i|j[k]l.txt'),
      'a_b_c_d_e_f_g_h_i_j_k_l.txt'
    );
  });
});

describe('PathUtils.getFileExtension & validateFileExtension', () => {
  it('extracts file extension accurately', () => {
    assert.equal(PathUtils.getFileExtension(null), null);
    assert.equal(PathUtils.getFileExtension('file.txt'), 'txt');
    assert.equal(PathUtils.getFileExtension('archive.tar.gz'), 'gz');
    assert.equal(PathUtils.getFileExtension('README'), '');
    assert.equal(PathUtils.getFileExtension('file.'), '');
  });

  it('validates extensions case-insensitively and allows wildcards or null/empty filters', () => {
    assert.equal(PathUtils.validateFileExtension('any.bin', null), true);
    assert.equal(PathUtils.validateFileExtension('any.bin', []), true);
    assert.equal(PathUtils.validateFileExtension('PHOTO.JPG', ['jpg', 'png']), true);
    assert.equal(PathUtils.validateFileExtension('doc.pdf', ['.PDF']), true);
    assert.equal(PathUtils.validateFileExtension('doc.pdf', ['jpg', 'png']), false);
    assert.equal(PathUtils.validateFileExtension('README', ['txt']), false);
    // Consistent with resolveFileSuffixFilters wildcard handling
    assert.equal(PathUtils.validateFileExtension('doc.pdf', ['*']), true);
    assert.equal(PathUtils.validateFileExtension('README', ['.*']), true);
    assert.equal(PathUtils.validateFileExtension('doc.pdf', ['*.*']), true);
  });
});

describe('PathUtils.resolveFileSuffixFilters', () => {
  it('returns null when both filters are null or empty', () => {
    assert.equal(PathUtils.resolveFileSuffixFilters(null, null), null);
    assert.equal(PathUtils.resolveFileSuffixFilters([], []), null);
  });

  it('normalizes, deduplicates, and comma-joins fileExtensionsFilter', () => {
    assert.deepEqual(
      PathUtils.resolveFileSuffixFilters(['PDF', '.txt', 'pdf', ' .Md '], null),
      ['.pdf,.txt,.md']
    );
    assert.equal(PathUtils.resolveFileSuffixFilters(['*'], null), null);
    assert.equal(PathUtils.resolveFileSuffixFilters(['.*'], null), null);
  });

  it('resolves MIME types via UTD and static fallback table as comma-joined filter', () => {
    assert.deepEqual(
      PathUtils.resolveFileSuffixFilters(null, ['application/pdf']),
      ['.pdf']
    );
    assert.deepEqual(
      PathUtils.resolveFileSuffixFilters(null, ['image/jpeg', 'image/png']),
      ['.jpg,.jpeg,.png']
    );
    assert.deepEqual(
      PathUtils.resolveFileSuffixFilters(null, ['application/x-utd-only']),
      ['.utdext']
    );
    const images = PathUtils.resolveFileSuffixFilters(null, ['image/*']);
    assert.ok(Array.isArray(images));
    assert.equal(images.length, 1);
    assert.ok(images[0].length <= 100);
    const parts = images[0].split(',');
    assert.ok(parts.includes('.jpg'));
    assert.ok(parts.includes('.png'));
  });

  it('omits filter when mimeTypesFilter includes */* or an unknown MIME type', () => {
    assert.equal(PathUtils.resolveFileSuffixFilters(null, ['*/*']), null);
    assert.equal(
      PathUtils.resolveFileSuffixFilters(null, ['application/pdf', '*/*']),
      null
    );
    assert.equal(
      PathUtils.resolveFileSuffixFilters(null, ['application/x-unknown-type']),
      null
    );
  });

  it('combines fileExtensionsFilter and mimeTypesFilter properly', () => {
    assert.deepEqual(
      PathUtils.resolveFileSuffixFilters(['jpg', 'png'], ['image/*']),
      ['.jpg,.png']
    );
    assert.deepEqual(
      PathUtils.resolveFileSuffixFilters(['md'], ['text/plain']),
      ['.md']
    );
    assert.deepEqual(
      PathUtils.resolveFileSuffixFilters(['pdf'], ['*/*']),
      ['.pdf']
    );
  });

  it('truncates trailing suffixes when comma-joined filter exceeds 100 characters', () => {
    // Each '.extXX' is 6 chars; with commas: 14 * 6 + 13 = 97 <= 100, 15th makes 104 > 100
    const manyExts = Array.from({ length: 20 }, (_, i) => `ext${String(i).padStart(2, '0')}`);
    const resolved = PathUtils.resolveFileSuffixFilters(manyExts, null);
    assert.ok(Array.isArray(resolved));
    assert.equal(resolved.length, 1);
    assert.ok(resolved[0].length <= 100);
    const kept = resolved[0].split(',');
    assert.equal(kept.length, 14);
    assert.equal(kept[0], '.ext00');
    assert.equal(kept[13], '.ext13');

    // A single suffix longer than 100 chars returns null
    assert.equal(PathUtils.resolveFileSuffixFilters(['a'.repeat(100)], null), null);
  });
});

describe('PathUtils.formatCollisionCandidate', () => {
  it('formats collision candidates consistently with Android/desktop conventions', () => {
    assert.equal(PathUtils.formatCollisionCandidate('report.pdf', 0), 'report.pdf');
    assert.equal(PathUtils.formatCollisionCandidate('report.pdf', 1), 'report (1).pdf');
    assert.equal(PathUtils.formatCollisionCandidate('report.pdf', 2), 'report (2).pdf');
    assert.equal(PathUtils.formatCollisionCandidate('archive.tar.gz', 1), 'archive.tar (1).gz');
    assert.equal(PathUtils.formatCollisionCandidate('README', 1), 'README (1)');
    assert.equal(PathUtils.formatCollisionCandidate('.gitignore', 1), '.gitignore (1)');
    assert.equal(PathUtils.formatCollisionCandidate('file.', 1), 'file. (1)');
  });
});

describe('PathUtils URI/path helpers', () => {
  it('normalizes directory paths by stripping trailing slashes while preserving root', () => {
    assert.equal(PathUtils.normalizeDirectoryPath('/a/b/'), '/a/b');
    assert.equal(PathUtils.normalizeDirectoryPath('/a/b///'), '/a/b');
    assert.equal(PathUtils.normalizeDirectoryPath('/'), '/');
    assert.equal(PathUtils.normalizeDirectoryPath(''), '');
  });

  it('joins paths without duplicate slashes', () => {
    assert.equal(PathUtils.joinPath('/a/b', 'c.txt'), '/a/b/c.txt');
    assert.equal(PathUtils.joinPath('/a/b/', 'c.txt'), '/a/b/c.txt');
  });

  it('extracts display names from FileUri and falls back on malformed URIs', () => {
    assert.equal(
      PathUtils.extractDisplayNameFromUri('file://docs/storage/Users/currentUser/Download/%E6%B5%8B%E8%AF%95.pdf'),
      '测试.pdf'
    );
    assert.equal(
      PathUtils.extractDisplayNameFromUri('bad://host/dir/%E6%8A%A5%E5%91%8A.txt?token=1'),
      '报告.txt'
    );
    assert.equal(PathUtils.extractDisplayNameFromUri(''), null);
  });

  it('resolves file URIs and plain paths', () => {
    assert.equal(PathUtils.resolveUriToPath('/data/local/tmp/a.txt'), '/data/local/tmp/a.txt');
    assert.equal(
      PathUtils.resolveUriToPath('file://docs/storage/Users/currentUser/Download/app'),
      '/storage/Users/currentUser/Download/app'
    );
  });
});

// ============================================================================
// SingleCompletionResult tests
// ============================================================================

describe('SingleCompletionResult', () => {
  it('delegates success once and ignores subsequent calls', () => {
    const fake = createFakeMethodResult();
    const res = new SingleCompletionResult(fake);

    res.success('/path/to/file');
    res.success('/second');
    res.error('code', 'msg', null);
    res.notImplemented();

    assert.equal(res.isSubmitted(), true);
    assert.equal(fake.successCount, 1);
    assert.equal(fake.lastSuccessValue, '/path/to/file');
    assert.equal(fake.errorCount, 0);
    assert.equal(fake.notImplementedCount, 0);
  });

  it('normalizes undefined success value to null', () => {
    const fake = createFakeMethodResult();
    const res = new SingleCompletionResult(fake);

    res.success(undefined);

    assert.equal(fake.successCount, 1);
    assert.equal(fake.lastSuccessValue, null);
  });

  it('delegates error once, normalizes null/undefined message, and ignores later replies', () => {
    const fake = createFakeMethodResult();
    const res = new SingleCompletionResult(fake);

    res.error('some_error', null, 'details');
    res.success('ignored');
    res.error('other', 'ignored', null);

    assert.equal(fake.errorCount, 1);
    assert.equal(fake.lastErrorCode, 'some_error');
    assert.equal(fake.lastErrorMessage, '');
    assert.equal(fake.lastErrorDetails, 'details');
    assert.equal(fake.successCount, 0);
  });

  it('delegates notImplemented once and suppresses subsequent success/error', () => {
    const fake = createFakeMethodResult();
    const res = new SingleCompletionResult(fake);

    res.notImplemented();
    res.success('value');
    res.error('err', 'msg', null);

    assert.equal(fake.notImplementedCount, 1);
    assert.equal(fake.successCount, 0);
    assert.equal(fake.errorCount, 0);
  });

  it('does not propagate exceptions thrown by inner MethodResult', () => {
    const throwingInner = {
      calls: 0,
      success() {
        this.calls += 1;
        throw new Error('Reply already submitted');
      },
      error() {
        this.calls += 1;
        throw new Error('Reply already submitted');
      },
      notImplemented() {
        this.calls += 1;
        throw new Error('Reply already submitted');
      },
    };

    const r1 = new SingleCompletionResult(throwingInner);
    assert.doesNotThrow(() => r1.success(null));

    const r2 = new SingleCompletionResult(throwingInner);
    assert.doesNotThrow(() => r2.error('err', 'msg', null));

    const r3 = new SingleCompletionResult(throwingInner);
    assert.doesNotThrow(() => r3.notImplemented());

    assert.equal(throwingInner.calls, 3);
  });
});

// ============================================================================
// DocumentSaver tests
// ============================================================================

describe('DocumentSaver', () => {
  it('formats BusinessError plain objects without returning [object Object]', () => {
    const mockFs = createMockFs();
    const ds = loadDocumentSaver(mockFs);

    assert.equal(ds.getErrorMessage(makeBizError(13900012, 'Permission denied')), 'Permission denied');
    assert.equal(ds.getErrorMessage({ code: 13900001 }), 'BusinessError 13900001');
    assert.equal(ds.getErrorMessage({}), 'Unknown error');
    assert.equal(
      ds.formatErrorDetails(makeBizError(13900012, 'Permission denied')),
      'BusinessError 13900012: Permission denied'
    );
    assert.equal(ds.formatErrorDetails({ code: 801 }), 'BusinessError 801');
    assert.equal(ds.formatErrorDetails(new Error('Disk full')), 'Error: Disk full');
    assert.equal(ds.isPermissionError(makeBizError(201, 'Denied')), true);
    assert.equal(ds.isPermissionError(makeBizError(13900001, 'EPERM')), true);
    assert.equal(ds.isPermissionError(makeBizError(13900012, 'EACCES')), true);
    assert.equal(ds.isPermissionError(makeBizError(13900002, 'ENOENT')), false);
  });

  it('openWritableUri falls back from READ_WRITE|TRUNC to READ_WRITE + truncate(0) on EPERM/EINVAL', async () => {
    const mockFs = createMockFs();
    mockFs.addFile('/dest/out.txt', 'old-long-content');
    const ds = loadDocumentSaver(mockFs);
    const openModes = [];
    let truncatedTo = null;

    mockFs.hooks.onOpen = async (p, mode) => {
      openModes.push(mode);
      if ((mode & OPEN_MODE.TRUNC) !== 0) {
        throw makeBizError(13900001, 'Operation not permitted');
      }
      return undefined; // fall through to default mock open
    };
    const origTruncate = mockFs.fsApi.truncate;
    mockFs.hooks.onTruncate = async (fd, len) => {
      truncatedTo = len;
      mockFs.hooks.onTruncate = null;
      await origTruncate(fd, len);
    };

    const file = await ds.openWritableUri('file://docs/dest/out.txt');
    assert.deepEqual(openModes, [
      OPEN_MODE.READ_WRITE | OPEN_MODE.TRUNC,
      OPEN_MODE.READ_WRITE,
    ]);
    assert.equal(truncatedTo, 0);
    assert.equal(mockFs.files.get('/dest/out.txt').byteLength, 0);
    await ds.closeQuietly(file.fd);
  });

  it('openWritableUri tolerates ESPIPE/EINVAL on truncate and rethrows other truncate errors while closing fd', async () => {
    const mockFs = createMockFs();
    mockFs.addFile('/dest/pipe.txt', 'abc');
    const ds = loadDocumentSaver(mockFs);

    mockFs.hooks.onOpen = async (_p, mode) => {
      if ((mode & OPEN_MODE.TRUNC) !== 0) {
        throw makeBizError(13900020, 'Invalid argument');
      }
      return undefined;
    };
    mockFs.hooks.onTruncate = async () => {
      throw makeBizError(13900026, 'Illegal seek');
    };

    const file = await ds.openWritableUri('file://docs/dest/pipe.txt');
    assert.equal(mockFs.openFds.has(file.fd), true);
    await ds.closeQuietly(file.fd);

    // Non-ESPIPE/EINVAL error during truncate must close fd and rethrow
    mockFs.hooks.onTruncate = async () => {
      throw makeBizError(13900005, 'I/O error');
    };
    await assert.rejects(
      () => ds.openWritableUri('file://docs/dest/pipe.txt'),
      (err) => err.code === 13900005
    );
    assert.equal(mockFs.openFds.size, 0);
  });

  it('writeBytesToFd handles sub-view Uint8Array and partial writes', async () => {
    const mockFs = createMockFs();
    mockFs.addFile('/dest/partial.bin', '');
    const ds = loadDocumentSaver(mockFs);

    const backing = new Uint8Array([99, 1, 2, 3, 4, 5, 88]);
    const slice = backing.subarray(1, 6); // [1, 2, 3, 4, 5]
    const file = await mockFs.fsApi.open('/dest/partial.bin', OPEN_MODE.READ_WRITE);

    const writtenChunks = [];
    mockFs.hooks.onWrite = async (_fd, buf, opts) => {
      const len = Math.min(2, opts.length);
      writtenChunks.push(Array.from(new Uint8Array(buf, 0, len)));
      return len;
    };

    await ds.writeBytesToFd(file.fd, slice);
    assert.deepEqual(writtenChunks, [[1, 2], [3, 4], [5]]);
    await ds.closeQuietly(file.fd);
  });

  it('runSaveTask maps DocumentSaveException, permission errors, and generic errors cleanly', async () => {
    const mockFs = createMockFs();
    const ds = loadDocumentSaver(mockFs);

    // DocumentSaveException
    const r1 = createFakeMethodResult();
    ds.runSaveTask(r1, async () => {
      throw new ds.DocumentSaveException('directory_create_failed', 'Failed to create');
    });
    await r1.done;
    assert.equal(r1.lastErrorCode, 'directory_create_failed');
    assert.equal(r1.lastErrorMessage, 'Failed to create');
    assert.equal(r1.lastErrorDetails, null);

    // Permission BusinessError -> security_exception with formatted details
    const r2 = createFakeMethodResult();
    ds.runSaveTask(r2, async () => {
      throw makeBizError(13900012, 'Permission denied');
    });
    await r2.done;
    assert.equal(r2.lastErrorCode, 'security_exception');
    assert.equal(r2.lastErrorMessage, 'Permission denied');
    assert.equal(r2.lastErrorDetails, 'BusinessError 13900012: Permission denied');

    // Generic BusinessError -> save_file_failed with formatted details
    const r3 = createFakeMethodResult();
    ds.runSaveTask(r3, async () => {
      throw makeBizError(13900025, 'No space left on device');
    });
    await r3.done;
    assert.equal(r3.lastErrorCode, 'save_file_failed');
    assert.equal(r3.lastErrorDetails, 'BusinessError 13900025: No space left on device');

    // Existing SingleCompletionResult is reused without double-wrapping
    const raw = createFakeMethodResult();
    const alreadyWrapped = new SingleCompletionResult(raw);
    ds.runSaveTask(alreadyWrapped, async () => '/ok/path.txt');
    await raw.done;
    assert.equal(alreadyWrapped.isSubmitted(), true);
    assert.equal(raw.lastSuccessValue, '/ok/path.txt');
  });
});

// ============================================================================
// FileDialog tests
// ============================================================================

describe('FileDialog', () => {
  it('replies internal_error when context is null', () => {
    const { FileDialog } = createPluginHarness();
    const dialog = new FileDialog(null);

    const r1 = createFakeMethodResult();
    dialog.pickDirectory(r1);
    assert.equal(r1.lastErrorCode, 'internal_error');

    const r2 = createFakeMethodResult();
    dialog.pickFile(r2, null, null, true);
    assert.equal(r2.lastErrorCode, 'internal_error');

    const r3 = createFakeMethodResult();
    dialog.saveFile(r3, '/src.txt', null, 'src.txt');
    assert.equal(r3.lastErrorCode, 'internal_error');
  });

  it('rejects concurrent dialog with already_active and ignores stale completion after cancel', async () => {
    const firstPicker = deferred();
    const secondPicker = deferred();
    let callNum = 0;
    const { FileDialog } = createPluginHarness({
      onPickerSave: () => (++callNum === 1 ? firstPicker.promise : secondPicker.promise),
    });
    const dialog = new FileDialog({ cacheDir: '/cache' });

    const r1 = createFakeMethodResult();
    dialog.pickDirectory(r1);

    const r2 = createFakeMethodResult();
    dialog.pickDirectory(r2);
    assert.equal(r2.errorCount, 1);
    assert.equal(r2.lastErrorCode, 'already_active');
    assert.equal(r1.completionCount, 0);

    // Cancel first pending dialog -> replies null and frees the slot
    dialog.cancelPendingResult();
    assert.equal(r1.successCount, 1);
    assert.equal(r1.lastSuccessValue, null);

    // Start a second dialog while first picker promise is still unresolved
    const r3 = createFakeMethodResult();
    dialog.pickDirectory(r3);
    assert.equal(r3.completionCount, 0);

    // Late resolution of first picker must be ignored and must not complete r3
    firstPicker.resolve(['file://docs/storage/stale']);
    await Promise.resolve();
    await Promise.resolve();
    assert.equal(r3.completionCount, 0);

    // Second picker resolves normally
    secondPicker.resolve(['file://docs/storage/fresh']);
    await r3.done;
    assert.equal(r3.successCount, 1);
    assert.equal(r3.lastSuccessValue, 'file://docs/storage/fresh');
  });

  it('saveFile checks arguments, missing source file, and does not launch picker if cancelled during existence check', async () => {
    const accessGate = deferred();
    const { FileDialog, mockFs, pickerCalls } = createPluginHarness({
      onPickerSave: async () => ['file://docs/dest/saved.txt'],
    });
    mockFs.addFile('/tmp/source.txt', 'hello');
    const dialog = new FileDialog({ cacheDir: '/cache' });

    // Missing both sourceFilePath and (fileName/data)
    const rInvalid = createFakeMethodResult();
    dialog.saveFile(rInvalid, null, null, null);
    assert.equal(rInvalid.lastErrorCode, 'invalid_arguments');

    // Missing source file -> file_not_found and slot released
    const rMissing = createFakeMethodResult();
    dialog.saveFile(rMissing, '/tmp/nope.txt', null, 'nope.txt');
    await rMissing.done;
    assert.equal(rMissing.lastErrorCode, 'file_not_found');

    // Cancel while checkSourceFileExists is suspended -> must NOT invoke picker.save
    mockFs.hooks.onAccess = async () => await accessGate.promise;
    const rRace = createFakeMethodResult();
    dialog.saveFile(rRace, '/tmp/source.txt', null, 'source.txt');
    dialog.cancelPendingResult();
    assert.equal(rRace.successCount, 1);
    assert.equal(rRace.lastSuccessValue, null);

    accessGate.resolve(true);
    await new Promise((r) => setImmediate(r));
    assert.equal(pickerCalls.save.length, 0);
  });

  it('saveFile writes data and sourceFilePath and maps picker errors cleanly', async () => {
    const { FileDialog, mockFs } = createPluginHarness({
      onPickerSave: async () => ['file://docs/dest/out.txt'],
    });
    mockFs.addFile('/dest/out.txt', 'stale-longer-bytes');
    mockFs.addFile('/src/in.txt', 'from-file');
    const dialog = new FileDialog({ cacheDir: '/cache' });

    // Save from Uint8Array data
    const r1 = createFakeMethodResult();
    dialog.saveFile(r1, null, new TextEncoder().encode('hi'), 'out.txt');
    await r1.done;
    assert.equal(r1.successCount, 1);
    assert.equal(r1.lastSuccessValue, '/dest/out.txt');
    assert.equal(new TextDecoder().decode(mockFs.files.get('/dest/out.txt')), 'hi');

    // Save from sourceFilePath
    const r2 = createFakeMethodResult();
    dialog.saveFile(r2, '/src/in.txt', null, null);
    await r2.done;
    assert.equal(r2.successCount, 1);
    assert.equal(new TextDecoder().decode(mockFs.files.get('/dest/out.txt')), 'from-file');
  });

  it('maps picker ability-missing errors to activity_not_found with formatted details', async () => {
    const { FileDialog } = createPluginHarness({
      onPickerSelect: async () => {
        throw makeBizError(16000019, 'No matching ability');
      },
    });
    const dialog = new FileDialog({ cacheDir: '/cache' });

    const r = createFakeMethodResult();
    dialog.pickFile(r, null, null, true);
    await r.done;
    assert.equal(r.lastErrorCode, 'activity_not_found');
    assert.equal(r.lastErrorDetails, 'BusinessError 16000019: No matching ability');
  });

  it('pickFile copies to unique cache dir, validates extensions (including wildcard), and cleans up on copy failure', async () => {
    const { FileDialog, mockFs, pickerBehavior } = createPluginHarness();
    mockFs.addDir('/cache');
    mockFs.addFile('/docs/report.PDF', 'pdf-bytes');
    const dialog = new FileDialog({ cacheDir: '/cache' });

    // copyFileToCacheDir: true with matching extension
    pickerBehavior.select = async () => ['file://docs/docs/report.PDF'];
    const r1 = createFakeMethodResult();
    dialog.pickFile(r1, ['pdf'], null, true);
    await r1.done;
    assert.equal(r1.successCount, 1);
    assert.equal(r1.lastSuccessValue, '/cache/file_dialog-uuid-1/report.PDF');
    assert.equal(new TextDecoder().decode(mockFs.files.get(r1.lastSuccessValue)), 'pdf-bytes');
    assert.equal(mockFs.openFds.size, 0);

    // copyFileToCacheDir: false returns raw URI; wildcard ['*'] passes post-pick validation
    const r2 = createFakeMethodResult();
    dialog.pickFile(r2, ['*'], null, false);
    await r2.done;
    assert.equal(r2.successCount, 1);
    assert.equal(r2.lastSuccessValue, 'file://docs/docs/report.PDF');

    // Invalid extension returns invalid_file_extension
    const r3 = createFakeMethodResult();
    dialog.pickFile(r3, ['png'], null, true);
    await r3.done;
    assert.equal(r3.lastErrorCode, 'invalid_file_extension');
    assert.equal(r3.lastErrorDetails, 'PDF');

    // Copy failure cleans up partial file & temp subdir and returns formatted details
    mockFs.hooks.onRead = async () => {
      throw makeBizError(13900005, 'I/O error');
    };
    const r4 = createFakeMethodResult();
    dialog.pickFile(r4, null, null, true);
    await r4.done;
    assert.equal(r4.lastErrorCode, 'file_copy_failed');
    assert.equal(r4.lastErrorDetails, 'BusinessError 13900005: I/O error');
    assert.equal(mockFs.dirs.has('/cache/file_dialog-uuid-2'), false);
    assert.equal(mockFs.files.has('/cache/file_dialog-uuid-2/report.PDF'), false);
    assert.equal(mockFs.openFds.size, 0);
  });

  it('pickDirectory uses FOLDER on 2in1/API26+, falls back on 801, and uses DOWNLOAD on API < 26 phone', async () => {
    // 1. 2in1 with FolderSelection -> FOLDER mode + verifies directory
    const h2in1 = createPluginHarness({
      deviceType: '2in1',
      sdkApiVersion: 12,
      canIUse: () => true,
      onPickerSelect: async () => ['file://docs/storage/picked_dir'],
    });
    h2in1.mockFs.addDir('/storage/picked_dir');
    const d1 = new h2in1.FileDialog({ cacheDir: '/cache' });
    const r1 = createFakeMethodResult();
    d1.pickDirectory(r1);
    await r1.done;
    assert.equal(r1.lastSuccessValue, 'file://docs/storage/picked_dir');
    assert.equal(h2in1.pickerCalls.select.length, 1);
    assert.equal(h2in1.pickerCalls.select[0].selectMode, 1); // FOLDER

    // 2. 2in1 FOLDER returns 801 -> falls back to DOWNLOAD
    const hFallback = createPluginHarness({
      deviceType: '2in1',
      sdkApiVersion: 12,
      canIUse: () => true,
      onPickerSelect: async () => {
        throw makeBizError(801, 'Capability not supported');
      },
      onPickerSave: async () => ['file://docs/storage/Download/app'],
    });
    const d2 = new hFallback.FileDialog({ cacheDir: '/cache' });
    const r2 = createFakeMethodResult();
    d2.pickDirectory(r2);
    await r2.done;
    assert.equal(r2.lastSuccessValue, 'file://docs/storage/Download/app');
    assert.equal(hFallback.pickerCalls.save[0].pickerMode, 1); // DOWNLOAD

    // 3. Phone API 12 -> directly uses DOWNLOAD without calling select
    const hPhone = createPluginHarness({
      deviceType: 'phone',
      sdkApiVersion: 12,
      canIUse: () => true, // even if canIUse false-positives on simulator
      onPickerSave: async () => ['file://docs/storage/Download/app'],
    });
    const d3 = new hPhone.FileDialog({ cacheDir: '/cache' });
    const r3 = createFakeMethodResult();
    d3.pickDirectory(r3);
    await r3.done;
    assert.equal(r3.lastSuccessValue, 'file://docs/storage/Download/app');
    assert.equal(hPhone.pickerCalls.select.length, 0);
    assert.equal(hPhone.pickerCalls.save.length, 1);
  });
});

// ============================================================================
// FlutterFileDialogPlugin tests
// ============================================================================

describe('FlutterFileDialogPlugin', () => {
  function attachPlugin(harness, ctx = { cacheDir: '/cache' }) {
    const plugin = new harness.FlutterFileDialogPlugin();
    plugin.onAttachedToAbility({
      getAbility: () => ({ context: ctx }),
    });
    return plugin;
  }

  it('replies init_failed when detached and cancels pending dialog on re-attach or detach', () => {
    const pendingPicker = deferred();
    const harness = createPluginHarness({
      onPickerSave: () => pendingPicker.promise,
    });
    const plugin = new harness.FlutterFileDialogPlugin();

    // Detached -> init_failed
    const rDetached = createFakeMethodResult();
    plugin.onMethodCall(createMethodCall('pickDirectory'), rDetached);
    assert.equal(rDetached.lastErrorCode, 'init_failed');

    // Attach and start a dialog
    plugin.onAttachedToAbility({ getAbility: () => ({ context: { cacheDir: '/cache' } }) });
    const r1 = createFakeMethodResult();
    plugin.onMethodCall(createMethodCall('pickDirectory'), r1);
    assert.equal(r1.completionCount, 0);

    // Re-attach without detach -> cancels r1 as null
    plugin.onAttachedToAbility({ getAbility: () => ({ context: { cacheDir: '/cache' } }) });
    assert.equal(r1.successCount, 1);
    assert.equal(r1.lastSuccessValue, null);

    // Start another dialog and detach -> cancels r2 as null
    const r2 = createFakeMethodResult();
    plugin.onMethodCall(createMethodCall('pickDirectory'), r2);
    plugin.onDetachedFromAbility();
    assert.equal(r2.successCount, 1);
    assert.equal(r2.lastSuccessValue, null);
  });

  it('saveFileToDirectory validates arguments and relative paths synchronously', () => {
    const harness = createPluginHarness();
    const plugin = attachPlugin(harness);
    const bytes = new Uint8Array([1, 2, 3]);

    const rNoDir = createFakeMethodResult();
    plugin.onMethodCall(
      createMethodCall('saveFileToDirectory', { fileName: 'a.txt', data: bytes }),
      rNoDir
    );
    assert.equal(rNoDir.lastErrorCode, 'invalid_arguments');

    const rEscape = createFakeMethodResult();
    plugin.onMethodCall(
      createMethodCall('saveFileToDirectory', {
        directory: 'file://docs/root',
        fileName: '../escape.txt',
        data: bytes,
      }),
      rEscape
    );
    assert.equal(rEscape.lastErrorCode, 'invalid_arguments');
    assert.equal(rEscape.lastErrorMessage, "Invalid 'fileName'");
  });

  it('saveFileToDirectory auto-creates subdirectories, uses stat fast-path, and serializes concurrent collisions across trailing-slash variants', async () => {
    const harness = createPluginHarness();
    harness.mockFs.addDir('/root');
    const plugin = attachPlugin(harness);

    let mkdirCount = 0;
    harness.mockFs.hooks.onMkdir = async () => {
      mkdirCount += 1;
      // Yield once to maximize concurrency overlap
      await Promise.resolve();
      return undefined; // fall through to default mock mkdir
    };

    const r1 = createFakeMethodResult();
    const r2 = createFakeMethodResult();
    // Concurrent saves to same new nested subdir with same filename & trailing-slash variant
    plugin.onMethodCall(
      createMethodCall('saveFileToDirectory', {
        directory: 'file://docs/root',
        fileName: 'reports/2026/a.txt',
        data: new TextEncoder().encode('first'),
      }),
      r1
    );
    plugin.onMethodCall(
      createMethodCall('saveFileToDirectory', {
        directory: 'file://docs/root/',
        fileName: 'reports/2026/a.txt',
        data: new TextEncoder().encode('second'),
      }),
      r2
    );

    await Promise.all([r1.done, r2.done]);
    assert.equal(r1.successCount, 1);
    assert.equal(r2.successCount, 1);
    assert.equal(r1.lastSuccessValue, '/root/reports/2026/a.txt');
    assert.equal(r2.lastSuccessValue, '/root/reports/2026/a (1).txt');
    assert.equal(mkdirCount, 2); // 'reports' + '2026' created once total
    assert.equal(
      new TextDecoder().decode(harness.mockFs.files.get('/root/reports/2026/a.txt')),
      'first'
    );
    assert.equal(
      new TextDecoder().decode(harness.mockFs.files.get('/root/reports/2026/a (1).txt')),
      'second'
    );
  });

  it('saveFileToDirectory reports directory_create_failed when intermediate segment is a regular file or root is missing', async () => {
    const harness = createPluginHarness();
    harness.mockFs.addFile('/root/reports', 'i-am-a-file');
    const plugin = attachPlugin(harness);

    const rFileSegment = createFakeMethodResult();
    plugin.onMethodCall(
      createMethodCall('saveFileToDirectory', {
        directory: 'file://docs/root',
        fileName: 'reports/a.txt',
        data: new Uint8Array([1]),
      }),
      rFileSegment
    );
    await rFileSegment.done;
    assert.equal(rFileSegment.lastErrorCode, 'directory_create_failed');

    const rMissingRoot = createFakeMethodResult();
    plugin.onMethodCall(
      createMethodCall('saveFileToDirectory', {
        directory: 'file://docs/no_such_root',
        fileName: 'a.txt',
        data: new Uint8Array([1]),
      }),
      rMissingRoot
    );
    await rMissingRoot.done;
    assert.equal(rMissingRoot.lastErrorCode, 'directory_create_failed');
  });

  it('saveFileToDirectory maps permission errors to security_exception and unlinks partial files on write failure', async () => {
    const harness = createPluginHarness();
    harness.mockFs.addDir('/root');
    const plugin = attachPlugin(harness);

    // Permission error on stat -> security_exception
    harness.mockFs.hooks.onStat = async () => {
      throw makeBizError(13900012, 'Permission denied');
    };
    const rPerm = createFakeMethodResult();
    plugin.onMethodCall(
      createMethodCall('saveFileToDirectory', {
        directory: 'file://docs/root',
        fileName: 'a.txt',
        data: new Uint8Array([1]),
      }),
      rPerm
    );
    await rPerm.done;
    assert.equal(rPerm.lastErrorCode, 'security_exception');
    assert.equal(rPerm.lastErrorDetails, 'BusinessError 13900012: Permission denied');

    // Write failure -> closes fd, unlinks partial file, replies save_file_failed
    harness.mockFs.hooks.onStat = null;
    harness.mockFs.hooks.onWrite = async () => {
      throw makeBizError(13900025, 'No space left on device');
    };
    const rWriteFail = createFakeMethodResult();
    plugin.onMethodCall(
      createMethodCall('saveFileToDirectory', {
        directory: 'file://docs/root',
        fileName: 'partial.txt',
        data: new Uint8Array([1, 2, 3]),
      }),
      rWriteFail
    );
    await rWriteFail.done;
    assert.equal(rWriteFail.lastErrorCode, 'save_file_failed');
    assert.equal(harness.mockFs.files.has('/root/partial.txt'), false);
    assert.equal(harness.mockFs.openFds.size, 0);
  });
});
