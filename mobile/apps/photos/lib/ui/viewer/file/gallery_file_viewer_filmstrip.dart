import "dart:async";
import "dart:math";

import "package:ente_components/ente_components.dart" show fillDarkDark;
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:photos/core/constants.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/theme/colors.dart" show strokeFaintDark;
import "package:photos/ui/viewer/file/file_viewer_filmstrip.dart";
import "package:photos/ui/viewer/file/file_viewer_filmstrip_event.dart";
import "package:photos/ui/viewer/file/file_viewer_filmstrip_preview_layer.dart";
import "package:photos/ui/viewer/file/full_image_preload.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";

@immutable
class GalleryFileViewerFilmstripLayout {
  static const upperContentGap = 6.0;
  static const compact = GalleryFileViewerFilmstripLayout._(
    FileViewerFilmstripLayout.compact,
  );

  final FileViewerFilmstripLayout filmstrip;

  const GalleryFileViewerFilmstripLayout._(this.filmstrip);

  factory GalleryFileViewerFilmstripLayout.fromMediaQuery(
    MediaQueryData mediaQuery,
  ) {
    final viewPadding = mediaQuery.viewPadding;
    final availableSize = Size(
      max(0.0, mediaQuery.size.width - viewPadding.horizontal),
      max(0.0, mediaQuery.size.height - viewPadding.vertical),
    );
    return GalleryFileViewerFilmstripLayout._(
      FileViewerFilmstripLayout.forAvailableSize(availableSize),
    );
  }

  double get additionalBottomInset => filmstrip.height + upperContentGap;
}

bool shouldShowGalleryFileViewerFilmstrip({
  required bool isEnabled,
  required bool isMinimalistic,
  required bool isGuestView,
  required int itemCount,
}) => isEnabled && !isMinimalistic && !isGuestView && itemCount > 1;

class GalleryFileViewerFilmstripPreviewLayer extends StatelessWidget {
  final List<EnteFile> files;
  final ValueListenable<int?> previewIndex;

  const GalleryFileViewerFilmstripPreviewLayer({
    required this.files,
    required this.previewIndex,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return FileViewerFilmstripPreviewLayer(
      previewIndex: previewIndex,
      itemBuilder: (context, index) {
        if (index < 0 || index >= files.length) {
          return const SizedBox.shrink();
        }
        final file = files[index];
        return Stack(
          fit: StackFit.expand,
          children: [
            _GalleryFilmstripPreviewImage(key: ObjectKey(file), file: file),
            if (file.fileType == FileType.video)
              Center(
                child: Container(
                  width: 54,
                  height: 54,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.3),
                    shape: BoxShape.circle,
                    border: Border.all(color: strokeFaintDark, width: 1),
                  ),
                  child: const HugeIcon(
                    icon: HugeIcons.strokeRoundedPlay,
                    size: 32,
                    color: Colors.white,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class GalleryFileViewerFilmstripOverlay extends StatelessWidget {
  final List<EnteFile> files;
  final int selectedIndex;
  final double bottomControlsHeight;
  final int? Function(Key key) findChildIndexCallback;
  final ValueListenable<bool> enableFullScreenNotifier;
  final FileViewerFilmstripEventCallback onEvent;
  final GalleryFileViewerFilmstripLayout layout;

  const GalleryFileViewerFilmstripOverlay({
    required this.files,
    required this.selectedIndex,
    required this.bottomControlsHeight,
    required this.findChildIndexCallback,
    required this.enableFullScreenNotifier,
    required this.onEvent,
    required this.layout,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final safePadding = MediaQuery.paddingOf(context);
    return Positioned(
      left: safePadding.left,
      right: safePadding.right,
      bottom: safePadding.bottom + bottomControlsHeight,
      height: layout.filmstrip.height,
      child: ValueListenableBuilder<bool>(
        valueListenable: enableFullScreenNotifier,
        builder: (context, isFullScreen, child) => IgnorePointer(
          ignoring: isFullScreen,
          child: AnimatedOpacity(
            opacity: isFullScreen ? 0 : 1,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeInOut,
            child: child,
          ),
        ),
        child: FileViewerFilmstrip(
          layout: layout.filmstrip,
          itemCount: files.length,
          selectedIndex: selectedIndex,
          semanticLabel: context.strings.photoViewerFilmstripLabel,
          semanticValueBuilder: (current, total) => context.strings
              .photoViewerFilmstripPosition(current: current, total: total),
          itemKeyBuilder: (index) => ObjectKey(files[index]),
          findChildIndexCallback: findChildIndexCallback,
          itemBuilder: (context, index) {
            final file = files[index];
            return Stack(
              fit: StackFit.expand,
              children: [
                _GalleryFilmstripThumbnail(file: file, fit: BoxFit.cover),
                if (file.fileType == FileType.video)
                  Center(
                    child: Icon(
                      Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 14 * layout.filmstrip.scale,
                      shadows: const [
                        Shadow(color: Colors.black87, blurRadius: 3),
                      ],
                    ),
                  ),
              ],
            );
          },
          onEvent: onEvent,
        ),
      ),
    );
  }
}

class _GalleryFilmstripThumbnail extends StatelessWidget {
  final EnteFile file;
  final BoxFit fit;

  const _GalleryFilmstripThumbnail({required this.file, required this.fit});

  @override
  Widget build(BuildContext context) {
    return ThumbnailWidget(
      file,
      key: ObjectKey(file),
      rawThumbnail: true,
      placeholderColor: fillDarkDark,
      diskLoadDeferDuration: galleryThumbnailDiskLoadDeferDuration,
      serverLoadDeferDuration: galleryThumbnailServerLoadDeferDuration,
      shouldShowSyncStatus: false,
      shouldShowVideoOverlayIcon: false,
      shouldShowLivePhotoOverlay: false,
      fit: fit,
    );
  }
}

/// Offline fork: the full-screen picture that shows while the finger moves on
/// the filmstrip. The 256 px thumbnail shows at once. When the same file
/// stays in the centre for a short time, a screen-size picture replaces it.
class _GalleryFilmstripPreviewImage extends StatefulWidget {
  final EnteFile file;

  const _GalleryFilmstripPreviewImage({required this.file, super.key});

  @override
  State<_GalleryFilmstripPreviewImage> createState() =>
      _GalleryFilmstripPreviewImageState();
}

class _GalleryFilmstripPreviewImageState
    extends State<_GalleryFilmstripPreviewImage> {
  static const _settleTime = Duration(milliseconds: 60);
  static const _maxSide = 2048;

  static final _logger = Logger("FilmstripPreview");

  Timer? _timer;
  ImageProvider? _sharp;
  bool _hasFull = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_timer != null) return;
    final mediaQuery = MediaQuery.of(context);
    final side = min(
      _maxSide,
      (mediaQuery.size.longestSide * mediaQuery.devicePixelRatio).round(),
    );
    _timer = Timer(_settleTime, () => _load(side));
  }

  bool get _isHeic {
    final name = widget.file.displayName.toLowerCase();
    return name.endsWith(".heic") || name.endsWith(".heif");
  }

  Future<void> _load(int side) async {
    final watch = Stopwatch()..start();
    // The engine needs 0.7 to 0.8 s for a 12 MP HEIC (device log). For these
    // files the screen-size picture of the photo plugin starts at the same
    // time and shows until the full image is ready.
    final isHeic = _isHeic;
    if (isHeic) unawaited(_loadScreenSize(side, watch));
    try {
      // The full image, as the viewer page shows it: the page then finds it
      // decoded when the finger lifts.
      final full = await preloadFullImage(widget.file, context);
      if (!mounted) return;
      if (full != null) {
        _hasFull = true;
        setState(() => _sharp = full);
        _logger.info("Full image after ${watch.elapsedMilliseconds}ms");
        return;
      }
    } catch (_) {
      // The screen-size picture is the fallback.
    }
    // A video, a very large image or a file that needs a conversion.
    if (!isHeic) await _loadScreenSize(side, watch);
  }

  Future<void> _loadScreenSize(int side, Stopwatch watch) async {
    try {
      final data = await getThumbnailFromLocal(
        widget.file,
        size: side,
        quality: 90,
        cacheInMemory: false,
      );
      if (data == null || !mounted || _hasFull) return;
      final provider = MemoryImage(data);
      await precacheImage(provider, context);
      if (!mounted || _hasFull) return;
      setState(() => _sharp = provider);
      _logger.info(
        "Screen-size picture ($side px) after ${watch.elapsedMilliseconds}ms",
      );
    } catch (_) {
      // The thumbnail stays.
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _GalleryFilmstripThumbnail(file: widget.file, fit: BoxFit.contain),
        if (_sharp != null)
          Image(image: _sharp!, fit: BoxFit.contain, gaplessPlayback: true),
      ],
    );
  }
}
