import "package:flutter/foundation.dart";
import "package:flutter/material.dart";
import "package:photos/states/detail_page_state.dart";
import "package:photos/theme/colors.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/viewer/file/video_control/mute_button.dart";

const kVideoProgressBottomInset = 64.0;
const kVideoProgressHeight = 16.0;
const kVideoProgressRowBottomInset = 56.0;
const kVideoProgressRowHeight = 32.0;
const kVideoCaptionGap = 6.0;
const kVideoCaptionLineHeight = 16.0;
const kVideoScrimTopPadding = 12.0;
const kVideoLongPressPlaybackSpeed = 2.0;

OverlayEntry showVideoLongPressSpeedIndicator(BuildContext context) {
  final entry = OverlayEntry(
    builder: (context) {
      final screenSize = MediaQuery.sizeOf(context);
      final isLandscape = screenSize.width > screenSize.height;
      return Positioned(
        top:
            MediaQuery.paddingOf(context).top +
            (isLandscape ? 12 : kToolbarHeight + 16),
        left: 0,
        right: 0,
        child: const IgnorePointer(
          child: Material(
            type: MaterialType.transparency,
            child: Center(child: VideoLongPressSpeedIndicator()),
          ),
        ),
      );
    },
  );
  Overlay.of(context, rootOverlay: true).insert(entry);
  return entry;
}

class VideoLongPressSpeedIndicator extends StatelessWidget {
  const VideoLongPressSpeedIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = getEnteTextTheme(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(
          "2x",
          style: textTheme.smallBold.copyWith(color: textBaseDark),
        ),
      ),
    );
  }
}

ValueListenable<double> galleryBottomControlsAdditionalInsetListenable(
  BuildContext context,
) {
  return InheritedDetailPageState.maybeOf(
        context,
      )?.bottomControlsAdditionalInsetNotifier ??
      const AlwaysStoppedAnimation(0);
}

// This widget returns Positioned, so its parent must be a Stack.
class GalleryBottomControlsPositioned extends StatelessWidget {
  final double bottom;
  final Widget child;

  const GalleryBottomControlsPositioned({
    required this.bottom,
    required this.child,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: galleryBottomControlsAdditionalInsetListenable(context),
      builder: (context, additionalBottomInset, child) => Positioned(
        left: 0,
        right: 0,
        bottom: bottom + additionalBottomInset,
        child: child!,
      ),
      child: child,
    );
  }
}

class EqualHeightSliderTrackShape extends RoundedRectSliderTrackShape {
  const EqualHeightSliderTrackShape();

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: 0,
    );
  }
}

class VideoBottomScrim extends StatelessWidget {
  final bool hasCaption;

  const VideoBottomScrim({required this.hasCaption, super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: galleryBottomControlsAdditionalInsetListenable(context),
      builder: (context, additionalBottomInset, _) => IgnorePointer(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: double.infinity,
            height:
                MediaQuery.paddingOf(context).bottom +
                kVideoProgressBottomInset +
                kVideoProgressHeight +
                additionalBottomInset +
                (hasCaption ? kVideoCaptionGap + kVideoCaptionLineHeight : 0) +
                kVideoScrimTopPadding,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.025),
                    Colors.black.withValues(alpha: 0.05),
                    Colors.black.withValues(alpha: 0.6),
                    Colors.black.withValues(alpha: 0.72),
                  ],
                  stops: const [0, 0.05, 0.1, 0.8, 1],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class VideoProgressRow extends StatelessWidget {
  final Widget seekBar;
  final String elapsedTime;
  final String totalTime;
  final Widget muteButton;

  const VideoProgressRow({
    required this.seekBar,
    required this.elapsedTime,
    required this.totalTime,
    this.muteButton = const VideoMuteButton(),
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final safePadding = MediaQuery.paddingOf(context);
    final timeStyle = getEnteTextTheme(context).mini.copyWith(
      color: textBaseDark.withValues(alpha: 0.85),
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Padding(
      padding: EdgeInsets.only(
        left: safePadding.left + 16,
        right: safePadding.right + 16,
      ),
      child: SizedBox(
        height: kVideoProgressRowHeight,
        child: Row(
          children: [
            Expanded(child: seekBar),
            const SizedBox(width: 16),
            Text('$elapsedTime / $totalTime', style: timeStyle),
            const SizedBox(width: 7),
            muteButton,
          ],
        ),
      ),
    );
  }
}

/// Offline fork: time as "00:07", or "1:02:03" from one hour.
String formatVideoClock(int totalSeconds) {
  final hours = totalSeconds ~/ 3600;
  final minutes = ((totalSeconds % 3600) ~/ 60).toString().padLeft(2, "0");
  final seconds = (totalSeconds % 60).toString().padLeft(2, "0");
  return hours > 0 ? "$hours:$minutes:$seconds" : "$minutes:$seconds";
}

const _kVideoControlSurface = Color(0xE6262626);
const kVideoPlayPauseKey = ValueKey("video_play_pause_pill");
const kVideoPillRowHeight = 40.0;
const kVideoPillRowGap = 4.0;

/// Offline fork: the control layout of the owner's reference gallery app.
/// A centred pill with the play/pause icon and "position / duration", a
/// round mute button on the right, and the seek bar below them.
class VideoPillControls extends StatelessWidget {
  final Widget seekBar;
  final bool isPlaying;
  final VoidCallback onPlayPause;
  final int elapsedSeconds;
  final int totalSeconds;
  final Widget muteButton;

  const VideoPillControls({
    required this.seekBar,
    required this.isPlaying,
    required this.onPlayPause,
    required this.elapsedSeconds,
    required this.totalSeconds,
    this.muteButton = const VideoMuteButton(),
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final safePadding = MediaQuery.paddingOf(context);
    final timeStyle = getEnteTextTheme(context).small.copyWith(
      color: textBaseDark,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final pill = GestureDetector(
      key: kVideoPlayPauseKey,
      behavior: HitTestBehavior.opaque,
      onTap: onPlayPause,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _kVideoControlSurface,
          borderRadius: BorderRadius.circular(kVideoPillRowHeight / 2),
        ),
        child: Padding(
          padding: const EdgeInsets.only(left: 12, right: 18),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: Colors.white,
                size: 26,
              ),
              const SizedBox(width: 8),
              Text(formatVideoClock(elapsedSeconds), style: timeStyle),
              Text(
                "  /  ${formatVideoClock(totalSeconds)}",
                style: timeStyle.copyWith(
                  color: textBaseDark.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(
        left: safePadding.left + 16,
        right: safePadding.right + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: kVideoPillRowHeight,
            child: Stack(
              alignment: Alignment.center,
              children: [
                pill,
                Align(
                  alignment: Alignment.centerRight,
                  child: Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                      color: _kVideoControlSurface,
                      shape: BoxShape.circle,
                    ),
                    child: muteButton,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: kVideoPillRowGap),
          SizedBox(height: kVideoProgressRowHeight, child: seekBar),
        ],
      ),
    );
  }
}
