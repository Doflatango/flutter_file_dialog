// Copyright (c) 2026 KineApps. All rights reserved.
//
// This source code is licensed under the BSD-style license found in the
// LICENSE file in the root directory of this source tree.

import { BusinessError } from '@ohos.base';
import fs from '@ohos.file.fs';
import { Log, MethodResult } from '@ohos/flutter_ohos';
import { SingleCompletionResult } from './SingleCompletionResult';

const LOG_TAG: string = 'DocumentSaver';
const COPY_BUFFER_SIZE: number = 64 * 1024;

// OpenHarmony / HarmonyOS error codes
export const ERR_PERMISSION_DENIED_SYS: number = 201;
export const ERR_CAPABILITY_NOT_SUPPORTED: number = 801;
export const ERR_EPERM: number = 13900001;
export const ERR_ENOENT: number = 13900002;
export const ERR_EACCES: number = 13900012;
export const ERR_EEXIST: number = 13900015;
export const ERR_ENOTDIR: number = 13900018;
export const ERR_EINVAL: number = 13900020;
export const ERR_ESPIPE: number = 13900026;

/**
 * Exception carrying a specific platform error code to return to Flutter.
 */
export class DocumentSaveException extends Error {
  public readonly errorCode: string;

  constructor(errorCode: string, message: string) {
    super(message);
    this.name = 'DocumentSaveException';
    this.errorCode = errorCode;
  }
}

export function getErrorCode(err: Object | null | undefined): number | null {
  if (err === null || err === undefined) {
    return null;
  }
  const bizErr: BusinessError = err as BusinessError;
  if (typeof bizErr.code === 'number') {
    return bizErr.code;
  }
  return null;
}

export function getErrorMessage(err: Object | null | undefined): string {
  if (err === null || err === undefined) {
    return 'Unknown error';
  }
  if (err instanceof Error) {
    return err.message.length > 0 ? err.message : err.name;
  }
  const bizErr: BusinessError = err as BusinessError;
  if (typeof bizErr.message === 'string' && bizErr.message.length > 0) {
    return bizErr.message;
  }
  const code: number | null = getErrorCode(err);
  if (code !== null) {
    return `BusinessError ${code}`;
  }
  const str: string = String(err);
  return str !== '[object Object]' ? str : 'Unknown error';
}

/**
 * Formats an error (including HarmonyOS BusinessError plain objects) into a
 * readable diagnostic string suitable for PlatformException.details.
 */
export function formatErrorDetails(err: Object | null | undefined): string {
  if (err === null || err === undefined) {
    return 'Unknown error';
  }
  const code: number | null = getErrorCode(err);
  const message: string = getErrorMessage(err);
  if (code !== null) {
    if (message === `BusinessError ${code}`) {
      return message;
    }
    return `BusinessError ${code}: ${message}`;
  }
  if (err instanceof Error) {
    return err.message.length > 0 ? `${err.name}: ${err.message}` : err.name;
  }
  return message;
}

/**
 * Returns true if the error represents a permission/access denial that should
 * be surfaced as Flutter's 'security_exception'.
 */
export function isPermissionError(err: Object | null | undefined): boolean {
  const code: number | null = getErrorCode(err);
  return code === ERR_PERMISSION_DENIED_SYS ||
    code === ERR_EPERM ||
    code === ERR_EACCES;
}

export async function closeQuietly(fd: number): Promise<void> {
  try {
    await fs.close(fd);
  } catch (err) {
    Log.w(LOG_TAG, `Failed to close fd ${fd}: ${getErrorMessage(err as Object)}`);
  }
}

/**
 * Opens a DocumentViewPicker-returned destination URI for writing.
 *
 * Uses READ_WRITE | TRUNC (avoiding CREATE on picker-precreated files, which
 * can trigger EPERM 13900001). Falls back to READ_WRITE + fs.truncate(fd, 0)
 * when TRUNC is rejected with 13900001 or 13900020.
 */
export async function openWritableUri(destinationUri: string): Promise<fs.File> {
  try {
    return await fs.open(destinationUri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
  } catch (err) {
    const code: number | null = getErrorCode(err as Object);
    if (code !== ERR_EPERM && code !== ERR_EINVAL) {
      throw err as Error;
    }
    Log.d(
      LOG_TAG,
      `Opening destination with READ_WRITE | TRUNC failed (code=${code}); retrying with READ_WRITE + truncate(0)`
    );
    const file: fs.File = await fs.open(destinationUri, fs.OpenMode.READ_WRITE);
    try {
      await fs.truncate(file.fd, 0);
    } catch (truncErr) {
      const truncCode: number | null = getErrorCode(truncErr as Object);
      if (truncCode === ERR_ESPIPE || truncCode === ERR_EINVAL) {
        Log.d(LOG_TAG, `Destination fd does not support truncate (code=${truncCode}), continuing`);
      } else {
        await closeQuietly(file.fd);
        throw truncErr as Error;
      }
    }
    return file;
  }
}

/**
 * Writes the full contents of a Uint8Array to an open file descriptor,
 * respecting byteOffset/byteLength and handling partial writes.
 */
export async function writeBytesToFd(fd: number, data: Uint8Array): Promise<void> {
  const totalLength: number = data.byteLength;
  if (totalLength === 0) {
    await fsyncBestEffort(fd);
    return;
  }

  let fullBuffer: ArrayBuffer;
  if (data.buffer instanceof ArrayBuffer) {
    fullBuffer = data.byteOffset === 0 && data.byteLength === data.buffer.byteLength
      ? data.buffer
      : data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
  } else {
    fullBuffer = new ArrayBuffer(totalLength);
    new Uint8Array(fullBuffer).set(data);
  }

  let written: number = 0;
  while (written < totalLength) {
    const remaining: ArrayBuffer =
      written === 0 ? fullBuffer : fullBuffer.slice(written);
    const bytesWritten: number = await fs.write(fd, remaining, {
      length: remaining.byteLength
    });
    if (bytesWritten <= 0) {
      throw new Error('Short write: 0 bytes written to destination file');
    }
    written += bytesWritten;
  }

  await fsyncBestEffort(fd);
}

/**
 * Streams a source file (path or URI) into destFd in 64 KiB chunks.
 */
export async function copyFileToFd(sourceFilePath: string, destFd: number): Promise<number> {
  const srcFile: fs.File = await fs.open(sourceFilePath, fs.OpenMode.READ_ONLY);
  let totalCopied: number = 0;
  try {
    const buffer: ArrayBuffer = new ArrayBuffer(COPY_BUFFER_SIZE);
    while (true) {
      const bytesRead: number = await fs.read(srcFile.fd, buffer);
      if (bytesRead <= 0) {
        break;
      }
      let chunkWritten: number = 0;
      while (chunkWritten < bytesRead) {
        const toWrite: number = bytesRead - chunkWritten;
        const writeBuffer: ArrayBuffer =
          chunkWritten === 0 ? buffer : buffer.slice(chunkWritten, bytesRead);
        const written: number = await fs.write(destFd, writeBuffer, {
          length: toWrite
        });
        if (written <= 0) {
          throw new Error('Short write while copying file');
        }
        chunkWritten += written;
      }
      totalCopied += bytesRead;
    }
    await fsyncBestEffort(destFd);
    return totalCopied;
  } finally {
    await closeQuietly(srcFile.fd);
  }
}

async function fsyncBestEffort(fd: number): Promise<void> {
  try {
    await fs.fsync(fd);
  } catch (err) {
    Log.d(LOG_TAG, `fsync skipped for fd ${fd}: ${getErrorMessage(err as Object)}`);
  }
}

/**
 * Runs an asynchronous save task and replies its returned path (or mapped error)
 * to result: DocumentSaveException -> e.errorCode, permission error ->
 * 'security_exception', other errors -> 'save_file_failed'.
 */
export function runSaveTask(
  result: MethodResult,
  task: () => Promise<string | null>
): void {
  const wrapped: SingleCompletionResult =
    result instanceof SingleCompletionResult ? result : new SingleCompletionResult(result);
  Log.d(LOG_TAG, 'Running save task asynchronously...');
  task()
    .then((savedPath: string | null) => {
      Log.d(LOG_TAG, `Save task succeeded: ${savedPath}`);
      wrapped.success(savedPath);
    })
    .catch((err: Object) => {
      if (err instanceof DocumentSaveException) {
        Log.e(LOG_TAG, `runSaveTask failed (${err.errorCode}): ${err.message}`);
        wrapped.error(err.errorCode, err.message, null);
      } else if (isPermissionError(err)) {
        const message: string = getErrorMessage(err);
        Log.e(LOG_TAG, `runSaveTask security_exception: ${message}`);
        wrapped.error('security_exception', message, formatErrorDetails(err));
      } else {
        const message: string = getErrorMessage(err);
        Log.e(LOG_TAG, `runSaveTask save_file_failed: ${message}`);
        wrapped.error('save_file_failed', message, formatErrorDetails(err));
      }
    });
}
