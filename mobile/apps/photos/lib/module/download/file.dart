import 'dart:io';

import 'package:logging/logging.dart';
import 'package:motionphoto/motionphoto.dart';
import 'package:path/path.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/cache/image_cache.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/core/constants.dart';
import "package:photos/models/file/extensions/file_props.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';

final _logger = Logger("FileUtil");

void preloadFile(EnteFile file) {
  if (file.fileType == FileType.video) {
    return;
  }
  getFile(file);
}

// IMPORTANT: Delete the returned file if `isOrigin` is set to true
// https://github.com/CaiJingLong/flutter_photo_manager#cache-problem-of-ios
Future<File?> getFile(
  EnteFile file, {
  bool liveVideo = false,
  bool isOrigin = false,
}) async {
  try {
    if (file.isRemoteOnlyFile) {
      // Offline fork: there is no server. A file without a device copy has no
      // bytes to return.
      return null;
    } else {
      final String key = file.tag + liveVideo.toString() + isOrigin.toString();
      final cachedFile = FileLruCache.get(key);
      if (cachedFile == null) {
        final diskFile = await _getLocalDiskFile(
          file,
          liveVideo: liveVideo,
          isOrigin: isOrigin,
        );
        // do not cache origin file for IOS as they are immediately deleted
        // after usage
        if (!(isOrigin && Platform.isIOS) && diskFile != null) {
          FileLruCache.put(key, diskFile);
        }
        return diskFile;
      }
      return cachedFile;
    }
  } catch (e, s) {
    _logger.warning("Failed to get file", e, s);
    return null;
  }
}

/// Offline fork: the origin file of a device video, for the player.
///
/// [getFile] makes three calls to the photo_manager plugin (asset, exists,
/// file). All plugin calls share one pool of 8 threads with the thumbnail
/// decodes, so each call can wait for a long time while thumbnails load.
/// This function makes two calls and checks the file in Dart.
Future<File?> getOriginVideoFile(EnteFile file) async {
  if (file.isRemoteOnlyFile || file.isDeviceTrash) {
    return null;
  }
  final String key = file.tag + false.toString() + true.toString();
  final cachedFile = FileLruCache.get(key);
  if (cachedFile != null) {
    return cachedFile;
  }
  try {
    final asset = await file.getAsset;
    final diskFile = await asset?.originFile;
    if (diskFile == null || !await diskFile.exists()) {
      return null;
    }
    if (!Platform.isIOS) {
      FileLruCache.put(key, diskFile);
    }
    return diskFile;
  } catch (e, s) {
    _logger.warning("Failed to get the origin video file", e, s);
    return null;
  }
}

Future<bool> doesLocalFileExist(EnteFile file) async {
  return await _getLocalDiskFile(file) != null;
}

Future<File?> getFileForEditing(EnteFile file) async {
  final localFile = await getFile(file);
  if (localFile != null && await localFile.exists()) {
    return localFile;
  }
  return null;
}

Future<File?> _getLocalDiskFile(
  EnteFile file, {
  bool liveVideo = false,
  bool isOrigin = false,
}) async {
  // Return null because reading a device trash file by its file system path
  // fails with a permission-denied error.
  if (file.isDeviceTrash) {
    return null;
  }

  if (file.isSharedMediaToAppSandbox) {
    final localFile = File(getSharedMediaPathFromLocalID(file.localID!));
    return await localFile.exists() ? localFile : null;
  }

  if (file.fileType == FileType.livePhoto && liveVideo) {
    return await Motionphoto.getLivePhotoFile(file.localID!);
  }

  // Offline fork: one plugin call. All photo_manager calls share one pool of
  // 8 threads with the thumbnail decodes, so each call can wait for a long
  // time. The old sequence (asset, exists, file) runs only when the short
  // way gives no file, so a missing file is still found reliably.
  final localAsset = localAssetEntity(file);
  if (localAsset != null) {
    try {
      final diskFile = isOrigin
          ? await localAsset.originFile
          : await localAsset.file;
      if (diskFile != null && await diskFile.exists()) {
        return diskFile;
      }
    } catch (_) {
      // Fall through to the old sequence.
    }
  }
  final asset = await file.getAsset;
  if (asset == null || !(await asset.exists)) {
    return null;
  }
  return isOrigin ? await asset.originFile : await asset.file;
}

/// Offline fork: the photo_manager entity of a device file, built from the
/// fields the app already has. `AssetEntity.fromId` costs one plugin call and
/// one MediaStore query, and the plugin looks the asset up again in each later
/// call, so that first call gives nothing.
///
/// Null for a file with no device ID, a file in the device trash, and a type
/// that is not an image or a video: the callers then use the old sequence.
AssetEntity? localAssetEntity(EnteFile file) {
  final localID = file.localID;
  if (localID == null || file.isDeviceTrash || file.isSharedMediaToAppSandbox) {
    return null;
  }
  final int typeInt;
  switch (file.fileType) {
    case FileType.image:
    case FileType.livePhoto:
      typeInt = 1;
    case FileType.video:
      typeInt = 2;
    default:
      return null;
  }
  return AssetEntity(
    id: localID,
    typeInt: typeInt,
    width: file.width,
    height: file.height,
  );
}

String getSharedMediaFilePath(EnteFile file) {
  return getSharedMediaPathFromLocalID(file.localID!);
}

String getSharedMediaPathFromLocalID(String localID) {
  return Configuration.instance.getSharedMediaDirectory() +
      "/" +
      localID.replaceAll(sharedMediaIdentifier, '');
}

String getExtension(String nameOrPath) {
  var fileExtension = "unknown";
  try {
    fileExtension = extension(nameOrPath).substring(1).toLowerCase();
  } catch (e) {
    _logger.severe("Could not capture file extension");
  }
  return fileExtension;
}
