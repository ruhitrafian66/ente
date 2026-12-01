import "dart:io";

import "package:logging/logging.dart";
import "package:path/path.dart" as p;
import "package:path_provider/path_provider.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/services/ffmpeg_service.dart";
import "package:photos/services/sync/local_sync_service.dart";

/// Offline fork: saves one frame of a video as a JPG image.
///
/// The frame is decoded with FFmpeg at the full size of the video (upright,
/// JPEG at the best quality) and saved to [kVideoCaptureFolder].
const kVideoCaptureFolder = "DCIM/Video captures";

final _logger = Logger("VideoFrameCapture");

/// The file name of a capture: `<video name>_<position>.jpg`, for example
/// `clip_000012340.jpg` for 12.34 seconds.
String videoCaptureName(String videoName, Duration position) {
  final base = p.basenameWithoutExtension(videoName).trim();
  final milliseconds = position.inMilliseconds.toString().padLeft(9, "0");
  return "${base.isEmpty ? "video" : base}_$milliseconds.jpg";
}

/// The FFmpeg arguments that write the frame at [position] to [outputPath].
List<String> videoCaptureArguments(
  String videoPath,
  Duration position,
  String outputPath,
) {
  final seconds = (position.inMilliseconds / 1000).toStringAsFixed(3);
  return [
    "-y",
    "-ss",
    seconds,
    "-i",
    videoPath,
    "-frames:v",
    "1",
    "-q:v",
    "1",
    "-qmin",
    "1",
    "-update",
    "1",
    outputPath,
  ];
}

/// Saves the frame and returns the name of the new image.
Future<String> captureVideoFrame({
  required String videoPath,
  required String videoName,
  required Duration position,
}) async {
  final stopwatch = Stopwatch()..start();
  final name = videoCaptureName(videoName, position);
  final tempDir = await getTemporaryDirectory();
  final output = File(p.join(tempDir.path, "frame_capture.jpg"));
  try {
    final result = await FfmpegService.instance
        .start(videoCaptureArguments(videoPath, position, output.path))
        .completed;
    if (!result.isSuccess || !await output.exists()) {
      throw StateError("FFmpeg exited with ${result.returnCode}");
    }
    final bytes = await output.readAsBytes();
    if (bytes.isEmpty) {
      throw StateError("FFmpeg wrote an empty file");
    }
    final asset = await PhotoManager.editor.saveImage(
      bytes,
      filename: name,
      title: name,
      relativePath: kVideoCaptureFolder,
    );
    _logger.info(
      "Frame saved in ${stopwatch.elapsedMilliseconds}ms, "
      "${bytes.length} bytes, position ${position.inMilliseconds}ms",
    );
    LocalSyncService.instance.syncAll().ignore();
    return asset.title ?? name;
  } finally {
    if (await output.exists()) {
      await output.delete();
    }
  }
}
