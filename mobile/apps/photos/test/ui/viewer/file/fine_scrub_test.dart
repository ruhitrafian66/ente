import "package:flutter_test/flutter_test.dart";
import "package:photos/ui/viewer/file/video_control/fine_scrub.dart";

void main() {
  const frameMs = 1000 / 30;

  test("a slow drag moves one frame for each 8 pixels", () {
    final step = FineScrub.millisecondsPerPixel(
      speed: 20,
      durationMs: 60000,
      widthPx: 360,
      frameMs: frameMs,
    );
    expect(step * FineScrub.finePixelsPerFrame, closeTo(frameMs, 0.001));
  });

  test("a fast drag is proportional to the bar", () {
    final step = FineScrub.millisecondsPerPixel(
      speed: 2000,
      durationMs: 60000,
      widthPx: 360,
      frameMs: frameMs,
    );
    expect(step, closeTo(60000 / 360, 0.001));
  });

  test("the step grows with the speed", () {
    double at(double speed) => FineScrub.millisecondsPerPixel(
      speed: speed,
      durationMs: 60000,
      widthPx: 360,
      frameMs: frameMs,
    );
    expect(at(200), greaterThan(at(90)));
    expect(at(500), greaterThan(at(200)));
    expect(at(700), greaterThan(at(500)));
  });

  test("a very short video never moves faster than the bar", () {
    final step = FineScrub.millisecondsPerPixel(
      speed: 10,
      durationMs: 600,
      widthPx: 360,
      frameMs: frameMs,
    );
    expect(step, closeTo(600 / 360, 0.001));
  });

  test("positions snap to a frame inside the video", () {
    expect(FineScrub.snapToFrame(0, frameMs, 3000), 0);
    expect(FineScrub.snapToFrame(40, frameMs, 3000), 33);
    expect(FineScrub.snapToFrame(60, frameMs, 3000), 67);
    expect(FineScrub.snapToFrame(-50, frameMs, 3000), 0);
    // The last frame of 3 s at 30 fps starts at 2967 ms.
    expect(FineScrub.snapToFrame(99999, frameMs, 3000), 2967);
    expect(FineScrub.snapToFrame(10, frameMs, 0), 0);
  });

  test("an unknown frame rate counts as 30", () {
    expect(FineScrub.frameMilliseconds(null), closeTo(frameMs, 0.001));
    expect(FineScrub.frameMilliseconds(0), closeTo(frameMs, 0.001));
    expect(FineScrub.frameMilliseconds(60), closeTo(1000 / 60, 0.001));
  });
}
