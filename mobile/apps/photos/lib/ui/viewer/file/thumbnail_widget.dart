import "dart:async";
import "dart:math";
import "dart:typed_data";

import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:photos/core/cache/thumbnail_in_memory_cache.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/core/exceptions.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/file/extensions/file_props.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/module/download/file.dart';
import 'package:photos/module/download/thumbnail.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/ui/viewer/file/file_icons_widget.dart';
import 'package:photos/ui/viewer/file/native_thumbnail.dart';
import 'package:photos/ui/viewer/gallery/component/group/type.dart';
import 'package:photos/ui/viewer/gallery/state/gallery_context_state.dart';

class ThumbnailWidget extends StatefulWidget {
  final EnteFile file;
  final BoxFit fit;
  final Alignment alignment;

  final bool rawThumbnail;
  // Offline fork: no sync status exists; the flag is kept for the callers.
  final bool shouldShowSyncStatus;
  final bool shouldShowLivePhotoOverlay;
  final Duration? diskLoadDeferDuration;
  // Offline fork: no server thumbnail exists; the value is kept for the
  // callers.
  final Duration? serverLoadDeferDuration;
  final int thumbnailSize;
  final bool useRequestedThumbnailSizeForLocalCache;
  final bool useCachedThumbnailAsPlaceholder;
  final bool gaplessPlayback;
  // Offline fork: no owner avatar exists; the flag is kept for the callers.
  final bool shouldShowOwnerAvatar;
  // Offline fork: no favourite exists; the flag is kept for the callers.
  final Color? placeholderColor;

  final bool shouldShowVideoDuration;
  final bool shouldShowVideoOverlayIcon;

  ThumbnailWidget(
    this.file, {
    Key? key,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.rawThumbnail = false,
    this.shouldShowSyncStatus = true,
    this.shouldShowLivePhotoOverlay = false,
    this.shouldShowOwnerAvatar = false,
    this.diskLoadDeferDuration,
    this.serverLoadDeferDuration,
    this.thumbnailSize = thumbnailSmallSize,
    this.useRequestedThumbnailSizeForLocalCache = false,
    this.useCachedThumbnailAsPlaceholder = false,
    this.gaplessPlayback = false,
    this.placeholderColor,
    this.shouldShowVideoDuration = false,
    this.shouldShowVideoOverlayIcon = true,
  }) : super(key: key ?? Key(file.tag));

  @override
  State<ThumbnailWidget> createState() => _ThumbnailWidgetState();
}

class _ThumbnailWidgetState extends State<ThumbnailWidget> {
  static final _logger = Logger("ThumbnailWidget");
  bool _hasLoadedThumbnail = false;
  bool _isLoadingLocalThumbnail = false;
  bool _errorLoadingLocalThumbnail = false;
  ImageProvider? _imageProvider;
  int? optimizedImageHeight;
  int? optimizedImageWidth;
  String? _localThumbnailQueueTaskId;
  // Offline fork: the request for the picture from Android.
  NativeThumbnailRequest? _nativeRequest;
  static const _maxLocalThumbnailRetries = 8;

  int get _localCacheThumbnailSize {
    if (widget.useRequestedThumbnailSizeForLocalCache) {
      return widget.thumbnailSize;
    }
    return thumbnailSmallSize;
  }

  @override
  void initState() {
    super.initState();
    assignOptimizedImageDimensions();
  }

  @override
  void dispose() {
    _nativeRequest?.cancel();
    super.dispose();
    Future.delayed(const Duration(milliseconds: 10), () {
      if (!mounted && _localThumbnailQueueTaskId != null) {
        if (widget.thumbnailSize == thumbnailLargeSize) {
          largeLocalThumbnailQueue.removeTask(_localThumbnailQueueTaskId!);
        } else if (widget.thumbnailSize == thumbnailSmallSize) {
          smallLocalThumbnailQueue.removeTask(_localThumbnailQueueTaskId!);
        }
      }
    });
  }

  @override
  void didUpdateWidget(ThumbnailWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.file.generatedID != oldWidget.file.generatedID) {
      _reset();
    }
  }

  static final TaskQueue<String> smallLocalThumbnailQueue = _initSmallQueue();
  static final TaskQueue<String> largeLocalThumbnailQueue = _initLargeQueue();

  // Offline fork: 4 + 3 jobs (upstream 15 + 5). The photo_manager plugin has
  // one pool of 8 threads for all its calls; more jobs than threads only
  // makes every other plugin call wait.
  static TaskQueue<String> _initSmallQueue() {
    const maxConcurrent = 4;
    const timeoutSeconds = 60;
    const maxSize = 200;

    _logger.info(
      "Initializing Small Local Thumbnail Queue - "
      "MaxConcurrent: $maxConcurrent, Timeout: ${timeoutSeconds}s, MaxSize: $maxSize",
    );

    return TaskQueue<String>(
      maxConcurrentTasks: maxConcurrent,
      taskTimeout: const Duration(seconds: timeoutSeconds),
      maxQueueSize: maxSize,
    );
  }

  static TaskQueue<String> _initLargeQueue() {
    const maxConcurrent = 3;
    const timeoutSeconds = 60;
    const maxSize = 200;

    _logger.info(
      "Initializing Large Local Thumbnail Queue - "
      "MaxConcurrent: $maxConcurrent, Timeout: ${timeoutSeconds}s, MaxSize: $maxSize",
    );

    return TaskQueue<String>(
      maxConcurrentTasks: maxConcurrent,
      taskTimeout: const Duration(seconds: timeoutSeconds),
      maxQueueSize: maxSize,
    );
  }

  void assignOptimizedImageDimensions() {
    if (widget.file.width == 0 || widget.file.height == 0) {
      return;
    }
    if (widget.file.width < widget.file.height) {
      optimizedImageWidth = widget.thumbnailSize;
    } else {
      optimizedImageHeight = widget.thumbnailSize;
    }
  }

  @override
  Widget build(BuildContext context) {
    _loadLocalImage(context);
    Widget? image;
    if (_imageProvider != null) {
      image = Image(
        image: _imageProvider!,
        fit: widget.fit,
        alignment: widget.alignment,
        gaplessPlayback:
            widget.gaplessPlayback || widget.useCachedThumbnailAsPlaceholder,
      );
    }
    if (widget.rawThumbnail) {
      return image ?? ThumbnailPlaceHolder(color: widget.placeholderColor);
    }
    final galleryContext = GalleryContextState.of(context);
    // todo: [2ndJuly22] pref-review if the content Widget which depends on
    // thumbnail fetch logic should be part of separate stateFull widget.
    // If yes, parent thumbnail widget can be stateless
    Widget? content;
    if (image != null) {
      final List<Widget> contentChildren = [image];
      if (widget.file.fileType != FileType.video &&
          widget.shouldShowLivePhotoOverlay &&
          widget.file.isLiveOrMotionPhoto) {
        contentChildren.add(const LivePhotoOverlayIcon());
      }
      content = contentChildren.length == 1
          ? contentChildren.first
          : Stack(fit: StackFit.expand, children: contentChildren);
    }
    final List<Widget> viewChildren = [
      ThumbnailPlaceHolder(color: widget.placeholderColor),
      content ?? const SizedBox(),
    ];
    if (!widget.rawThumbnail && widget.file.fileType == FileType.video) {
      if (widget.shouldShowVideoDuration) {
        viewChildren.add(VideoOverlayDuration(duration: widget.file.duration));
      } else if (widget.shouldShowVideoOverlayIcon) {
        viewChildren.add(const VideoOverlayIcon());
      }
    }
    if (widget.file.isTrash) {
      viewChildren.add(TrashedFileOverlayText(widget.file.asTrashFile!));
    } else if (galleryContext?.type == GroupType.size) {
      viewChildren.add(FileSizeOverlayText(widget.file));
    } else if (widget.file.debugCaption != null) {
      viewChildren.add(FileOverlayText(widget.file.debugCaption!));
    }
    if (localSettings.showLocalIDOverThumbnails &&
        widget.file.localID != null) {
      viewChildren.add(
        Positioned(
          bottom: 4,
          left: 4,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            decoration: BoxDecoration(
              color: const Color.fromRGBO(0, 0, 0, 0.8),
              borderRadius: BorderRadius.circular(4),
            ),
            child: FittedBox(
              child: Text(
                "${widget.file.localID}",
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 8,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.expand,
      children: viewChildren,
    );
  }

  void _loadLocalImage(BuildContext context) {
    if (!_hasLoadedThumbnail &&
        !_errorLoadingLocalThumbnail &&
        !_isLoadingLocalThumbnail) {
      _isLoadingLocalThumbnail = true;
      if (_loadNativeThumbnail()) {
        return;
      }
      final cachedSmallThumbnail = ThumbnailInMemoryLruCache.get(
        widget.file,
        _localCacheThumbnailSize,
      );
      if (cachedSmallThumbnail != null) {
        final imageProvider = Image.memory(
          cachedSmallThumbnail,
          cacheHeight: optimizedImageHeight,
          cacheWidth: optimizedImageWidth,
        ).image;
        _cacheAndRender(imageProvider);
        return;
      }
      if (widget.useCachedThumbnailAsPlaceholder &&
          _localCacheThumbnailSize != thumbnailSmallSize) {
        final preview = ThumbnailInMemoryLruCache.get(
          widget.file,
          thumbnailSmallSize,
        );
        if (preview != null) {
          _imageProvider = Image.memory(
            preview,
            cacheWidth: optimizedImageWidth == null ? null : thumbnailSmallSize,
            cacheHeight: optimizedImageHeight == null
                ? null
                : thumbnailSmallSize,
          ).image;
        }
      }
      if (widget.diskLoadDeferDuration != null) {
        Future.delayed(widget.diskLoadDeferDuration!, () {
          if (mounted) {
            _getThumbnailFromDisk();
          }
        });
      } else {
        _getThumbnailFromDisk();
      }
    }
  }

  /// Offline fork: the picture from Android (`NativeThumbnailer.kt`). False
  /// when this file has none; the photo plugin then loads the thumbnail.
  ///
  /// A picture that is decoded in memory shows in this frame. For the others
  /// the queue starts the load at once, so there is no wait time here: a tile
  /// that leaves the screen cancels its request.
  bool _loadNativeThumbnail() {
    final native = NativeThumbnailImage.of(widget.file, widget.thumbnailSize);
    if (native == null) {
      return false;
    }
    if (native.isReady) {
      _imageProvider = native;
      _hasLoadedThumbnail = true;
      return true;
    }
    // The other size, when it is in memory, shows until this one is ready.
    _imageProvider ??= NativeThumbnailImage.readyFor(widget.file);
    _nativeRequest = NativeThumbnailQueue.request(native, (ok) {
      _nativeRequest = null;
      if (!mounted) return;
      setState(() {
        if (ok) {
          _imageProvider = native;
          _hasLoadedThumbnail = true;
        } else {
          // The next build goes to the photo plugin.
          _isLoadingLocalThumbnail = false;
        }
      });
    });
    return true;
  }

  Future _getThumbnailFromDisk() async {
    return _loadWithRetry()
        .then((thumbData) async {
          if (thumbData == null) {
            if (await doesLocalFileExist(widget.file) == false) {
              _logger.info("Deleting file " + widget.file.tag);
              await FilesDB.instance.deleteLocalFile(widget.file);
              Bus.instance.fire(
                LocalPhotosUpdatedEvent(
                  [widget.file],
                  type: EventType.deletedFromDevice,
                  source: "thumbFileDeleted",
                ),
              );
            }
            return;
          }

          if (mounted) {
            final imageProvider = Image.memory(
              thumbData,
              cacheHeight: optimizedImageHeight,
              cacheWidth: optimizedImageWidth,
            ).image;
            _cacheAndRender(imageProvider);
          }
          ThumbnailInMemoryLruCache.put(
            widget.file,
            thumbData,
            _localCacheThumbnailSize,
          );
        })
        .catchError((e) {
          _errorLoadingLocalThumbnail = true;
          if (e is WidgetUnmountedException) {
            _logger.fine(
              "Thumbnail loading cancelled: widget unmounted for localID: ${widget.file.localID}",
            );
          } else {
            _logger.warning(
              "Could not load thumbnail from disk for localID: ${widget.file.localID}",
              e,
            );
          }
        });
  }

  Future<Uint8List?> _loadWithRetry() async {
    int retryAttempts = 0;
    while (retryAttempts <= _maxLocalThumbnailRetries) {
      try {
        return await _getLocalThumbnailUsingHeapPriorityQueue();
      } catch (e) {
        if (e is! TaskQueueTimeoutException &&
            e is! TaskQueueOverflowException &&
            e is! TaskQueueCancelledException) {
          rethrow;
        }
        if (!mounted) {
          throw WidgetUnmountedException(
            "Thumbnail loading cancelled: widget unmounted",
          );
        }

        retryAttempts++;
        final backoff = Duration(
          milliseconds: 100 * pow(2, retryAttempts).toInt(),
        );
        if (retryAttempts <= _maxLocalThumbnailRetries) {
          _logger.warning(
            "Error getting local thumbnail for ${widget.file.displayName} (localID: ${widget.file.localID}) due to ${e.runtimeType}, retrying (attempt $retryAttempts) in ${backoff.inMilliseconds} ms",
            e,
          );
          await Future.delayed(backoff);
        } else {
          rethrow;
        }
      }
    }

    return null;
  }

  Future<Uint8List?> _getLocalThumbnailUsingHeapPriorityQueue() async {
    final localID = widget.file.localID;
    if (localID == null) {
      _logger.info(
        "Skipping local thumbnail load because localID is unavailable for ${widget.file.tag}",
      );
      return null;
    }

    final completer = Completer<Uint8List?>();

    late TaskQueue<String> relevantTaskQueue;
    if (widget.thumbnailSize == thumbnailLargeSize) {
      relevantTaskQueue = largeLocalThumbnailQueue;
      _localThumbnailQueueTaskId = [localID, "-large"].join();
    } else if (widget.thumbnailSize == thumbnailSmallSize) {
      relevantTaskQueue = smallLocalThumbnailQueue;
      _localThumbnailQueueTaskId = [localID, "-small"].join();
    } else {
      assert(false, "Invalid thumbnail size ${widget.thumbnailSize}");
      _logger.severe(
        "Invalid thumbnail size ${widget.thumbnailSize} for file ${widget.file.displayName}",
      );
    }

    await relevantTaskQueue.addTask(_localThumbnailQueueTaskId!, () async {
      late final Uint8List? thumbnailBytes;
      try {
        thumbnailBytes = await getThumbnailFromLocal(
          widget.file,
          size: widget.thumbnailSize,
        );
        completer.complete(thumbnailBytes);
      } catch (e) {
        completer.completeError(e);
      }
    });

    // Offline fork: when the same ID was in the queue already, the queue
    // drops this task and returns the future of the first one. Then nothing
    // completes this completer. The first task has put its result in the
    // memory cache, so this call returns without a plugin request.
    if (!completer.isCompleted) {
      try {
        completer.complete(
          await getThumbnailFromLocal(widget.file, size: widget.thumbnailSize),
        );
      } catch (e) {
        if (!completer.isCompleted) completer.completeError(e);
      }
    }

    return completer.future;
  }

  void _cacheAndRender(ImageProvider<Object> imageProvider) {
    if (mounted) {
      setState(() {
        _imageProvider = imageProvider;
        _hasLoadedThumbnail = true;
      });
      precacheImage(imageProvider, context);
    }
  }

  void _reset() {
    _nativeRequest?.cancel();
    _nativeRequest = null;
    _hasLoadedThumbnail = false;
    _isLoadingLocalThumbnail = false;
    _errorLoadingLocalThumbnail = false;
    _imageProvider = null;
  }
}
