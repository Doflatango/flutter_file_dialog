// Copyright (c) 2026 KineApps. All rights reserved.
//
// This source code is licensed under the BSD-style license found in the
// LICENSE file in the root directory of this source tree.

import uniformTypeDescriptor from '@ohos.data.uniformTypeDescriptor';
import fileUri from '@ohos.file.fileuri';

export type MimeToExtensionsResolver = (mimeType: string) => Array<string>;

const MAX_FILE_SUFFIX_FILTER_LENGTH: number = 100;

const STATIC_MIME_TO_EXTENSIONS: Map<string, Array<string>> = new Map<string, Array<string>>([
  ['image/*', [
    '.jpg', '.jpeg', '.png', '.gif', '.bmp', '.webp',
    '.heic', '.heif', '.svg', '.ico', '.tif', '.tiff', '.avif'
  ]],
  ['video/*', [
    '.mp4', '.mov', '.mkv', '.avi', '.wmv', '.flv',
    '.webm', '.m4v', '.3gp', '.ts', '.mpeg', '.mpg'
  ]],
  ['audio/*', [
    '.mp3', '.wav', '.aac', '.flac', '.ogg', '.m4a',
    '.wma', '.opus', '.amr', '.mid', '.midi'
  ]],
  ['text/*', [
    '.txt', '.csv', '.html', '.htm', '.css', '.js',
    '.json', '.xml', '.md', '.log', '.yaml', '.yml', '.ini', '.conf'
  ]],
  ['application/pdf', ['.pdf']],
  ['text/plain', ['.txt']],
  ['text/csv', ['.csv']],
  ['text/html', ['.html', '.htm']],
  ['text/css', ['.css']],
  ['text/javascript', ['.js']],
  ['application/javascript', ['.js']],
  ['text/markdown', ['.md', '.markdown']],
  ['text/xml', ['.xml']],
  ['application/xml', ['.xml']],
  ['application/json', ['.json']],
  ['application/zip', ['.zip']],
  ['application/x-zip-compressed', ['.zip']],
  ['application/x-rar-compressed', ['.rar']],
  ['application/vnd.rar', ['.rar']],
  ['application/x-7z-compressed', ['.7z']],
  ['application/x-tar', ['.tar']],
  ['application/gzip', ['.gz']],
  ['application/msword', ['.doc']],
  ['application/vnd.openxmlformats-officedocument.wordprocessingml.document', ['.docx']],
  ['application/vnd.ms-excel', ['.xls']],
  ['application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', ['.xlsx']],
  ['application/vnd.ms-powerpoint', ['.ppt']],
  ['application/vnd.openxmlformats-officedocument.presentationml.presentation', ['.pptx']],
  ['application/rtf', ['.rtf']],
  ['application/epub+zip', ['.epub']],
  ['image/jpeg', ['.jpg', '.jpeg']],
  ['image/png', ['.png']],
  ['image/gif', ['.gif']],
  ['image/webp', ['.webp']],
  ['image/bmp', ['.bmp']],
  ['image/svg+xml', ['.svg']],
  ['image/heic', ['.heic']],
  ['image/heif', ['.heif']],
  ['image/tiff', ['.tif', '.tiff']],
  ['image/x-icon', ['.ico']],
  ['image/vnd.microsoft.icon', ['.ico']],
  ['image/avif', ['.avif']],
  ['audio/mpeg', ['.mp3']],
  ['audio/wav', ['.wav']],
  ['audio/x-wav', ['.wav']],
  ['audio/aac', ['.aac']],
  ['audio/ogg', ['.ogg']],
  ['audio/flac', ['.flac']],
  ['audio/mp4', ['.m4a']],
  ['audio/opus', ['.opus']],
  ['video/mp4', ['.mp4']],
  ['video/quicktime', ['.mov']],
  ['video/x-msvideo', ['.avi']],
  ['video/x-matroska', ['.mkv']],
  ['video/webm', ['.webm']],
  ['video/3gpp', ['.3gp']]
]);

/**
 * Splits a relative file path into its segments, rejecting empty strings,
 * absolute paths, empty segments, and '.' / '..' segments so a save can never
 * escape the picked directory. Mirrors Android's FlutterFileDialogPlugin.parseRelativePath.
 */
export function parseRelativePath(path: string): Array<string> | null {
  const segments: Array<string> = path.split('/');
  for (let i: number = 0; i < segments.length; i++) {
    const segment: string = segments[i];
    if (segment.length === 0 || segment === '.' || segment === '..') {
      return null;
    }
  }
  return segments;
}

/**
 * Replaces characters disallowed in file names with '_'.
 * Mirrors Android's FileDialog.cleanupFileName.
 */
export function cleanupFileName(fileName: string | null): string | null {
  if (fileName === null) {
    return null;
  }
  return fileName.replace(/[\\/:*?"<>|\[\]]/g, '_');
}

/**
 * Returns the substring after the last '.', or '' if there is no '.'.
 * Mirrors Android's fileName?.substringAfterLast('.', "").
 */
export function getFileExtension(fileName: string | null): string | null {
  if (fileName === null) {
    return null;
  }
  const lastDot: number = fileName.lastIndexOf('.');
  if (lastDot < 0) {
    return '';
  }
  return fileName.substring(lastDot + 1);
}

/**
 * Case-insensitive validation of a file name against allowedExtensions.
 * Returns true when allowedExtensions is null or empty.
 */
export function validateFileExtension(
  fileName: string,
  allowedExtensions: Array<string> | null
): boolean {
  if (allowedExtensions === null || allowedExtensions.length === 0) {
    return true;
  }
  const fileExtension: string | null = getFileExtension(fileName);
  if (fileExtension === null) {
    return false;
  }
  const normalizedFileExt: string = fileExtension.toLowerCase();
  for (let i: number = 0; i < allowedExtensions.length; i++) {
    let allowed: string = allowedExtensions[i].trim().toLowerCase();
    if (allowed === '*' || allowed === '.*' || allowed === '*.*') {
      return true;
    }
    if (allowed.startsWith('.')) {
      allowed = allowed.substring(1);
    }
    if (normalizedFileExt === allowed) {
      return true;
    }
  }
  return false;
}

/**
 * Normalizes a file extension into a leading-dot lowercase suffix (e.g. '.pdf').
 * Returns null if the input is empty or a wildcard.
 */
function normalizeSuffix(raw: string): string | null {
  const trimmed: string = raw.trim().toLowerCase();
  if (trimmed.length === 0 || trimmed === '*' || trimmed === '.*' || trimmed === '*.*') {
    return null;
  }
  const withoutLeadingDots: string = trimmed.replace(/^\.+/, '');
  if (withoutLeadingDots.length === 0 || withoutLeadingDots === '*') {
    return null;
  }
  return `.${withoutLeadingDots}`;
}

/**
 * Looks up file suffixes for a MIME type using OpenHarmony UTD (API 11-12)
 * combined with a static fallback table.
 */
export function lookupExtensionsByMimeType(mimeType: string): Array<string> {
  const normalized: string = mimeType.trim().toLowerCase();
  if (normalized.length === 0) {
    return [];
  }

  const suffixes: Array<string> = [];
  const seen: Set<string> = new Set<string>();

  const addSuffix = (candidate: string): void => {
    const clean: string | null = normalizeSuffix(candidate);
    if (clean !== null && !seen.has(clean)) {
      seen.add(clean);
      suffixes.push(clean);
    }
  };

  // Query UTD (API 11-12) for concrete MIME types.
  if (!normalized.endsWith('/*') && normalized !== '*/*' && normalized !== '*') {
    try {
      const typeId: string = uniformTypeDescriptor.getUniformDataTypeByMIMEType(normalized);
      if (typeId !== null && typeId !== undefined && typeId.length > 0) {
        const descriptor = uniformTypeDescriptor.getTypeDescriptor(typeId);
        if (descriptor !== null && descriptor !== undefined && descriptor.filenameExtensions !== undefined) {
          const exts: Array<string> = descriptor.filenameExtensions;
          for (let i: number = 0; i < exts.length; i++) {
            addSuffix(exts[i]);
          }
        }
      }
    } catch (_err) {
      // Fall back to static table if UTD is unavailable or throws.
    }
  }

  const staticExts: Array<string> | undefined = STATIC_MIME_TO_EXTENSIONS.get(normalized);
  if (staticExts !== undefined) {
    for (let i: number = 0; i < staticExts.length; i++) {
      addSuffix(staticExts[i]);
    }
  }

  return suffixes;
}

/**
 * Converts Dart's fileExtensionsFilter and mimeTypesFilter into HarmonyOS
 * DocumentSelectOptions.fileSuffixFilters.
 *
 * Returns null (omit filter) when no filters are given, when mimeTypesFilter
 * includes a wildcard ('* / *') or an unmapped MIME type (and no concrete
 * fileExtensionsFilter is provided), or when the resolved list is empty.
 */
export function resolveFileSuffixFilters(
  fileExtensionsFilter: Array<string> | null,
  mimeTypesFilter: Array<string> | null,
  mimeResolver: MimeToExtensionsResolver = lookupExtensionsByMimeType
): Array<string> | null {
  let extSuffixes: Array<string> | null = null;
  if (fileExtensionsFilter !== null && fileExtensionsFilter.length > 0) {
    const collected: Array<string> = [];
    const seen: Set<string> = new Set<string>();
    let hasWildcard: boolean = false;
    for (let i: number = 0; i < fileExtensionsFilter.length; i++) {
      const trimmed: string = fileExtensionsFilter[i].trim().toLowerCase();
      if (trimmed === '*' || trimmed === '.*' || trimmed === '*.*') {
        hasWildcard = true;
        break;
      }
      const suffix: string | null = normalizeSuffix(trimmed);
      if (suffix !== null && !seen.has(suffix)) {
        seen.add(suffix);
        collected.push(suffix);
      }
    }
    if (!hasWildcard && collected.length > 0) {
      extSuffixes = collected;
    }
  }

  let mimeSuffixes: Array<string> | null = null;
  if (mimeTypesFilter !== null && mimeTypesFilter.length > 0) {
    const collected: Array<string> = [];
    const seen: Set<string> = new Set<string>();
    let omitMimeFilter: boolean = false;
    for (let i: number = 0; i < mimeTypesFilter.length; i++) {
      const mime: string = mimeTypesFilter[i].trim().toLowerCase();
      if (mime.length === 0) {
        continue;
      }
      if (mime === '*/*' || mime === '*') {
        omitMimeFilter = true;
        break;
      }
      const mapped: Array<string> = mimeResolver(mime);
      if (mapped.length === 0) {
        omitMimeFilter = true;
        break;
      }
      for (let j: number = 0; j < mapped.length; j++) {
        const suffix: string | null = normalizeSuffix(mapped[j]);
        if (suffix !== null && !seen.has(suffix)) {
          seen.add(suffix);
          collected.push(suffix);
        }
      }
    }
    if (!omitMimeFilter && collected.length > 0) {
      mimeSuffixes = collected;
    }
  }

  let combined: Array<string> | null = null;
  if (extSuffixes !== null && mimeSuffixes !== null) {
    const mimeSet: Set<string> = new Set<string>(mimeSuffixes);
    const intersection: Array<string> = [];
    for (let i: number = 0; i < extSuffixes.length; i++) {
      if (mimeSet.has(extSuffixes[i])) {
        intersection.push(extSuffixes[i]);
      }
    }
    // Prefer the intersection so the picker matches both filters; if disjoint
    // (e.g. custom extension paired with text/plain), keep extSuffixes because
    // fileExtensionsFilter is strictly enforced after picking.
    combined = intersection.length > 0 ? intersection : extSuffixes;
  } else if (extSuffixes !== null) {
    combined = extSuffixes;
  } else if (mimeSuffixes !== null) {
    combined = mimeSuffixes;
  }

  if (combined === null || combined.length === 0) {
    return null;
  }

  let joined: string = '';
  for (let i: number = 0; i < combined.length; i++) {
    const candidate: string = joined.length === 0 ? combined[i] : `${joined},${combined[i]}`;
    if (candidate.length > MAX_FILE_SUFFIX_FILTER_LENGTH) {
      break;
    }
    joined = candidate;
  }
  if (joined.length === 0) {
    return null;
  }
  return [joined];
}

/**
 * Generates collision-avoidance file names:
 * - index == 0 -> leafName
 * - 'report.pdf', 1 -> 'report (1).pdf'
 * - 'README', 1 -> 'README (1)'
 * - '.env', 1 -> '.env (1)'
 */
export function formatCollisionCandidate(leafName: string, index: number): string {
  if (index <= 0) {
    return leafName;
  }
  const lastDot: number = leafName.lastIndexOf('.');
  if (lastDot > 0 && lastDot < leafName.length - 1) {
    const stem: string = leafName.substring(0, lastDot);
    const ext: string = leafName.substring(lastDot);
    return `${stem} (${index})${ext}`;
  }
  return `${leafName} (${index})`;
}

/**
 * Strips trailing '/' characters from a directory path (preserving '/' itself)
 * so lock keys and joined paths stay consistent.
 */
export function normalizeDirectoryPath(dirPath: string): string {
  let normalized: string = dirPath;
  while (normalized.length > 1 && normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

/**
 * Joins a directory path and a child segment without duplicating '/'.
 */
export function joinPath(basePath: string, child: string): string {
  if (basePath.endsWith('/')) {
    return `${basePath}${child}`;
  }
  return `${basePath}/${child}`;
}

/**
 * Extracts a decoded display file name from a URI or file path.
 */
export function extractDisplayNameFromUri(uri: string): string | null {
  if (uri.length === 0) {
    return null;
  }
  try {
    const parsed: fileUri.FileUri = new fileUri.FileUri(uri);
    const name: string = parsed.name;
    if (name !== null && name !== undefined && name.length > 0) {
      return name;
    }
  } catch (_err) {
    // Fall back to string-based extraction below.
  }

  let cleaned: string = uri;
  const queryIndex: number = cleaned.indexOf('?');
  if (queryIndex >= 0) {
    cleaned = cleaned.substring(0, queryIndex);
  }
  const hashIndex: number = cleaned.indexOf('#');
  if (hashIndex >= 0) {
    cleaned = cleaned.substring(0, hashIndex);
  }
  while (cleaned.length > 1 && cleaned.endsWith('/')) {
    cleaned = cleaned.substring(0, cleaned.length - 1);
  }
  const slashIndex: number = cleaned.lastIndexOf('/');
  const rawSegment: string = slashIndex >= 0 ? cleaned.substring(slashIndex + 1) : cleaned;
  if (rawSegment.length === 0) {
    return null;
  }
  try {
    return decodeURIComponent(rawSegment);
  } catch (_err) {
    return rawSegment;
  }
}

/**
 * Converts a file URI (or plain filesystem path) into a decoded filesystem path.
 */
export function resolveUriToPath(uriOrPath: string): string {
  if (uriOrPath.length === 0) {
    return uriOrPath;
  }
  if (uriOrPath.startsWith('/')) {
    return uriOrPath;
  }
  try {
    const parsed: fileUri.FileUri = new fileUri.FileUri(uriOrPath);
    if (parsed.path !== null && parsed.path !== undefined && parsed.path.length > 0) {
      return parsed.path;
    }
  } catch (_err) {
    // Fall back to original string.
  }
  return uriOrPath;
}
