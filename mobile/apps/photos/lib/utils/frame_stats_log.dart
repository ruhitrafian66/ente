
import "package:flutter/scheduler.dart";
import "package:logging/logging.dart";

/// Offline fork: writes the frame times of the app to the log, so a scroll
/// test on the phone gives numbers.
///
/// One line for each period of about 2 s that had frames. The display of the
/// target phone runs at 120 Hz: a frame has 8.3 ms. A frame above that limit
/// is a dropped frame.
void startFrameStatsLog() {
  final logger = Logger("FrameStats");
  var frames = 0;
  var over8 = 0;
  var over17 = 0;
  var over34 = 0;
  var worstBuildMs = 0;
  var worstRasterMs = 0;
  var periodStart = DateTime.now();
  SchedulerBinding.instance.addTimingsCallback((List<FrameTiming> timings) {
    for (final timing in timings) {
      final build = timing.buildDuration.inMicroseconds;
      final raster = timing.rasterDuration.inMicroseconds;
      final cost = build > raster ? build : raster;
      frames++;
      if (cost > 8300) over8++;
      if (cost > 16700) over17++;
      if (cost > 33400) over34++;
      if (build ~/ 1000 > worstBuildMs) worstBuildMs = build ~/ 1000;
      if (raster ~/ 1000 > worstRasterMs) worstRasterMs = raster ~/ 1000;
    }
    final now = DateTime.now();
    if (now.difference(periodStart).inMilliseconds < 2000) return;
    if (over8 > 0) {
      logger.info(
        "Frames: $frames, above 8.3ms: $over8, above 16.7ms: $over17, "
        "above 33.4ms: $over34, worst build ${worstBuildMs}ms, worst raster "
        "${worstRasterMs}ms",
      );
    }
    frames = 0;
    over8 = 0;
    over17 = 0;
    over34 = 0;
    worstBuildMs = 0;
    worstRasterMs = 0;
    periodStart = now;
  });
}
