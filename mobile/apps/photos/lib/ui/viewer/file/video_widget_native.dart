import "dart:async";
import "dart:io";

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:native_video_player/native_video_player.dart";
import "package:photos/core/constants.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/guest_view_event.dart";
import "package:photos/events/pause_video_event.dart";
import "package:photos/events/resume_video_event.dart";
import "package:photos/events/seekbar_triggered_event.dart";
import "package:photos/events/use_media_kit_for_video.dart";
import "package:photos/events/video_mute_changed_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/metadata/video.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/wake_lock_service.dart";
import "package:photos/states/detail_page_state.dart";
import "package:photos/theme/colors.dart";
import "package:photos/ui/actions/file/file_actions.dart";
import "package:photos/ui/viewer/file/native_video_player_controls/play_pause_button.dart";
import "package:photos/ui/viewer/file/native_video_player_controls/seek_bar.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/file/video_control/gallery_video_controls.dart";
import "package:photos/ui/viewer/file/video_double_tap_seek.dart";
import "package:photos/ui/viewer/file/video_seek_controller.dart";
import "package:photos/ui/viewer/file/zoomable_video_viewer.dart";
import "package:video_player/video_player.dart" as vp;
import "package:visibility_detector/visibility_detector.dart";

class VideoWidgetNative extends StatefulWidget {
  final EnteFile file;
  final String? tagPrefix;
  final FullScreenRequestCallback? playbackCallback;
  final Function(bool)? shouldDisableScroll;
  final bool isFromMemories;
  final bool isActive;
  final bool? isAudioMutedOverride;
  final ValueNotifier<double> playbackSpeed;
  final Function({required int memoryDuration})? onFinalFileLoad;

  const VideoWidgetNative(
    this.file, {
    this.tagPrefix,
    this.playbackCallback,
    this.shouldDisableScroll,
    this.isFromMemories = false,
    required this.isActive,
    this.isAudioMutedOverride,
    super.key,
    this.onFinalFileLoad,
    required this.playbackSpeed,
  });

  @override
  State<VideoWidgetNative> createState() => _VideoWidgetNativeState();
}

class _VideoWidgetNativeState extends State<VideoWidgetNative>
    with WidgetsBindingObserver {
  final Logger _logger = Logger("VideoWidgetNative");
  late StreamSubscription<PauseVideoEvent> pauseVideoSubscription;
  late StreamSubscription<ResumeVideoEvent> resumeVideoSubscription;
  StreamSubscription<VideoMuteChangedEvent>? _muteSubscription;
  bool _isGuestView = false;
  late final StreamSubscription<GuestViewEvent> _guestViewEventSubscription;
  NativeVideoPlayerController? _controller;
  String? _filePath;
  // Offline fork: set when the device file cannot be found. The loading
  // widget then shows an error icon, not an endless spinner.
  bool _isFileMissing = false;
  String? duration;
  double? aspectRatio;
  final _isPlaybackReady = ValueNotifier(false);
  bool _shouldClearCache = false;
  bool _isCompletelyVisible = false;
  // Offline fork: the part of the page that must be visible before the
  // player of a page that comes in with a swipe is created. Set it to 1 if
  // two videos disturb each other during a swipe.
  static const double _playerBuildFraction = 0.5;
  bool _isPartlyVisible = false;
  // Offline fork: the controls stay hidden until the user taps the screen.
  final _showControls = ValueNotifier(false);
  // Offline fork: state of the route transition. The page that the user
  // opened from a grid prepares its player during the open transition and
  // starts to play when the transition ends.
  Animation<double>? _routeAnimation;
  bool _isRouteChecked = false;
  bool _isRouteSettled = true;
  bool _isRoutePopping = false;
  bool _startDuringOpen = false;
  // Offline fork: the player reported "ready". The thumbnail stays on top
  // for [_revealDelay] more, so the first video frame is on the screen
  // before the thumbnail goes away. Then the video starts to play.
  bool _isReadyEventSeen = false;
  bool _isRevealScheduled = false;
  static const _revealDelay = Duration(milliseconds: 50);
  bool _isPlayerBuildLogged = false;
  final _isSeeking = ValueNotifier(false);
  late final VideoSeekController _seekController;
  final _debouncer = Debouncer(const Duration(milliseconds: 2000));
  StreamSubscription<PlaybackEvent>? _subscription;
  int _videoLoad = 0;
  final _transformationController = TransformationController();
  bool _isZooming = false;
  OverlayEntry? _longPressSpeedIndicatorEntry;
  // Offline fork: measures the time from initState to the ready player.
  final _openStopwatch = Stopwatch()..start();

  @override
  void initState() {
    _logger.info(
      'initState for ${widget.file.generatedID} with tag ${widget.file.tag} and name ${widget.file.displayName}',
    );
    super.initState();
    // Offline fork: the default interval of 500 ms delayed the start of each
    // video after a swipe.
    VisibilityDetectorController.instance.updateInterval = const Duration(
      milliseconds: 50,
    );
    widget.playbackSpeed.addListener(_onPlaybackSpeedChanged);
    _seekController = VideoSeekController(
      seek: (target) async {
        final controller = _controller;
        if (controller != null) await controller.seekTo(target);
      },
      readPosition: () => _controller?.playbackPosition ?? Duration.zero,
      readDuration: () {
        final milliseconds = _controller?.videoInfo?.durationInMilliseconds;
        if (milliseconds != null && milliseconds > 0) {
          return Duration(milliseconds: milliseconds);
        }
        final seconds = durationToSeconds(duration);
        return seconds == null ? null : Duration(seconds: seconds);
      },
      onSeekError: (error, stackTrace) {
        _logger.warning("Could not seek video", error, stackTrace);
      },
    );
    _seekController.addListener(_syncSeekInteraction);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkOpenedInPlace());

    loadOriginal();

    pauseVideoSubscription = Bus.instance.on<PauseVideoEvent>().listen((event) {
      if (event.fileTag != null && event.fileTag != widget.file.tag) return;
      _controller?.pause();
    });
    resumeVideoSubscription = Bus.instance.on<ResumeVideoEvent>().listen((
      event,
    ) {
      if (widget.isActive) _controller?.play();
    });
    if (!widget.isFromMemories) {
      _muteSubscription = Bus.instance.on<VideoMuteChangedEvent>().listen((
        event,
      ) async {
        final controller = _controller;
        if (controller == null) return;
        await controller.setVolume(event.isMuted ? 0.0 : 1.0);
      });
    }
    _guestViewEventSubscription = Bus.instance.on<GuestViewEvent>().listen((
      event,
    ) {
      if (!mounted) return;
      setState(() {
        _isGuestView = event.isGuestView;
      });
    });
    wakeLockService.updateWakeLock(
      enable: true,
      wakeLockFor: WakeLockFor.videoPlayback,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_isRouteChecked) return;
    _isRouteChecked = true;
    final animation = ModalRoute.of(context)?.animation;
    _logger.info(
      "Route check: status ${animation?.status}, value ${animation?.value}, "
      "isActive ${widget.isActive}",
    );
    if (animation == null) return;
    _routeAnimation = animation;
    if (animation.status == AnimationStatus.forward) {
      _isRouteSettled = false;
    }
    animation.addStatusListener(_onRouteStatusChanged);
  }

  /// Offline fork: a page that the user opened from a grid is at its final
  /// position in its first frame. A page that comes in with a swipe is not.
  /// The route animation cannot tell them apart: on this phone it is
  /// complete before the first build.
  void _checkOpenedInPlace() {
    if (!mounted || !widget.isActive) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final dx = box.localToGlobal(Offset.zero).dx;
    // A new route with a Hero is off stage in its first frame, and its
    // animation then reports "completed". The real state is known now.
    final isRouteOpening =
        _routeAnimation?.status == AnimationStatus.forward && !_isRoutePopping;
    _logger.info(
      "First frame: horizontal offset $dx, route opening: $isRouteOpening",
    );
    if (dx.abs() < 1) {
      setState(() {
        _startDuringOpen = true;
        if (isRouteOpening) _isRouteSettled = false;
      });
    }
  }

  void _onRouteStatusChanged(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed) {
      if (_isRouteSettled) return;
      setState(() => _isRouteSettled = true);
      unawaited(_maybeReveal());
    } else if (status == AnimationStatus.forward) {
      // The page was off stage in its first frame and reported "completed".
      // Now the open transition starts: hold the video until it ends.
      if (_isPlaybackReady.value) return;
      setState(() => _isRouteSettled = false);
    } else if (status == AnimationStatus.reverse) {
      // The page closes: hide the player, the Hero shows the flight.
      _controller?.pause().ignore();
      setState(() => _isRoutePopping = true);
    }
  }

  @override
  void didUpdateWidget(covariant VideoWidgetNative oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive != widget.isActive) {
      unawaited(_syncPlayback());
    }
    if (oldWidget.isAudioMutedOverride != widget.isAudioMutedOverride) {
      unawaited(_applyVolume());
    }
  }

  Future<void> setVideoSource() async {
    _seekController.reset();
    if (_filePath == null) {
      _logger.info('Stop video player, file path is null');
      await _controller?.stop();
      return;
    }
    final videoSource = VideoSource(
      path: _filePath!,
      type: VideoSourceType.file,
    );
    await _controller?.loadVideo(videoSource);
    await _applyVolume();
    await _controller?.setPlaybackSpeed(widget.playbackSpeed.value);
    await _syncPlayback();

    Bus.instance.fire(SeekbarTriggeredEvent(position: 0));
  }

  void loadOriginal() async {
    final generation = ++_videoLoad;
    setState(() {
      _filePath = null;
      _isFileMissing = false;
    });
    if (widget.file.isSharedMediaToAppSandbox) {
      final localFile = File(getSharedMediaFilePath(widget.file));
      if (localFile.existsSync()) {
        _setFilePathForNativePlayer(localFile.path);
      } else {
        _logger.warning("Shared media video file is missing");
        _onFileMissing();
      }
    } else {
      // Offline fork: one lookup with two plugin calls. Upstream made five
      // (asset, exists, then asset, exists, file), and each of them waits in
      // the plugin queue behind the thumbnail decodes.
      final stopwatch = Stopwatch()..start();
      final file = await getOriginVideoFile(widget.file);
      if (!mounted || generation != _videoLoad) {
        return;
      }
      _logger.info("File lookup took ${stopwatch.elapsedMilliseconds}ms");
      if (file == null) {
        _logger.warning("Could not read the local video file");
        _onFileMissing();
        return;
      }
      _setFilePathForNativePlayer(file.path);
      if (Platform.isIOS) {
        _shouldClearCache = true;
      }
    }
  }

  void _onFileMissing() {
    if (!mounted) return;
    setState(() => _isFileMissing = true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      if (_controller?.playbackStatus == PlaybackStatus.playing) {
        _controller?.pause();
      }
    }
  }

  @override
  void dispose() {
    _videoLoad++;
    _routeAnimation?.removeStatusListener(_onRouteStatusChanged);
    _longPressSpeedIndicatorEntry?.remove();
    widget.playbackSpeed.removeListener(_onPlaybackSpeedChanged);
    _subscription?.cancel();
    _controller?.stop().ignore();
    _controller?.dispose();

    //https://github.com/fluttercandies/flutter_photo_manager/blob/8afba2745ebaac6af8af75de9cbded9157bc2690/README.md#clear-caches
    if (_shouldClearCache) {
      _logger.info("Clearing cache");
      final file = File(_filePath!);

      // Avoid an observed PathNotFoundException.
      if (file.existsSync()) {
        file.delete().then((value) {
          _logger.info("Cache cleared");
        });
      }
    }
    _guestViewEventSubscription.cancel();
    pauseVideoSubscription.cancel();
    resumeVideoSubscription.cancel();
    _muteSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _isPlaybackReady.dispose();
    _showControls.dispose();
    _isSeeking.removeListener(_seekListener);
    _isSeeking.dispose();
    _seekController.removeListener(_syncSeekInteraction);
    _seekController.dispose();
    _debouncer.cancelDebounceTimer();
    _transformationController.dispose();
    wakeLockService.updateWakeLock(
      enable: false,
      wakeLockFor: WakeLockFor.videoPlayback,
    );
    super.dispose();
  }

  void _onPlaybackSpeedChanged() {
    _controller?.setPlaybackSpeed(widget.playbackSpeed.value);
  }

  void _startLongPressSpeed() {
    final controller = _controller;
    if (_longPressSpeedIndicatorEntry != null || controller == null) return;
    _longPressSpeedIndicatorEntry = showVideoLongPressSpeedIndicator(context);
    controller.setPlaybackSpeed(kVideoLongPressPlaybackSpeed).ignore();
  }

  void _restorePlaybackSpeed() {
    if (_longPressSpeedIndicatorEntry == null) return;
    _longPressSpeedIndicatorEntry?.remove();
    _longPressSpeedIndicatorEntry = null;
    _controller?.setPlaybackSpeed(widget.playbackSpeed.value).ignore();
  }

  void _onInteractionLockChanged(bool shouldLock) {
    if (!mounted) return;
    if (_isZooming != shouldLock) {
      setState(() {
        _isZooming = shouldLock;
      });
    }
    widget.shouldDisableScroll?.call(shouldLock);
  }

  @override
  Widget build(BuildContext context) {
    // Offline fork: the player is not inside the Hero. A Hero removes its
    // child from the tree during the open transition, so upstream could
    // create the player only after the transition. Now the player prepares
    // below the Hero during the transition, and the Hero shows the thumbnail
    // until the player is ready.
    return VisibilityDetector(
      key: Key(widget.file.generatedID?.toString() ?? widget.file.tag),
      onVisibilityChanged: (info) {
        if (!mounted) return;
        final fraction = info.visibleFraction;
        if (fraction >= _playerBuildFraction && !_isPartlyVisible) {
          setState(() => _isPartlyVisible = true);
        }
        if (fraction == 1 && !_isCompletelyVisible) {
          setState(() => _isCompletelyVisible = true);
          unawaited(_syncPlayback());
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // During zoom, keep this recognizer out of multi-touch gesture arenas.
        onVerticalDragUpdate: _isGuestView || _isZooming
            ? null
            : (d) {
                if (d.delta.dy > dragSensitivity) {
                  _stopPlaybackBeforeDismiss();
                  Navigator.of(context).pop();
                } else if (d.delta.dy < (dragSensitivity * -1)) {
                  showDetailsSheet(context, widget.file);
                }
              },
        child: Stack(
          fit: StackFit.expand,
          children: [
            ValueListenableBuilder(
              valueListenable: _isPlaybackReady,
              builder: (context, isPlaybackReady, _) {
                // Offline fork: after a swipe, upstream loaded only the
                // completely visible video ("two high-resolution portrait
                // videos can blank one another"). The player now prepares
                // when half of the page is visible and plays when all of it
                // is visible.
                // The player is created with its final size: a later change
                // of the aspect ratio resizes the native view, which shows
                // as a flash.
                if (_filePath == null ||
                    aspectRatio == null ||
                    !(_isPartlyVisible || _startDuringOpen)) {
                  return const SizedBox.shrink();
                }
                if (!_isPlayerBuildLogged) {
                  _isPlayerBuildLogged = true;
                  _logger.info(
                    "Player view built ${_openStopwatch.elapsedMilliseconds}ms "
                    "after initState, during open: $_startDuringOpen",
                  );
                }
                return Opacity(
                  // Painted below the thumbnail before it is ready, so the
                  // video texture has a frame when the thumbnail goes away.
                  // Hidden while the Hero is in flight (it has no child then).
                  opacity: _isRouteSettled && !_isRoutePopping ? 1 : 0,
                  child: Stack(
                    key: const ValueKey("video_ready"),
                    children: [
                      ZoomableVideoViewer(
                        transformationController: _transformationController,
                        onInteractionLockChanged: _onInteractionLockChanged,
                        child: Center(
                          child: AspectRatio(
                            aspectRatio: aspectRatio ?? 1,
                            child: NativeVideoPlayerView(
                              onViewReady: _initializeController,
                            ),
                          ),
                        ),
                      ),
                      if (!widget.isFromMemories)
                        ValueListenableBuilder(
                          valueListenable: _showControls,
                          builder: (context, showControls, child) {
                            return AnimatedOpacity(
                              duration: const Duration(milliseconds: 200),
                              opacity: showControls ? 1 : 0,
                              curve: Curves.easeInOutQuad,
                              child: child,
                            );
                          },
                          child: VideoBottomScrim(
                            hasCaption:
                                widget.file.caption?.isNotEmpty ?? false,
                          ),
                        ),
                      DoubleTapSeekOverlay(
                        enabled: () =>
                            !widget.isFromMemories && isPlaybackReady,
                        position: () => _seekController.position,
                        duration: () =>
                            _seekController.duration ?? Duration.zero,
                        seekBy: _seekController.seekBy,
                        onSeekInteraction: () {
                          _showControls.value = true;
                        },
                        onSingleTap: widget.isFromMemories
                            ? null
                            : () {
                                _showControls.value = !_showControls.value;
                                if (widget.playbackCallback != null) {
                                  widget.playbackCallback!(
                                    !_showControls.value,
                                    FullScreenRequestReason.userInteraction,
                                  );
                                }
                              },
                        onLongPress: () {
                          if (widget.isFromMemories) {
                            widget.playbackCallback?.call(
                              false,
                              FullScreenRequestReason.userInteraction,
                            );
                            _controller?.pause();
                          } else {
                            _startLongPressSpeed();
                          }
                        },
                        onLongPressUp: () {
                          if (widget.isFromMemories && widget.isActive) {
                            widget.playbackCallback?.call(
                              true,
                              FullScreenRequestReason.userInteraction,
                            );
                            _controller?.play();
                          } else if (!widget.isFromMemories) {
                            _restorePlaybackSpeed();
                          }
                        },
                        onLongPressCancel: widget.isFromMemories
                            ? null
                            : _restorePlaybackSpeed,
                      ),
                      if (!widget.isFromMemories && isPlaybackReady)
                        Positioned.fill(
                          child: Center(
                            child: ValueListenableBuilder(
                              valueListenable: _showControls,
                              builder: (context, showControls, _) {
                                return AnimatedOpacity(
                                  duration: const Duration(milliseconds: 200),
                                  opacity: showControls ? 1 : 0,
                                  curve: Curves.easeInOutQuad,
                                  child: IgnorePointer(
                                    ignoring: !showControls,
                                    child: PlayPauseButton(_controller),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      widget.isFromMemories
                          ? const SizedBox.shrink()
                          : GalleryBottomControlsPositioned(
                              bottom: kVideoProgressRowBottomInset,
                              child: SafeArea(
                                top: false,
                                left: false,
                                right: false,
                                child: isPlaybackReady
                                    ? _VideoProgressControls(
                                        controller: _controller!,
                                        duration: duration,
                                        showControls: _showControls,
                                        seekController: _seekController,
                                      )
                                    : const SizedBox.shrink(),
                              ),
                            ),
                    ],
                  ),
                );
              },
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: Hero(
                  tag: widget.tagPrefix! + widget.file.tag,
                  child: ValueListenableBuilder(
                    valueListenable: _isPlaybackReady,
                    builder: (context, isPlaybackReady, _) {
                      return isPlaybackReady
                          ? const SizedBox.expand()
                          : _getLoadingWidget();
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _stopPlaybackBeforeDismiss() {
    _controller?.pause();
    _controller?.stop().ignore();
    widget.playbackCallback?.call(
      false,
      FullScreenRequestReason.userInteraction,
    );
  }

  Future<void> _initializeController(
    NativeVideoPlayerController controller,
  ) async {
    try {
      _logger.info(
        "Initializing native video player controller for file gen id: ${widget.file.generatedID}, "
        "${_openStopwatch.elapsedMilliseconds}ms after initState",
      );
      _controller = controller;

      _subscription = controller.events.listen(_listen);

      _isSeeking.addListener(_seekListener);

      await setVideoSource();
    } catch (e) {
      _logger.severe(
        "Error initializing native video player controller for file gen id: ${widget.file.generatedID}",
        e,
      );
    }
  }

  void _listen(PlaybackEvent event) {
    switch (event) {
      case PlaybackStatusChangedEvent():
        _onPlaybackStatusChanged();
      case PlaybackReadyEvent():
        _onPlaybackReady();
        break;
      case PlaybackEndedEvent():
        _onPlaybackEnded();
        break;
      case PlaybackErrorEvent():
        _onError(event.errorMessage);
        break;
      default:
    }
  }

  void _seekListener() {
    if (widget.isFromMemories) return;
    if (_isSeeking.value) {
      _debouncer.cancelDebounceTimer();
      return;
    }
    if (!_isSeeking.value &&
        _controller?.playbackStatus == PlaybackStatus.playing) {
      _debouncer.run(() async {
        if (mounted) {
          if (_isSeeking.value ||
              _controller?.playbackStatus != PlaybackStatus.playing) {
            return;
          }
          _showControls.value = false;
          if (widget.playbackCallback != null) {
            widget.playbackCallback!(
              true,
              FullScreenRequestReason.playbackStateChange,
            );
          }
        }
      });
    }
  }

  void _syncSeekInteraction() {
    final isSeeking = _seekController.state.isInteracting;
    if (_isSeeking.value != isSeeking) {
      _isSeeking.value = isSeeking;
    }
  }

  void _onPlaybackStatusChanged() {
    if (widget.isFromMemories) return;
    final duration = widget.file.duration != null
        ? widget.file.duration! * 1000
        : _controller?.videoInfo?.durationInMilliseconds;

    if (_isSeeking.value ||
        _controller?.playbackPosition.inMilliseconds == duration) {
      return;
    }
    if (_controller!.playbackStatus == PlaybackStatus.playing) {
      if (mounted) {
        _debouncer.run(() async {
          if (mounted) {
            if (_isSeeking.value ||
                _controller!.playbackStatus != PlaybackStatus.playing) {
              return;
            }
            _showControls.value = false;
            if (widget.playbackCallback != null) {
              widget.playbackCallback!(
                true,
                FullScreenRequestReason.playbackStateChange,
              );
            }
          }
        });
      }
    } else {
      _debouncer.cancelDebounceTimer();
      if (widget.playbackCallback != null && mounted) {
        widget.playbackCallback!(
          false,
          FullScreenRequestReason.playbackStateChange,
        );
      }
    }

    _handleWakeLockOnPlaybackChanges();
  }

  void _onError(String errorMessage) {
    _logger.severe(
      "Error in native video player controller for file gen id: ${widget.file.generatedID}",
    );
    _logger.severe(errorMessage);
    Bus.instance.fire(UseMediaKitForVideo());
  }

  Future<void> _onPlaybackReady() async {
    if (_isPlaybackReady.value || _isReadyEventSeen) return;
    _isReadyEventSeen = true;
    _logger.info(
      "Playback ready ${_openStopwatch.elapsedMilliseconds}ms after initState",
    );
    await _applyVolume();
    await _controller?.setPlaybackSpeed(widget.playbackSpeed.value);
    final durationInSeconds = durationToSeconds(duration) ?? 10;
    widget.onFinalFileLoad?.call(memoryDuration: durationInSeconds);
    await _maybeReveal();
  }

  Future<void> _maybeReveal() async {
    if (!mounted ||
        !_isReadyEventSeen ||
        !_isRouteSettled ||
        _isPlaybackReady.value ||
        _isRevealScheduled) {
      return;
    }
    _isRevealScheduled = true;
    await Future<void>.delayed(_revealDelay);
    _isRevealScheduled = false;
    if (!mounted || !_isRouteSettled || !_isReadyEventSeen) return;
    _logger.info(
      "Video shown ${_openStopwatch.elapsedMilliseconds}ms after initState",
    );
    _isPlaybackReady.value = true;
    await _syncPlayback();
  }

  void _onPlaybackEnded() async {
    _seekController.reset(duration: _seekController.duration);
    _debouncer.cancelDebounceTimer();
    await _controller?.stop();
    if (widget.isActive && localSettings.shouldLoopVideo()) {
      Bus.instance.fire(SeekbarTriggeredEvent(position: 0));
      await _controller?.play();
    }
  }

  Future<void> _applyVolume() async {
    final controller = _controller;
    if (controller == null) return;
    final mutedOverride = widget.isAudioMutedOverride;
    if (mutedOverride != null) {
      await controller.setVolume(mutedOverride ? 0.0 : 1.0);
    } else if (!widget.isFromMemories) {
      await controller.setVolume(localSettings.isMuted() ? 0.0 : 1.0);
    }
  }

  Future<void> _syncPlayback() async {
    final controller = _controller;
    if (controller == null) return;
    if (widget.isActive &&
        _isPlaybackReady.value &&
        _isRouteSettled &&
        !_isRoutePopping &&
        (_isCompletelyVisible || _startDuringOpen)) {
      await controller.play();
    } else {
      await controller.pause();
    }
  }

  void _handleWakeLockOnPlaybackChanges() {
    final playbackStatus = _controller?.playbackStatus;
    if (playbackStatus == PlaybackStatus.playing) {
      wakeLockService.updateWakeLock(
        enable: true,
        wakeLockFor: WakeLockFor.videoPlayback,
      );
    } else {
      wakeLockService.updateWakeLock(
        enable: false,
        wakeLockFor: WakeLockFor.videoPlayback,
      );
    }
  }

  // Offline fork: only the thumbnail. Upstream put a 30% black layer and a
  // spinner on it, which showed as a dark flash before each video.
  Widget _getLoadingWidget() {
    return Stack(
      key: const ValueKey("video_loading"),
      children: [
        Container(
          color: Colors.black,
          constraints: const BoxConstraints.expand(),
          child: _getThumbnail(),
        ),
        if (_isFileMissing)
          Center(
            child: Container(
              width: 48,
              height: 48,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                color: Colors.black.withValues(alpha: 0.3),
                border: Border.all(color: strokeFaintDark, width: 1),
              ),
              child: const Icon(Icons.error_outline, color: Colors.white),
            ),
          ),
      ],
    );
  }

  Widget _getThumbnail() {
    return ThumbnailWidget(
      widget.file,
      fit: BoxFit.contain,
      shouldShowVideoOverlayIcon: false,
      rawThumbnail: true,
    );
  }

  void _setFilePathForNativePlayer(String url) {
    if (!mounted) return;
    _isPlaybackReady.value = false;
    _isReadyEventSeen = false;
    setState(() {
      _filePath = url;
    });
    _setAspectRatioFromVideoProps().then((_) {
      if (!mounted) return;
      setState(() {});
    });
  }

  Future<void> _setAspectRatioFromVideoProps() async {
    if (aspectRatio != null && duration != null) return;

    if (Platform.isIOS) {
      // FFprobe can crash on some iOS media; use AVPlayer metadata instead.
      if (widget.file.hasDimensions) {
        aspectRatio = widget.file.width / widget.file.height;
      } else {
        aspectRatio ??= 1;
      }
      if ((duration == null || duration == "0:00") &&
          (widget.file.duration ?? 0) > 0) {
        duration = secondsToDuration(widget.file.duration!);
      }
      await _setAspectAndDurationFromIosPlayerProbe();
      return;
    }
    final videoProps = await getVideoProps(File(_filePath!));
    if (videoProps != null) {
      duration = videoProps.propData?["duration"];

      if (videoProps.width != null && videoProps.height != null) {
        if (videoProps.width != null && videoProps.height != 0) {
          aspectRatio = videoProps.width! / videoProps.height!;
        } else {
          _logger.info("Video props height or width is 0");
          aspectRatio = 1;
        }
      } else {
        _logger.info("Video props width and height are null");
        aspectRatio = 1;
      }
    } else {
      _logger.info("Video props are null");
      aspectRatio = 1;
    }
  }

  Future<void> _setAspectAndDurationFromIosPlayerProbe() async {
    final path = _filePath;
    if (path == null) return;
    vp.VideoPlayerController? metadataController;
    try {
      metadataController = vp.VideoPlayerController.file(File(path));
      await metadataController.initialize().timeout(const Duration(seconds: 4));
      final value = metadataController.value;
      final probeAspectRatio = value.aspectRatio;
      // AVPlayer's aspect ratio includes rotation; stored dimensions may not.
      if (probeAspectRatio > 0) {
        aspectRatio = probeAspectRatio;
      }
      final durationInMilliseconds = value.duration.inMilliseconds;
      if ((duration == null || duration == "0:00") &&
          durationInMilliseconds > 0) {
        duration = secondsToDuration(durationInMilliseconds ~/ 1000);
      }
    } on TimeoutException catch (e, s) {
      _logger.warning(
        "_setAspectAndDurationFromIosPlayerProbe timed out for ${widget.file.generatedID}",
        e,
        s,
      );
    } catch (e, s) {
      _logger.warning(
        "_setAspectAndDurationFromIosPlayerProbe failed for ${widget.file.generatedID}",
        e,
        s,
      );
    } finally {
      try {
        await metadataController?.dispose();
      } catch (e, s) {
        _logger.warning(
          "_setAspectAndDurationFromIosPlayerProbe dispose failed for ${widget.file.generatedID}",
          e,
          s,
        );
      }
    }
  }
}

class _VideoProgressControls extends StatelessWidget {
  final NativeVideoPlayerController controller;
  final String? duration;
  final ValueNotifier<bool> showControls;
  final VideoSeekController seekController;

  const _VideoProgressControls({
    required this.controller,
    required this.duration,
    required this.showControls,
    required this.seekController,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: showControls,
      builder: (BuildContext context, bool value, _) {
        return AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeInQuad,
          opacity: value ? 1 : 0,
          child: IgnorePointer(
            ignoring: !value,
            child: NativeVideoProgressControls(
              controller,
              durationToSeconds(duration),
              seekController,
            ),
          ),
        );
      },
    );
  }
}
