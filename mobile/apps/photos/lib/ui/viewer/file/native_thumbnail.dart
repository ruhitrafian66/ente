import "dart:async";
import "dart:io";

import "package:flutter/foundation.dart";
import "package:flutter/painting.dart";
import "package:flutter/services.dart";
import "package:logging/logging.dart";
import "package:photos/core/constants.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/ui/viewer/file/screen_size_file_image.dart";

/// Offline fork: a thumbnail of a device file from `NativeThumbnailer.kt`, in
/// the manner of Samsung Gallery.
///
/// Android makes each thumbnail one time, keeps it as a small file, and gives
/// the raw pixels to Flutter. The decoded picture stays in the image cache of
/// the framework, so a tile that comes back on the screen shows its picture
/// in the same frame.
@immutable
class NativeThumbnailImage extends ImageProvider<NativeThumbnailImage> {
  const NativeThumbnailImage._(this.id, this.isVideo, this.size, this.version);

  /// The MediaStore ID.
  final String id;
  final bool isVideo;

  /// The short side of the picture, in pixels.
  final int size;

  /// The modification time of the file: a changed file gets a new picture.
  final int version;

  static const _channel = MethodChannel("io.ente.photos/native_thumbnailer");
  static final _logger = Logger("NativeThumbnail");

  /// Pictures that were loaded one time. The image cache can drop one later.
  static final Set<NativeThumbnailImage> _loaded = <NativeThumbnailImage>{};

  /// Pictures that Android could not make. The photo plugin serves them.
  static final Set<NativeThumbnailImage> _failed = <NativeThumbnailImage>{};

  /// Null when [file] is not a device image or video with a MediaStore ID, or
  /// when Android could not make its picture.
  static NativeThumbnailImage? of(EnteFile file, int size) {
    if (!Platform.isAndroid) return null;
    final localID = file.localID;
    if (localID == null ||
        file.isDeviceTrash ||
        file.isSharedMediaToAppSandbox ||
        int.tryParse(localID) == null) {
      return null;
    }
    final bool isVideo;
    switch (file.fileType) {
      case FileType.image:
      case FileType.livePhoto:
        isVideo = false;
      case FileType.video:
        isVideo = true;
      default:
        return null;
    }
    final image = NativeThumbnailImage._(
      localID,
      isVideo,
      size,
      file.modificationTime ?? 0,
    );
    return _failed.contains(image) ? null : image;
  }

  /// The largest picture of [file] that is decoded in memory, or null.
  static NativeThumbnailImage? readyFor(EnteFile file) {
    for (final size in const [thumbnailLargeSize, thumbnailSmallSize]) {
      final image = of(file, size);
      if (image != null && image.isReady) return image;
    }
    return null;
  }

  /// True when an `Image` widget can show this picture in its first frame.
  bool get isReady =>
      _loaded.contains(this) &&
      PaintingBinding.instance.imageCache.containsKey(this);

  /// Loads the picture into the image cache. False when Android could not
  /// make it; [of] then returns null for this file and size.
  Future<bool> load() {
    final done = Completer<bool>();
    final stream = resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    void finish(bool ok) {
      if (!done.isCompleted) done.complete(ok);
      scheduleMicrotask(() => stream.removeListener(listener));
    }

    listener = ImageStreamListener(
      (info, _) {
        info.dispose();
        if (_loaded.length > 6000) _loaded.clear();
        _loaded.add(this);
        finish(true);
      },
      onError: (error, _) {
        // The cache keeps a failed load, so remove it.
        PaintingBinding.instance.imageCache.evict(this);
        if (_failed.length > 6000) _failed.clear();
        _failed.add(this);
        _logger.info("No native thumbnail for $id ($size px): $error");
        finish(false);
      },
    );
    stream.addListener(listener);
    return done.future;
  }

  /// Asks Android to make the missing grid thumbnails of [files] in the
  /// background and to delete the pictures of files that are gone.
  static Future<void> warm(List<EnteFile> files) async {
    if (!Platform.isAndroid) return;
    final items = <Map<String, Object>>[];
    for (final file in files) {
      final image = of(file, thumbnailSmallSize);
      if (image != null) {
        items.add({
          "id": image.id,
          "video": image.isVideo,
          "version": image.version,
        });
      }
    }
    try {
      await _channel.invokeMethod<void>("warm", {
        "items": items,
        "size": thumbnailSmallSize,
      });
      _logger.info("Warm pass requested for ${items.length} files");
    } catch (e) {
      _logger.warning("Warm pass not started", e);
    }
  }

  @override
  Future<NativeThumbnailImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<NativeThumbnailImage>(this);

  @override
  ImageStreamCompleter loadImage(
    NativeThumbnailImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(_load());

  Future<ImageInfo> _load() async {
    final watch = Stopwatch()..start();
    final reply = await _channel.invokeMapMethod<String, Object?>("thumbnail", {
      "id": id,
      "video": isVideo,
      "size": size,
      "version": version,
    });
    if (reply == null) {
      throw StateError("No reply");
    }
    final image = await rawRgbaImage(reply);
    _Stats.add(
      fromCache: reply["source"] == "cache",
      nativeMs: reply["ms"]! as int,
      totalMs: watch.elapsedMilliseconds,
    );
    return ImageInfo(image: image);
  }

  @override
  bool operator ==(Object other) =>
      other is NativeThumbnailImage &&
      other.id == id &&
      other.isVideo == isVideo &&
      other.size == size &&
      other.version == version;

  @override
  int get hashCode => Object.hash(id, isVideo, size, version);
}

/// One line in the log for each burst of thumbnail loads.
class _Stats {
  static int _count = 0;
  static int _fromCache = 0;
  static int _nativeMs = 0;
  static int _totalMs = 0;
  static int _worstMs = 0;
  static Timer? _timer;

  static void add({
    required bool fromCache,
    required int nativeMs,
    required int totalMs,
  }) {
    _count++;
    if (fromCache) _fromCache++;
    _nativeMs += nativeMs;
    _totalMs += totalMs;
    if (totalMs > _worstMs) _worstMs = totalMs;
    _timer ??= Timer(const Duration(seconds: 2), _log);
  }

  static void _log() {
    NativeThumbnailImage._logger.info(
      "Thumbnails: $_count loaded, $_fromCache from the disk cache, "
      "${_count - _fromCache} made. Average native "
      "${(_nativeMs / _count).toStringAsFixed(1)}ms, average total "
      "${(_totalMs / _count).toStringAsFixed(1)}ms, worst ${_worstMs}ms",
    );
    _count = 0;
    _fromCache = 0;
    _nativeMs = 0;
    _totalMs = 0;
    _worstMs = 0;
    _timer = null;
  }
}

/// A request in the [NativeThumbnailQueue]. Cancel it when the tile goes away.
class NativeThumbnailRequest {
  NativeThumbnailRequest._(this._image, this._onDone);

  final NativeThumbnailImage _image;
  final void Function(bool ok) _onDone;
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    NativeThumbnailQueue._waiting.remove(this);
    NativeThumbnailQueue._incoming.remove(this);
  }
}

/// Loads thumbnails for the tiles on the screen, a few at a time.
///
/// The tiles of the newest frame go first, in the order of their build. A
/// tile that left the screen cancels its request, so a fast scroll does not
/// load the pictures that it passed.
class NativeThumbnailQueue {
  static const _maxRunning = 6;

  /// Requests of the frame in work, in the order of their build.
  static final List<NativeThumbnailRequest> _incoming = [];

  /// The last item goes first.
  static final List<NativeThumbnailRequest> _waiting = [];
  static int _running = 0;

  static NativeThumbnailRequest request(
    NativeThumbnailImage image,
    void Function(bool ok) onDone,
  ) {
    final request = NativeThumbnailRequest._(image, onDone);
    if (_incoming.isEmpty) scheduleMicrotask(_takeIncoming);
    _incoming.add(request);
    return request;
  }

  static void _takeIncoming() {
    _waiting.addAll(_incoming.reversed);
    _incoming.clear();
    _pump();
  }

  static void _pump() {
    while (_running < _maxRunning && _waiting.isNotEmpty) {
      final request = _waiting.removeLast();
      _running++;
      request._image.load().then((ok) {
        _running--;
        if (!request._cancelled) request._onDone(ok);
        _pump();
      });
    }
  }
}
