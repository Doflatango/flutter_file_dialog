// Copyright (c) 2026 KineApps. All rights reserved.
//
// This source code is licensed under the BSD-style license found in the
// LICENSE file in the root directory of this source tree.

import common from '@ohos.app.ability.common';
import deviceInfo from '@ohos.deviceInfo';
import fs from '@ohos.file.fs';
import picker from '@ohos.file.picker';
import util from '@ohos.util';
import { Log, MethodResult } from '@ohos/flutter_ohos';
import {
  closeQuietly,
  copyFileToFd,
  ERR_CAPABILITY_NOT_SUPPORTED,
  ERR_ENOENT,
  formatErrorDetails,
  getErrorCode,
  getErrorMessage,
  openWritableUri,
  runSaveTask,
  writeBytesToFd
} from './DocumentSaver';
import {
  cleanupFileName,
  extractDisplayNameFromUri,
  getFileExtension,
  joinPath,
  resolveFileSuffixFilters,
  resolveUriToPath,
  validateFileExtension
} from './PathUtils';
import { SingleCompletionResult } from './SingleCompletionResult';

const LOG_TAG: string = 'FileDialog';
const FOLDER_SELECTION_SYSCAP: string = 'SystemCapability.FileManagement.UserFileService.FolderSelection';
const FOLDER_SELECTION_MIN_API_FOR_MOBILE: number = 26;

// Common ability/picker launch failure codes in OpenHarmony
const ERR_ABILITY_NOT_EXIST: number = 16000001;
const ERR_NO_MATCHING_ABILITY: number = 16000019;

interface PendingLaunch {
  token: number;
  result: SingleCompletionResult;
}

export class FileDialog {
  private context: common.UIAbilityContext | null;
  private tokenCounter: number = 0;
  private pendingToken: number | null = null;
  private pendingResult: SingleCompletionResult | null = null;

  constructor(context: common.UIAbilityContext | null) {
    this.context = context;
  }

  public pickDirectory(result: MethodResult): void {
    const ctx: common.UIAbilityContext | null = this.context;
    if (ctx === null) {
      result.error('internal_error', 'No ability context is available', '');
      return;
    }

    Log.d(LOG_TAG, 'pickDirectory - IN');
    const pending: PendingLaunch | null = this.claimPendingDialog(result);
    if (pending === null) {
      this.finishWithAlreadyActiveError(result);
      return;
    }

    this.executePickDirectory(ctx, pending.token);
    Log.d(LOG_TAG, 'pickDirectory - OUT');
  }

  public pickFile(
    result: MethodResult,
    fileExtensionsFilter: Array<string> | null,
    mimeTypesFilter: Array<string> | null,
    copyFileToCacheDir: boolean
  ): void {
    Log.d(
      LOG_TAG,
      `pickFile - IN, copyFileToCacheDir=${copyFileToCacheDir}`
    );

    const ctx: common.UIAbilityContext | null = this.context;
    if (ctx === null) {
      result.error('internal_error', 'No ability context is available', '');
      return;
    }

    const pending: PendingLaunch | null = this.claimPendingDialog(result);
    if (pending === null) {
      this.finishWithAlreadyActiveError(result);
      return;
    }

    this.executePickFile(
      ctx,
      pending.token,
      fileExtensionsFilter,
      mimeTypesFilter,
      copyFileToCacheDir
    );
    Log.d(LOG_TAG, 'pickFile - OUT');
  }

  public saveFile(
    result: MethodResult,
    sourceFilePath: string | null,
    data: Uint8Array | null,
    fileName: string | null
  ): void {
    Log.d(
      LOG_TAG,
      `saveFile - IN, sourceFilePath=${sourceFilePath}, data=${data !== null ? data.byteLength : 'null'}, fileName=${fileName}`
    );

    const ctx: common.UIAbilityContext | null = this.context;
    if (ctx === null) {
      result.error('internal_error', 'No ability context is available', '');
      return;
    }

    if (sourceFilePath === null && (fileName === null || fileName.length === 0 || data === null)) {
      result.error('invalid_arguments', "Missing 'fileName' or 'data'", null);
      return;
    }

    const pending: PendingLaunch | null = this.claimPendingDialog(result);
    if (pending === null) {
      this.finishWithAlreadyActiveError(result);
      return;
    }

    this.executeSaveFile(ctx, pending.token, sourceFilePath, data, fileName);
    Log.d(LOG_TAG, 'saveFile - OUT');
  }

  /**
   * Completes any pending dialog result as cancelled (success(null)) and
   * invalidates its token so a late picker resolution is ignored.
   */
  public cancelPendingResult(): void {
    if (this.pendingResult === null) {
      return;
    }
    const resultToCancel: SingleCompletionResult = this.pendingResult;
    this.pendingToken = null;
    this.pendingResult = null;
    Log.w(LOG_TAG, 'Cancelling pending result');
    resultToCancel.success(null);
  }

  private canUseFolderSelection(): boolean {
    try {
      const hasCapability: boolean = canIUse(FOLDER_SELECTION_SYSCAP);
      if (!hasCapability) {
        return false;
      }
      return deviceInfo.deviceType === '2in1' ||
        deviceInfo.sdkApiVersion >= FOLDER_SELECTION_MIN_API_FOR_MOBILE;
    } catch (err) {
      Log.w(LOG_TAG, `FolderSelection capability check failed: ${getErrorMessage(err as Object)}`);
      return false;
    }
  }

  private async executePickDirectory(
    ctx: common.UIAbilityContext,
    token: number
  ): Promise<void> {
    const documentViewPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
    let useFolderMode: boolean = this.canUseFolderSelection();
    let uris: Array<string> = [];

    try {
      if (useFolderMode) {
        try {
          const selectOptions: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
          selectOptions.selectMode = picker.DocumentSelectMode.FOLDER;
          selectOptions.maxSelectNumber = 1;
          uris = await documentViewPicker.select(selectOptions);
        } catch (folderErr) {
          const code: number | null = getErrorCode(folderErr as Object);
          if (code === ERR_CAPABILITY_NOT_SUPPORTED) {
            Log.w(LOG_TAG, 'DocumentSelectMode.FOLDER returned 801; falling back to DOWNLOAD folder');
            useFolderMode = false;
            uris = await this.pickDirectoryInDownloadMode(documentViewPicker);
          } else {
            throw folderErr as Error;
          }
        }
      } else {
        uris = await this.pickDirectoryInDownloadMode(documentViewPicker);
      }
    } catch (err) {
      const activeResult: SingleCompletionResult | null = this.releasePendingDialog(token);
      if (activeResult === null) {
        return;
      }
      this.handlePickerFailure(activeResult, err as Object);
      return;
    }

    const activeResult: SingleCompletionResult | null = this.releasePendingDialog(token);
    if (activeResult === null) {
      return;
    }

    if (uris === null || uris === undefined || uris.length === 0 || uris[0].length === 0) {
      Log.d(LOG_TAG, 'pickDirectory cancelled');
      activeResult.success(null);
      return;
    }

    const pickedUri: string = uris[0];
    if (useFolderMode) {
      const isDir: boolean = await this.verifyIsDirectory(pickedUri);
      if (!isDir) {
        activeResult.error(
          'internal_error',
          'Picked item is not a directory',
          pickedUri
        );
        return;
      }
    }

    Log.d(LOG_TAG, `Picked directory: ${pickedUri}`);
    activeResult.success(pickedUri);
  }

  private async pickDirectoryInDownloadMode(
    documentViewPicker: picker.DocumentViewPicker
  ): Promise<Array<string>> {
    const saveOptions: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    saveOptions.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
    return await documentViewPicker.save(saveOptions);
  }

  private async verifyIsDirectory(uri: string): Promise<boolean> {
    const resolvedPath: string = resolveUriToPath(uri);
    if (resolvedPath.length === 0) {
      return false;
    }
    try {
      const stat: fs.Stat = await fs.stat(resolvedPath);
      return stat.isDirectory();
    } catch (err) {
      Log.w(
        LOG_TAG,
        `verifyIsDirectory failed for '${resolvedPath}': ${getErrorMessage(err as Object)}`
      );
      return false;
    }
  }

  private async executePickFile(
    ctx: common.UIAbilityContext,
    token: number,
    fileExtensionsFilter: Array<string> | null,
    mimeTypesFilter: Array<string> | null,
    copyFileToCacheDir: boolean
  ): Promise<void> {
    const documentViewPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
    const selectOptions: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    selectOptions.maxSelectNumber = 1;

    const suffixFilters: Array<string> | null =
      resolveFileSuffixFilters(fileExtensionsFilter, mimeTypesFilter);
    if (suffixFilters !== null && suffixFilters.length > 0) {
      selectOptions.fileSuffixFilters = suffixFilters;
    }

    let uris: Array<string> = [];
    try {
      uris = await documentViewPicker.select(selectOptions);
    } catch (err) {
      const activeResult: SingleCompletionResult | null = this.releasePendingDialog(token);
      if (activeResult === null) {
        return;
      }
      this.handlePickerFailure(activeResult, err as Object);
      return;
    }

    // Release active dialog slot immediately once picker returns so a slow
    // post-dialog cache copy never blocks subsequent dialogs.
    const activeResult: SingleCompletionResult | null = this.releasePendingDialog(token);
    if (activeResult === null) {
      return;
    }

    if (uris === null || uris === undefined || uris.length === 0 || uris[0].length === 0) {
      Log.d(LOG_TAG, 'pickFile cancelled');
      activeResult.success(null);
      return;
    }

    const selectedUri: string = uris[0];
    Log.d(LOG_TAG, `Picked file: ${selectedUri}`);
    const rawName: string | null = extractDisplayNameFromUri(selectedUri);
    const cleanedName: string | null = cleanupFileName(rawName);

    if (
      cleanedName === null ||
      cleanedName.length === 0 ||
      cleanedName === '.' ||
      cleanedName === '..' ||
      !validateFileExtension(cleanedName, fileExtensionsFilter)
    ) {
      activeResult.error(
        'invalid_file_extension',
        'Invalid file type was picked',
        getFileExtension(cleanedName)
      );
      return;
    }

    if (!copyFileToCacheDir) {
      activeResult.success(selectedUri);
      return;
    }

    await this.copyPickedFileToCacheDir(ctx, selectedUri, cleanedName, activeResult);
  }

  private async copyPickedFileToCacheDir(
    ctx: common.UIAbilityContext,
    sourceUri: string,
    cleanedFileName: string,
    result: SingleCompletionResult
  ): Promise<void> {
    const subDir: string = joinPath(ctx.cacheDir, `file_dialog-${util.generateRandomUUID(true)}`);
    const destPath: string = joinPath(subDir, cleanedFileName);
    let destFile: fs.File | null = null;
    let dirCreated: boolean = false;
    let succeeded: boolean = false;
    let copyError: Object | null = null;

    try {
      await fs.mkdir(subDir);
      dirCreated = true;
      destFile = await fs.open(
        destPath,
        fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC
      );
      const copiedBytes: number = await copyFileToFd(sourceUri, destFile.fd);
      succeeded = true;
      Log.d(LOG_TAG, `Copied picked file to '${destPath}', bytes=${copiedBytes}`);
    } catch (err) {
      copyError = err as Object;
    } finally {
      if (destFile !== null) {
        await closeQuietly(destFile.fd);
      }
      if (!succeeded && dirCreated) {
        try {
          await fs.unlink(destPath);
        } catch (_unlinkErr) {
          // Ignore cleanup errors for non-existent partial file.
        }
        try {
          await fs.rmdir(subDir);
        } catch (_rmdirErr) {
          // Ignore cleanup errors for temp subdirectory.
        }
      }
    }

    // Reply only after destFile.fd is closed (and any partial file cleaned up)
    // so callers can safely read, move, or delete destPath immediately.
    if (succeeded) {
      result.success(destPath);
    } else {
      const message: string = getErrorMessage(copyError);
      Log.e(LOG_TAG, `copyPickedFileToCacheDir failed: ${message}`);
      result.error('file_copy_failed', message, formatErrorDetails(copyError));
    }
  }

  private async executeSaveFile(
    ctx: common.UIAbilityContext,
    token: number,
    sourceFilePath: string | null,
    data: Uint8Array | null,
    fileName: string | null
  ): Promise<void> {
    if (sourceFilePath !== null) {
      const exists: boolean = await this.checkSourceFileExists(sourceFilePath);
      if (this.pendingToken !== token) {
        return;
      }
      if (!exists) {
        const activeResult: SingleCompletionResult | null = this.releasePendingDialog(token);
        if (activeResult !== null) {
          activeResult.error('file_not_found', 'Source file is missing', sourceFilePath);
        }
        return;
      }
    }

    let rawSuggestedName: string | null = null;
    if (fileName !== null && fileName.length > 0) {
      rawSuggestedName = fileName;
    } else if (sourceFilePath !== null) {
      rawSuggestedName = extractDisplayNameFromUri(sourceFilePath);
    }
    const cleanedSuggestedName: string | null = cleanupFileName(rawSuggestedName);
    const suggestedName: string =
      cleanedSuggestedName !== null &&
      cleanedSuggestedName.length > 0 &&
      cleanedSuggestedName !== '.' &&
      cleanedSuggestedName !== '..'
        ? cleanedSuggestedName
        : 'untitled';

    const documentViewPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
    const saveOptions: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    saveOptions.newFileNames = [suggestedName];

    let uris: Array<string> = [];
    try {
      uris = await documentViewPicker.save(saveOptions);
    } catch (err) {
      const activeResult: SingleCompletionResult | null = this.releasePendingDialog(token);
      if (activeResult === null) {
        return;
      }
      this.handlePickerFailure(activeResult, err as Object);
      return;
    }

    // Release active dialog slot immediately once picker returns.
    const activeResult: SingleCompletionResult | null = this.releasePendingDialog(token);
    if (activeResult === null) {
      return;
    }

    if (uris === null || uris === undefined || uris.length === 0 || uris[0].length === 0) {
      Log.d(LOG_TAG, 'saveFile cancelled');
      activeResult.success(null);
      return;
    }

    const destinationUri: string = uris[0];
    runSaveTask(activeResult, async (): Promise<string | null> => {
      const destFile: fs.File = await openWritableUri(destinationUri);
      try {
        if (sourceFilePath !== null) {
          await copyFileToFd(sourceFilePath, destFile.fd);
        } else if (data !== null) {
          await writeBytesToFd(destFile.fd, data);
        }
      } finally {
        await closeQuietly(destFile.fd);
      }
      return resolveUriToPath(destinationUri);
    });
  }

  private async checkSourceFileExists(sourceFilePath: string): Promise<boolean> {
    if (sourceFilePath.length === 0) {
      return false;
    }
    // fs.access only supports sandbox paths; for file:// URIs (e.g. returned by
    // pickFile(copyFileToCacheDir: false)), probe via fs.open(READ_ONLY).
    if (sourceFilePath.startsWith('file://')) {
      let file: fs.File | null = null;
      try {
        file = await fs.open(sourceFilePath, fs.OpenMode.READ_ONLY);
        return true;
      } catch (openErr) {
        const code: number | null = getErrorCode(openErr as Object);
        if (code !== ERR_ENOENT) {
          Log.w(
            LOG_TAG,
            `fs.open('${sourceFilePath}') existence check failed: ${getErrorMessage(openErr as Object)}`
          );
        }
        return false;
      } finally {
        if (file !== null) {
          await closeQuietly(file.fd);
        }
      }
    }
    try {
      return await fs.access(sourceFilePath);
    } catch (accessErr) {
      const code: number | null = getErrorCode(accessErr as Object);
      if (code !== ERR_ENOENT) {
        Log.w(LOG_TAG, `fs.access('${sourceFilePath}') failed: ${getErrorMessage(accessErr as Object)}`);
      }
      return false;
    }
  }

  private handlePickerFailure(result: SingleCompletionResult, err: Object): void {
    const code: number | null = getErrorCode(err);
    const message: string = getErrorMessage(err);
    const lowerMessage: string = message.toLowerCase();

    if (lowerMessage.includes('cancel')) {
      Log.d(LOG_TAG, `Picker cancelled via rejection: ${message}`);
      result.success(null);
      return;
    }

    if (
      code === ERR_CAPABILITY_NOT_SUPPORTED ||
      code === ERR_ABILITY_NOT_EXIST ||
      code === ERR_NO_MATCHING_ABILITY
    ) {
      Log.e(LOG_TAG, `No picker ability available (code=${code}): ${message}`);
      result.error(
        'activity_not_found',
        'No activity found to handle the file dialog request',
        formatErrorDetails(err)
      );
      return;
    }

    Log.e(LOG_TAG, `Picker failed (code=${code}): ${message}`);
    result.error('internal_error', message, formatErrorDetails(err));
  }

  private claimPendingDialog(result: MethodResult): PendingLaunch | null {
    if (this.pendingResult !== null) {
      return null;
    }
    this.tokenCounter += 1;
    const token: number = this.tokenCounter;
    const wrapped: SingleCompletionResult = new SingleCompletionResult(result);
    this.pendingToken = token;
    this.pendingResult = wrapped;
    return { token: token, result: wrapped };
  }

  private releasePendingDialog(token: number): SingleCompletionResult | null {
    if (this.pendingToken !== token || this.pendingResult === null) {
      return null;
    }
    const result: SingleCompletionResult = this.pendingResult;
    this.pendingToken = null;
    this.pendingResult = null;
    return result;
  }

  private finishWithAlreadyActiveError(result: MethodResult): void {
    Log.w(LOG_TAG, 'File dialog is already active');
    result.error('already_active', 'File dialog is already active', null);
  }
}
