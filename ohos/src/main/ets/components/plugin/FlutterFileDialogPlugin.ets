// Copyright (c) 2026 KineApps. All rights reserved.
//
// This source code is licensed under the BSD-style license found in the
// LICENSE file in the root directory of this source tree.

import common from '@ohos.app.ability.common';
import fs from '@ohos.file.fs';
import {
  AbilityAware,
  AbilityPluginBinding,
  Any,
  FlutterPlugin,
  FlutterPluginBinding,
  Log,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult
} from '@ohos/flutter_ohos';
import {
  closeQuietly,
  DocumentSaveException,
  ERR_EEXIST,
  ERR_ENOENT,
  getErrorCode,
  getErrorMessage,
  isPermissionError,
  runSaveTask,
  writeBytesToFd
} from './DocumentSaver';
import { FileDialog } from './FileDialog';
import {
  formatCollisionCandidate,
  joinPath,
  normalizeDirectoryPath,
  parseRelativePath,
  resolveUriToPath
} from './PathUtils';

const LOG_TAG: string = 'FlutterFileDialogPlugin';
const CHANNEL_NAME: string = 'flutter_file_dialog';
const MAX_COLLISION_ATTEMPTS: number = 10000;

interface ReservedFile {
  file: fs.File;
  path: string;
}

export default class FlutterFileDialogPlugin
  implements FlutterPlugin, AbilityAware, MethodCallHandler {
  private pluginBinding: FlutterPluginBinding | null = null;
  private abilityBinding: AbilityPluginBinding | null = null;
  private methodChannel: MethodChannel | null = null;
  private fileDialog: FileDialog | null = null;

  private readonly directoryLocks: Map<string, Promise<void>> = new Map<string, Promise<void>>();

  public getUniqueClassName(): string {
    return 'FlutterFileDialogPlugin';
  }

  public onAttachedToEngine(binding: FlutterPluginBinding): void {
    Log.d(LOG_TAG, 'onAttachedToEngine - IN');
    if (this.pluginBinding !== null) {
      Log.w(LOG_TAG, 'onAttachedToEngine - already attached');
    }
    this.pluginBinding = binding;
    this.methodChannel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.methodChannel.setMethodCallHandler(this);
    Log.d(LOG_TAG, 'onAttachedToEngine - OUT');
  }

  public onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    Log.d(LOG_TAG, 'onDetachedFromEngine - IN');
    if (this.pluginBinding === null) {
      Log.w(LOG_TAG, 'onDetachedFromEngine - already detached');
    }
    this.pluginBinding = null;
    if (this.methodChannel !== null) {
      this.methodChannel.setMethodCallHandler(null);
      this.methodChannel = null;
    }
    Log.d(LOG_TAG, 'onDetachedFromEngine - OUT');
  }

  public onAttachedToAbility(binding: AbilityPluginBinding): void {
    Log.d(LOG_TAG, 'onAttachedToAbility - IN');
    if (this.fileDialog !== null) {
      this.fileDialog.cancelPendingResult();
      this.fileDialog = null;
    }
    this.abilityBinding = binding;
    const context: common.UIAbilityContext | null = this.getAbilityContext();
    this.fileDialog = new FileDialog(context);
    Log.d(LOG_TAG, 'onAttachedToAbility - OUT');
  }

  public onDetachedFromAbility(): void {
    Log.d(LOG_TAG, 'onDetachedFromAbility - IN');
    if (this.fileDialog !== null) {
      this.fileDialog.cancelPendingResult();
      this.fileDialog = null;
    }
    this.abilityBinding = null;
    Log.d(LOG_TAG, 'onDetachedFromAbility - OUT');
  }

  public onMethodCall(call: MethodCall, result: MethodResult): void {
    Log.d(LOG_TAG, `onMethodCall - IN, method=${call.method}`);
    if (this.abilityBinding === null || this.fileDialog === null) {
      result.error('init_failed', 'Not attached to ability', null);
      return;
    }

    switch (call.method) {
      case 'pickDirectory':
        this.fileDialog.pickDirectory(result);
        break;
      case 'pickFile':
        this.fileDialog.pickFile(
          result,
          this.parseStringArrayArgument(call, 'fileExtensionsFilter'),
          this.parseStringArrayArgument(call, 'mimeTypesFilter'),
          this.parseBooleanArgument(call, 'copyFileToCacheDir', true)
        );
        break;
      case 'saveFile':
        this.fileDialog.saveFile(
          result,
          this.parseStringArgument(call, 'sourceFilePath'),
          this.parseUint8ArrayArgument(call, 'data'),
          this.parseStringArgument(call, 'fileName')
        );
        break;
      case 'saveFileToDirectory':
        this.saveFileToDirectory(
          result,
          this.parseStringArgument(call, 'directory'),
          this.parseStringArgument(call, 'fileName'),
          this.parseUint8ArrayArgument(call, 'data')
        );
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  private saveFileToDirectory(
    result: MethodResult,
    directory: string | null,
    fileName: string | null,
    data: Uint8Array | null
  ): void {
    Log.d(LOG_TAG, 'saveFileToDirectory - IN');

    if (directory === null || directory.length === 0) {
      result.error('invalid_arguments', "Missing 'directory'", null);
      return;
    }
    if (fileName === null || fileName.length === 0) {
      result.error('invalid_arguments', "Missing 'fileName'", null);
      return;
    }
    if (data === null) {
      result.error('invalid_arguments', "Missing 'data'", null);
      return;
    }

    const context: common.UIAbilityContext | null = this.getAbilityContext();
    if (context === null) {
      result.error('internal_error', 'No ability context is available', null);
      return;
    }

    const pathSegments: Array<string> | null = parseRelativePath(fileName);
    if (pathSegments === null) {
      result.error('invalid_arguments', "Invalid 'fileName'", null);
      return;
    }

    const relativePath: Array<string> = pathSegments.slice(0, pathSegments.length - 1);
    const leafName: string = pathSegments[pathSegments.length - 1];
    const rootDirPath: string = normalizeDirectoryPath(resolveUriToPath(directory));

    runSaveTask(result, async (): Promise<string | null> => {
      const reserved: ReservedFile = await this.withDirectoryLock(
        rootDirPath,
        async (): Promise<ReservedFile> => {
          const targetDirPath: string = await this.resolveTargetDirectory(
            rootDirPath,
            relativePath
          );
          return await this.reserveUniqueFile(targetDirPath, leafName);
        }
      );

      let writeSucceeded: boolean = false;
      try {
        await writeBytesToFd(reserved.file.fd, data);
        writeSucceeded = true;
      } finally {
        await closeQuietly(reserved.file.fd);
        if (!writeSucceeded) {
          try {
            await fs.unlink(reserved.path);
          } catch (cleanupErr) {
            Log.w(
              LOG_TAG,
              `Failed to remove partial file '${reserved.path}': ${getErrorMessage(cleanupErr as Object)}`
            );
          }
        }
      }
      return reserved.path;
    });

    Log.d(LOG_TAG, 'saveFileToDirectory - OUT');
  }

  private async resolveTargetDirectory(
    rootDirPath: string,
    relativePath: Array<string>
  ): Promise<string> {
    if (rootDirPath.length === 0) {
      throw new DocumentSaveException(
        'directory_create_failed',
        'Failed to create the target directory'
      );
    }

    // Fast path: check the final target directory with a single stat() call.
    // On POSIX, a valid directory at root/a/b implies every ancestor is valid.
    let targetDirPath: string = rootDirPath;
    for (let i: number = 0; i < relativePath.length; i++) {
      targetDirPath = joinPath(targetDirPath, relativePath[i]);
    }
    try {
      const targetStat: fs.Stat = await fs.stat(targetDirPath);
      if (targetStat.isDirectory()) {
        return targetDirPath;
      }
      throw new DocumentSaveException(
        'directory_create_failed',
        'Failed to create the target directory'
      );
    } catch (err) {
      if (err instanceof DocumentSaveException || isPermissionError(err as Object)) {
        throw err as Error;
      }
      const code: number | null = getErrorCode(err as Object);
      if (code !== ERR_ENOENT || relativePath.length === 0) {
        throw new DocumentSaveException(
          'directory_create_failed',
          'Failed to create the target directory'
        );
      }
    }

    return await this.ensureDirectoryChain(rootDirPath, relativePath);
  }

  private async ensureDirectoryChain(
    rootDirPath: string,
    relativePath: Array<string>
  ): Promise<string> {
    if (rootDirPath.length === 0) {
      throw new DocumentSaveException(
        'directory_create_failed',
        'Failed to create the target directory'
      );
    }

    try {
      const rootStat: fs.Stat = await fs.stat(rootDirPath);
      if (!rootStat.isDirectory()) {
        throw new DocumentSaveException(
          'directory_create_failed',
          'Failed to create the target directory'
        );
      }
    } catch (err) {
      if (err instanceof DocumentSaveException || isPermissionError(err as Object)) {
        throw err as Error;
      }
      throw new DocumentSaveException(
        'directory_create_failed',
        'Failed to create the target directory'
      );
    }

    let currentPath: string = rootDirPath;
    for (let i: number = 0; i < relativePath.length; i++) {
      currentPath = joinPath(currentPath, relativePath[i]);
      let needsCreate: boolean = false;
      try {
        const segmentStat: fs.Stat = await fs.stat(currentPath);
        if (!segmentStat.isDirectory()) {
          throw new DocumentSaveException(
            'directory_create_failed',
            'Failed to create the target directory'
          );
        }
      } catch (statErr) {
        if (statErr instanceof DocumentSaveException || isPermissionError(statErr as Object)) {
          throw statErr as Error;
        }
        const statCode: number | null = getErrorCode(statErr as Object);
        if (statCode === ERR_ENOENT) {
          needsCreate = true;
        } else {
          throw new DocumentSaveException(
            'directory_create_failed',
            'Failed to create the target directory'
          );
        }
      }

      if (needsCreate) {
        try {
          await fs.mkdir(currentPath);
        } catch (mkdirErr) {
          if (isPermissionError(mkdirErr as Object)) {
            throw mkdirErr as Error;
          }
          const mkdirCode: number | null = getErrorCode(mkdirErr as Object);
          if (mkdirCode === ERR_EEXIST) {
            try {
              const existingStat: fs.Stat = await fs.stat(currentPath);
              if (!existingStat.isDirectory()) {
                throw new DocumentSaveException(
                  'directory_create_failed',
                  'Failed to create the target directory'
                );
              }
            } catch (recheckErr) {
              if (recheckErr instanceof DocumentSaveException || isPermissionError(recheckErr as Object)) {
                throw recheckErr as Error;
              }
              throw new DocumentSaveException(
                'directory_create_failed',
                'Failed to create the target directory'
              );
            }
          } else {
            throw new DocumentSaveException(
              'directory_create_failed',
              'Failed to create the target directory'
            );
          }
        }
      }
    }

    return currentPath;
  }

  private async reserveUniqueFile(dirPath: string, leafName: string): Promise<ReservedFile> {
    for (let index: number = 0; index <= MAX_COLLISION_ATTEMPTS; index++) {
      const candidateName: string = formatCollisionCandidate(leafName, index);
      const candidatePath: string = joinPath(dirPath, candidateName);
      let exists: boolean = false;
      try {
        exists = await fs.access(candidatePath);
      } catch (accessErr) {
        if (isPermissionError(accessErr as Object)) {
          throw accessErr as Error;
        }
        const accessCode: number | null = getErrorCode(accessErr as Object);
        if (accessCode !== ERR_ENOENT) {
          throw accessErr as Error;
        }
        exists = false;
      }

      if (exists) {
        continue;
      }

      const file: fs.File = await fs.open(
        candidatePath,
        fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE
      );
      return { file: file, path: candidatePath };
    }

    throw new DocumentSaveException('save_file_failed', 'Failed to create the target file');
  }

  private async withDirectoryLock<T>(
    lockKey: string,
    action: () => Promise<T>
  ): Promise<T> {
    const previous: Promise<void> = this.directoryLocks.get(lockKey) ?? Promise.resolve();
    let releaseLock: () => void = (): void => {};
    const current: Promise<void> = new Promise<void>((resolve: () => void) => {
      releaseLock = resolve;
    });
    const chained: Promise<void> = previous.then(() => current);
    this.directoryLocks.set(lockKey, chained);

    try {
      await previous;
      return await action();
    } finally {
      releaseLock();
      if (this.directoryLocks.get(lockKey) === chained) {
        this.directoryLocks.delete(lockKey);
      }
    }
  }

  private getAbilityContext(): common.UIAbilityContext | null {
    if (this.abilityBinding === null) {
      return null;
    }
    const ability = this.abilityBinding.getAbility();
    if (ability === null || ability === undefined) {
      return null;
    }
    return ability.context ?? null;
  }

  private parseStringArgument(call: MethodCall, key: string): string | null {
    if (!call.hasArgument(key)) {
      return null;
    }
    const value: Any = call.argument(key);
    if (typeof value === 'string') {
      return value;
    }
    return null;
  }

  private parseBooleanArgument(call: MethodCall, key: string, defaultValue: boolean): boolean {
    if (!call.hasArgument(key)) {
      return defaultValue;
    }
    const value: Any = call.argument(key);
    if (typeof value === 'boolean') {
      return value;
    }
    return defaultValue;
  }

  private parseStringArrayArgument(call: MethodCall, key: string): Array<string> | null {
    if (!call.hasArgument(key)) {
      return null;
    }
    const value: Any = call.argument(key);
    if (!Array.isArray(value)) {
      return null;
    }
    const rawArray: Array<Object> = value as Array<Object>;
    const result: Array<string> = [];
    for (let i: number = 0; i < rawArray.length; i++) {
      if (typeof rawArray[i] === 'string') {
        result.push(rawArray[i] as string);
      }
    }
    return result;
  }

  private parseUint8ArrayArgument(call: MethodCall, key: string): Uint8Array | null {
    if (!call.hasArgument(key)) {
      return null;
    }
    const value: Any = call.argument(key);
    if (value instanceof Uint8Array) {
      return value;
    }
    if (value instanceof ArrayBuffer) {
      return new Uint8Array(value);
    }
    return null;
  }
}
