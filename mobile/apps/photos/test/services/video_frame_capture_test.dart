import "package:flutter_test/flutter_test.dart";
import "package:photos/services/video_frame_capture_service.dart";

void main() {
  test("capture name has the video name and the position", () {
    expect(
      videoCaptureName("clip.mp4", const Duration(milliseconds: 12340)),
      "clip_000012340.jpg",
    );
    expect(videoCaptureName("a.b.MOV", Duration.zero), "a.b_000000000.jpg");
    expect(videoCaptureName("", Duration.zero), "video_000000000.jpg");
  });

  test("arguments seek before the input and write one frame", () {
    final args = videoCaptureArguments(
      "/in.mp4",
      const Duration(milliseconds: 1500),
      "/out.jpg",
    );
    expect(args.indexOf("-ss"), lessThan(args.indexOf("-i")));
    expect(args[args.indexOf("-ss") + 1], "1.500");
    expect(args[args.indexOf("-frames:v") + 1], "1");
    expect(args.last, "/out.jpg");
  });
}
