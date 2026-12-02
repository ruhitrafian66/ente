import "dart:io";
import "dart:ui" as ui;

import "package:flutter/foundation.dart";
import "package:flutter/painting.dart";
import "package:flutter/services.dart";
import "package:logging/logging.dart";

/// Offline fork: builds an image from the reply of a native decoder: a map
/// with `width`, `height`, `rowBytes` and `bytes` (raw RGBA pixels).
Future<ui.Image> rawRgbaImage(Map<String, Object?> reply) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(
    reply["bytes"]! as Uint8List,
  );
  final descriptor = ui.ImageDescriptor.raw(
    buffer,
    width: reply["width"]! as int,
    height: reply["height"]! as int,
    rowBytes: reply["rowBytes"]! as int,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final codec = await descriptor.instantiateCodec();
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
  }
}

/// Offline fork: an image file decoded by the Android decoder to about the
/// size of the screen (`ScreenImageDecoder.kt`). The viewer shows it first;
/// the full file is decoded only when the user zooms.
///
/// The load fails for an animated file and for a file that the Android
/// decoder cannot read. The caller then uses the engine decoder.
@immutable
class ScreenSizeFileImage extends ImageProvider<ScreenSizeFileImage> {
  const ScreenSizeFileImage(this.file);

  final File file;

  /// The long side of the picture is at least this, when the file has it.
  static const int targetLongSide = 2000;

  static const _channel = MethodChannel("io.ente.photos/screen_image_decoder");
  static final _logger = Logger("ScreenSizeFileImage");

  /// Paths whose picture is the whole image (no pixel was left out).
  static final Set<String> _completePaths = <String>{};

  /// True when the decoded picture of [file] has every pixel of the file, so
  /// a later full decode gives nothing more.
  static bool isComplete(File file) => _completePaths.contains(file.path);

  @override
  Future<ScreenSizeFileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<ScreenSizeFileImage>(this);

  @override
  ImageStreamCompleter loadImage(
    ScreenSizeFileImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(_load());

  Future<ImageInfo> _load() async {
    final watch = Stopwatch()..start();
    final reply = await _channel.invokeMapMethod<String, Object?>("decode", {
      "path": file.path,
      "targetLongSide": targetLongSide,
    });
    if (reply == null) {
      throw StateError("Animated image: the engine must decode it");
    }
    final sample = reply["sample"]! as int;
    final image = await rawRgbaImage(reply);
    final width = image.width;
    final height = image.height;
    if (sample == 1) {
      if (_completePaths.length > 500) _completePaths.clear();
      _completePaths.add(file.path);
    }
    _logger.info(
      "Screen-size decode ${reply["mimeType"]} ${width}x$height sample "
      "$sample by ${reply["decoder"]}: native ${reply["decodeMs"]}ms, total "
      "${watch.elapsedMilliseconds}ms. ${reply["note"]}",
    );
    return ImageInfo(image: image);
  }

  @override
  bool operator ==(Object other) =>
      other is ScreenSizeFileImage && other.file.path == file.path;

  @override
  int get hashCode => file.path.hashCode;
}
