// Copyright (c) 2026 KineApps. All rights reserved.
//
// This source code is licensed under the BSD-style license found in the
// LICENSE file in the root directory of this source tree.

import { Any, Log, MethodResult } from '@ohos/flutter_ohos';

const LOG_TAG: string = 'SingleCompletionResult';

/**
 * A MethodResult wrapper that guarantees the wrapped result is completed at
 * most once. Subsequent completion attempts are logged and ignored.
 *
 * Also normalizes null/undefined errorMessage values to an empty string for
 * compatibility with OpenHarmony's MethodResult.error signature.
 */
export class SingleCompletionResult implements MethodResult {
  private readonly inner: MethodResult;
  private submitted: boolean = false;

  constructor(inner: MethodResult) {
    this.inner = inner;
  }

  public isSubmitted(): boolean {
    return this.submitted;
  }

  public success = (result: Any): void => {
    if (this.submitted) {
      Log.w(LOG_TAG, 'Result already submitted, ignoring success()');
      return;
    }
    this.submitted = true;
    try {
      this.inner.success(result === undefined ? null : result);
    } catch (err) {
      Log.w(LOG_TAG, `Inner result rejected success(): ${String(err)}`);
    }
  };

  public error = (
    errorCode: string,
    errorMessage: string | null | undefined,
    errorDetails: Any
  ): void => {
    if (this.submitted) {
      Log.w(LOG_TAG, `Result already submitted, ignoring error(${errorCode})`);
      return;
    }
    this.submitted = true;
    const normalizedMessage: string =
      errorMessage !== null && errorMessage !== undefined ? errorMessage : '';
    try {
      this.inner.error(
        errorCode,
        normalizedMessage,
        errorDetails === undefined ? null : errorDetails
      );
    } catch (err) {
      Log.w(LOG_TAG, `Inner result rejected error(${errorCode}): ${String(err)}`);
    }
  };

  public notImplemented = (): void => {
    if (this.submitted) {
      Log.w(LOG_TAG, 'Result already submitted, ignoring notImplemented()');
      return;
    }
    this.submitted = true;
    try {
      this.inner.notImplemented();
    } catch (err) {
      Log.w(LOG_TAG, `Inner result rejected notImplemented(): ${String(err)}`);
    }
  };
}
