import "dart:async";

import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:native_video_player/native_video_player.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/seekbar_triggered_event.dart";
import "package:photos/services/video_frame_capture_service.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/ui/viewer/file/video_control/fine_scrub.dart";
import "package:photos/ui/viewer/file/video_control/gallery_video_controls.dart";
import "package:photos/ui/viewer/file/video_control/mute_button.dart";
import "package:photos/ui/viewer/file/video_seek_controller.dart";

class NativeVideoProgressControls extends StatefulWidget {
  final NativeVideoPlayerController controller;
  final int? duration;
  final VideoSeekController seekController;
  final Widget muteButton;

  /// Offline fork: path and name of the video file. When both are set, the
  /// controls show the frame-capture button.
  final String? capturePath;
  final String? captureName;

  /// Offline fork: frames per second of the video, for the frame-exact drag.
  final double? frameRate;

  const NativeVideoProgressControls(
    this.controller,
    this.duration,
    this.seekController, {
    this.muteButton = const VideoMuteButton(),
    this.capturePath,
    this.captureName,
    this.frameRate,
    super.key,
  });

  @override
  State<NativeVideoProgressControls> createState() =>
      _NativeVideoProgressControlsState();
}

class _NativeVideoProgressControlsState
    extends State<NativeVideoProgressControls>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animationController;
  int _elapsedMilliseconds = 0;
  bool _isCapturing = false;
  // State of one drag on the seek bar (see [FineScrub]).
  double _dragMs = 0;
  double _dragSpeed = 0;
  Duration? _lastDragStamp;
  bool _resumeAfterDrag = false;
  StreamSubscription<void>? _eventsSubscription;
  StreamSubscription<SeekbarTriggeredEvent>? _seekbarSubscription;

  @override
  void initState() {
    super.initState();

    _animationController = AnimationController(
      vsync: this,
      animationBehavior: AnimationBehavior.preserve,
      value: 0,
    );

    Future.microtask(() {
      _seekbarSubscription = Bus.instance.on<SeekbarTriggeredEvent>().listen((
        event,
      ) {
        if (!mounted || _animationController.value == event.position) return;

        _elapsedMilliseconds = 0;
        _animationController.value = event.position.toDouble();
      });
    });

    _eventsSubscription = widget.controller.events.listen(_listen);
    widget.seekController.addListener(_onSeekStateChanged);

    _startMovingSeekbar();
  }

  @override
  void dispose() {
    _seekbarSubscription?.cancel();
    _eventsSubscription?.cancel();
    widget.seekController.removeListener(_onSeekStateChanged);
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animationController,
      builder: (_, _) {
        final canSeek = widget.seekController.canSeek;
        final isDragging =
            widget.seekController.state.phase == VideoSeekPhase.dragging;
        final seekBar = FineSeekBar(
          key: kVideoSeekBarKey,
          fraction: _animationController.value,
          enabled: canSeek,
          isDragging: isDragging,
          onTapAt: _onBarTap,
          onDragStart: _onBarDragStart,
          onDragUpdate: _onBarDragUpdate,
          onDragEnd: _onBarDragEnd,
        );
        final isPlaying =
            widget.controller.playbackStatus == PlaybackStatus.playing;
        return VideoPillControls(
          seekBar: seekBar,
          muteButton: widget.muteButton,
          onCaptureFrame:
              widget.capturePath == null || widget.captureName == null
              ? null
              : _captureFrame,
          isCapturing: _isCapturing,
          isPlaying: isPlaying,
          onPlayPause: () {
            if (isPlaying) {
              widget.controller.pause().ignore();
            } else {
              widget.controller.play().ignore();
            }
          },
          elapsedSeconds: _elapsedMilliseconds ~/ 1000,
          // Hundredths of a second while the user picks a frame.
          elapsedLabel: isDragging
              ? formatVideoClockFine(_elapsedMilliseconds)
              : null,
          totalSeconds: (_effectiveDurationInMilliseconds() ?? 0) ~/ 1000,
        );
      },
    );
  }

  double get _frameMs => FineScrub.frameMilliseconds(widget.frameRate);

  void _onBarTap(double fraction) {
    final duration = _effectiveDurationInMilliseconds();
    if (duration == null) return;
    final target = Duration(
      milliseconds: FineScrub.snapToFrame(
        fraction * duration,
        _frameMs,
        duration,
      ),
    );
    widget.seekController.beginSliderInteraction();
    widget.seekController.updateSliderTarget(target);
    widget.seekController.endSliderInteraction(target);
  }

  void _onBarDragStart() {
    _dragMs = widget.seekController.position.inMilliseconds.toDouble();
    _dragSpeed = 0;
    _lastDragStamp = null;
    // The frame under the finger must stay on the screen.
    _resumeAfterDrag =
        widget.controller.playbackStatus == PlaybackStatus.playing;
    if (_resumeAfterDrag) {
      widget.controller.pause().ignore();
    }
    widget.seekController.beginSliderInteraction();
  }

  void _onBarDragUpdate(double dx, Duration? timeStamp, double width) {
    final duration = _effectiveDurationInMilliseconds();
    if (duration == null) return;
    final last = _lastDragStamp;
    if (timeStamp != null && last != null) {
      final dt = (timeStamp - last).inMicroseconds / 1e6;
      if (dt > 0) {
        final speed = dx.abs() / dt;
        _dragSpeed = _dragSpeed == 0 ? speed : _dragSpeed * 0.7 + speed * 0.3;
      }
    }
    _lastDragStamp = timeStamp;
    final step = FineScrub.millisecondsPerPixel(
      speed: _dragSpeed,
      durationMs: duration,
      widthPx: width,
      frameMs: _frameMs,
    );
    _dragMs = (_dragMs + dx * step).clamp(0.0, duration.toDouble());
    widget.seekController.updateSliderTarget(
      Duration(
        milliseconds: FineScrub.snapToFrame(_dragMs, _frameMs, duration),
      ),
    );
  }

  void _onBarDragEnd() {
    final duration = _effectiveDurationInMilliseconds();
    widget.seekController.endSliderInteraction(
      duration == null
          ? widget.seekController.position
          : Duration(
              milliseconds: FineScrub.snapToFrame(_dragMs, _frameMs, duration),
            ),
    );
    if (_resumeAfterDrag) {
      _resumeAfterDrag = false;
      widget.controller.play().ignore();
    }
  }

  Future<void> _captureFrame() async {
    final path = widget.capturePath;
    final name = widget.captureName;
    if (path == null || name == null || _isCapturing) return;
    // The position at the moment of the tap.
    final position = widget.controller.playbackPosition;
    setState(() => _isCapturing = true);
    try {
      await captureVideoFrame(
        videoPath: path,
        videoName: name,
        position: position,
      );
      if (mounted) {
        showShortToast(context, "Frame saved to $kVideoCaptureFolder");
      }
    } catch (e, s) {
      Logger("VideoFrameCapture").warning("Could not save the frame", e, s);
      if (mounted) {
        showShortToast(context, "Could not save the frame");
      }
    } finally {
      if (mounted) setState(() => _isCapturing = false);
    }
  }

  void _startMovingSeekbar() {
    // Start the seek animation after delayed video playback begins.
    Future.delayed(const Duration(milliseconds: 700), () {
      if (!mounted ||
          widget.seekController.state.phase != VideoSeekPhase.idle ||
          widget.controller.playbackStatus != PlaybackStatus.playing) {
        return;
      }
      final nudge = _durationNudge();
      unawaited(
        _animationController.animateTo(
          nudge,
          duration: const Duration(seconds: 1),
        ),
      );
    });
  }

  void _listen(PlaybackEvent playerData) {
    switch (playerData) {
      case PlaybackStatusChangedEvent():
        _onPlaybackStatusChanged();
        break;
      case PlaybackPositionChangedEvent():
        _onPlaybackPositionChanged();
        break;
      case PlaybackEndedEvent():
        _elapsedMilliseconds = 0;
        _animationController.value = 0;
      default:
    }
  }

  void _onPlaybackStatusChanged() {
    if (widget.controller.playbackStatus == PlaybackStatus.paused) {
      _animationController.stop();
    }
    // The play/pause icon of the pill follows the player.
    if (mounted) setState(() {});
  }

  void _onPlaybackPositionChanged() {
    final target = widget.controller.playbackPosition.inMilliseconds;
    if (widget.controller.playbackStatus == PlaybackStatus.stopped &&
        target != 0) {
      return;
    }
    final duration = _effectiveDurationInMilliseconds();
    widget.seekController.onPlayerPosition(
      Duration(milliseconds: target),
      duration: duration == null ? null : Duration(milliseconds: duration),
    );
  }

  void _onSeekStateChanged() => _syncFromController();

  void _syncFromController() {
    if (!mounted) return;
    final duration = _effectiveDurationInMilliseconds();
    final elapsed = widget.seekController.position.inMilliseconds;
    if (_elapsedMilliseconds != elapsed) {
      setState(() {
        _elapsedMilliseconds = elapsed;
      });
    }
    if (duration != null && duration > 0) {
      final fraction = (elapsed / duration).clamp(0.0, 1.0);
      if (widget.seekController.state.phase == VideoSeekPhase.idle &&
          widget.controller.playbackStatus == PlaybackStatus.playing) {
        unawaited(
          _animationController.animateTo(
            (fraction + _durationNudge()).clamp(0.0, 1.0),
            duration: const Duration(seconds: 1),
          ),
        );
      } else {
        _animationController.stop();
        _animationController.value = fraction;
      }
    }
  }

  int? _effectiveDurationInMilliseconds() {
    final controllerDurationInMilliseconds =
        widget.controller.videoInfo?.durationInMilliseconds;
    if (controllerDurationInMilliseconds != null &&
        controllerDurationInMilliseconds > 0) {
      return controllerDurationInMilliseconds;
    }
    if (widget.duration != null && widget.duration! > 0) {
      return widget.duration! * 1000;
    }
    return null;
  }

  double _durationNudge() {
    final durationInMilliseconds = _effectiveDurationInMilliseconds();
    if (durationInMilliseconds == null) {
      return 0;
    }
    final durationInSeconds = durationInMilliseconds / 1000;
    if (durationInSeconds <= 0) {
      return 0;
    }
    return (1 / durationInSeconds).clamp(0.0, 1.0);
  }
}
