import "dart:io";

import "package:flutter/widgets.dart";
import "package:photos/core/cache/lru_map.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/metadata/exif.dart";

/// Offline fork: the full image of a file, decoded before the viewer page
/// needs it (the neighbours of the open page, and the file in the centre of
/// the filmstrip).
///
/// The provider is equal to the one that `ZoomableImage` makes with
/// `Image.file(file)`, so the viewer page finds the decoded image in the
/// image cache of the framework.

/// Decoded images that the framework keeps: three 12 MP images are 144 MB,
/// and the default limit is 100 MB.
const int kFullImageCacheBytes = 320 << 20;

/// An image with more pixels is not decoded ahead (100 MB decoded).
const int _maxPreloadPixels = 25000000;

/// EXIF orientations with a mirror step. The engine turns a HEIC upright on
/// Android but a mirror step is not verified, so these files keep the
/// conversion in `ZoomableImage`.
bool heicNeedsConversion(int orientation) =>
    orientation == 2 ||
    orientation == 4 ||
    orientation == 5 ||
    orientation == 7;

Future<int> heicExifOrientation(File file) async {
  try {
    final exif = await readExifAsync(file);
    return exif['Image Orientation']?.values.firstAsInt() ?? 1;
  } catch (_) {
    return 1;
  }
}

final LRUMap<String, Future<ImageProvider?>> _providers = LRUMap(60);

/// The provider of the full image when the engine can show the file with no
/// conversion; null for a video, a file in the device trash, a very large
/// image, a missing file and a mirrored HEIC.
Future<ImageProvider?> directFullImageProvider(EnteFile file) {
  final key = file.tag;
  final known = _providers.get(key);
  if (known != null) return known;
  final result = _resolve(file);
  _providers.put(key, result);
  // A failed lookup must not stay in the map.
  result.then((provider) {
    if (provider == null) _providers.remove(key);
  }).ignore();
  return result;
}

Future<ImageProvider?> _resolve(EnteFile file) async {
  try {
    if (file.fileType != FileType.image || file.isDeviceTrash) return null;
    if (file.width * file.height > _maxPreloadPixels) return null;
    final diskFile = await getFile(file);
    if (diskFile == null || !await diskFile.exists()) return null;
    final name = file.displayName.toLowerCase();
    if (Platform.isAndroid &&
        (name.endsWith(".heic") || name.endsWith(".heif")) &&
        heicNeedsConversion(await heicExifOrientation(diskFile))) {
      return null;
    }
    return FileImage(diskFile);
  } catch (_) {
    return null;
  }
}

/// Decodes the full image of [file] into the image cache. Returns the
/// provider, or null when the file is not eligible or the decode failed.
Future<ImageProvider?> preloadFullImage(
  EnteFile file,
  BuildContext context,
) async {
  final provider = await directFullImageProvider(file);
  if (provider == null || !context.mounted) return null;
  var failed = false;
  await precacheImage(provider, context, onError: (_, _) => failed = true);
  if (failed) {
    _providers.remove(file.tag);
    return null;
  }
  return provider;
}
