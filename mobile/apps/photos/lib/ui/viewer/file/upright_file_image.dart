import "dart:io";
import "dart:math" as math;
import "dart:ui" as ui;

import "package:flutter/foundation.dart";
import "package:flutter/painting.dart";

/// Offline fork: an image file that the engine decodes without its EXIF
/// orientation (HEIC on Android), shown upright.
///
/// The engine decodes the file, then one draw call turns the picture. This
/// replaces a conversion of the whole file to JPEG, which took about 770 ms
/// for a 12 MP photo on the S25.
@immutable
class UprightFileImage extends ImageProvider<UprightFileImage> {
  const UprightFileImage(this.file, this.orientation);

  final File file;

  /// EXIF orientation, 1 to 8.
  final int orientation;

  /// The largest side that the draw step accepts.
  static const int maxSide = 8192;

  @override
  Future<UprightFileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<UprightFileImage>(this);

  @override
  ImageStreamCompleter loadImage(
    UprightFileImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(_load(decode));

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
    final codec = await decode(buffer);
    final ui.Image source;
    try {
      source = (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
    try {
      if (source.width > maxSide || source.height > maxSide) {
        throw StateError(
          "Image too large to turn: ${source.width}x"
          "${source.height}",
        );
      }
      return ImageInfo(image: await _upright(source));
    } finally {
      source.dispose();
    }
  }

  Future<ui.Image> _upright(ui.Image source) async {
    final w = source.width.toDouble();
    final h = source.height.toDouble();
    final swapsSides = orientation >= 5 && orientation <= 8;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    switch (orientation) {
      case 2:
        canvas
          ..translate(w, 0)
          ..scale(-1, 1);
      case 3:
        canvas
          ..translate(w, h)
          ..rotate(math.pi);
      case 4:
        canvas
          ..translate(0, h)
          ..scale(1, -1);
      case 5:
        canvas
          ..rotate(math.pi / 2)
          ..scale(1, -1);
      case 6:
        canvas
          ..translate(h, 0)
          ..rotate(math.pi / 2);
      case 7:
        canvas
          ..translate(h, w)
          ..rotate(math.pi / 2)
          ..scale(-1, 1);
      case 8:
        canvas
          ..translate(0, w)
          ..rotate(-math.pi / 2);
    }
    canvas.drawImage(
      source,
      ui.Offset.zero,
      ui.Paint()..filterQuality = ui.FilterQuality.none,
    );
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(
        swapsSides ? source.height : source.width,
        swapsSides ? source.width : source.height,
      );
    } finally {
      picture.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is UprightFileImage &&
      other.file.path == file.path &&
      other.orientation == orientation;

  @override
  int get hashCode => Object.hash(file.path, orientation);
}
