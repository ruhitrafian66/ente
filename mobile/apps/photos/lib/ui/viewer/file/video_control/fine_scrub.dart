/// Offline fork: the rule of the seek bar.
///
/// A fast drag moves the position in proportion to the bar (the full bar is
/// the full video). A slow drag moves it by one frame for each
/// [finePixelsPerFrame] pixels, so the user can stop on one exact frame.
/// Between the two speeds the step grows smoothly.
class FineScrub {
  const FineScrub._();

  /// Finger travel for one frame in a slow drag (logical pixels).
  static const double finePixelsPerFrame = 8;

  /// At or below this finger speed the drag is frame by frame (pixels/s).
  static const double slowSpeed = 90;

  /// At or above this finger speed the drag is proportional (pixels/s).
  static const double fastSpeed = 700;

  static const double defaultFrameRate = 30;

  /// Milliseconds of one frame. An unknown or absurd rate counts as 30.
  static double frameMilliseconds(double? frameRate) {
    final rate = frameRate == null || frameRate < 1 || frameRate > 480
        ? defaultFrameRate
        : frameRate;
    return 1000 / rate;
  }

  /// Milliseconds of video for one pixel of finger travel.
  static double millisecondsPerPixel({
    required double speed,
    required int durationMs,
    required double widthPx,
    required double frameMs,
  }) {
    if (durationMs <= 0 || widthPx <= 0) return 0;
    final coarse = durationMs / widthPx;
    final fine = frameMs / finePixelsPerFrame;
    // A very short video is already finer than the frame rule.
    if (fine >= coarse) return coarse;
    final t = ((speed - slowSpeed) / (fastSpeed - slowSpeed)).clamp(0.0, 1.0);
    return fine + (coarse - fine) * t * t;
  }

  /// The start of the frame nearest to [positionMs], inside the video.
  static int snapToFrame(double positionMs, double frameMs, int durationMs) {
    if (durationMs <= 0) return 0;
    final frame = (positionMs / frameMs).round();
    final lastFrame = ((durationMs - 1) / frameMs).floor();
    return (frame.clamp(0, lastFrame < 0 ? 0 : lastFrame) * frameMs).round();
  }
}
