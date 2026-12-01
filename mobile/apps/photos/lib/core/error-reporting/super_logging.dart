import 'dart:async';
import 'dart:collection';
import 'dart:core';
import 'dart:io';

import "package:ente_pure_utils/ente_pure_utils.dart";
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photos/models/typedefs.dart';
import 'package:photos/offline_fork.dart';
import "package:photos/utils/device_info.dart";
import "package:photos/utils/ram_check_util.dart";

extension SuperString on String {
  Iterable<String> chunked(int chunkSize) sync* {
    var start = 0;

    while (true) {
      final stop = start + chunkSize;
      if (stop > length) break;
      yield substring(start, stop);
      start = stop;
    }

    if (start < length) {
      yield substring(start);
    }
  }
}

extension SuperLogRecord on LogRecord {
  String toPrettyString([String? extraLines, bool inIsolate = false]) {
    final header =
        "[$loggerName${inIsolate ? " (in isolate)" : ""}] [$level] [$time]";

    var msg = "$header $message";

    if (error != null) {
      msg += "\n⤷ type: ${error.runtimeType}\n⤷ error: $error";
    }
    if (stackTrace != null) {
      msg += "\n⤷ trace: $stackTrace";
    }

    for (var line in extraLines?.split('\n') ?? []) {
      msg += '\n$header $line';
    }

    return msg;
  }
}

class LogConfig {
  // Null disables file logging; empty uses the default directory.
  String? logDirPath;

  int maxLogFiles;

  bool enableInDebugMode;

  FutureOrVoidCallback? body;

  DateFormat? dateFmt;

  String prefix;

  LogConfig({
    this.logDirPath,
    this.maxLogFiles = 10,
    this.enableInDebugMode = false,
    this.body,
    this.dateFmt,
    this.prefix = "",
  }) {
    dateFmt ??= DateFormat("y-M-d");
  }
}

class SuperLogging {
  static final $ = Logger('ente_logging');

  static final String _loggerPrefixDefine = const String.fromEnvironment(
    'ENTE_LOGGER_PREFIX',
  ).trim().toLowerCase();

  static late LogConfig config;

  static bool _isRootLogListenerRegistered = false;

  static Future<void> main([LogConfig? appConfig]) async {
    appConfig ??= LogConfig();
    SuperLogging.config = appConfig;

    WidgetsFlutterBinding.ensureInitialized();

    appVersion ??= await getAppVersion();

    // Offline fork: there is no crash reporting (Sentry is removed). The log
    // goes to the log file, and to the console in debug or logcat builds.
    final enable = appConfig.enableInDebugMode || kReleaseMode;
    fileIsEnabled = enable && appConfig.logDirPath != null;

    if (fileIsEnabled) {
      await setupLogDir();
    }

    Logger.root.level = rootLoggerLevel;
    EnteWatch.setLogLevel(_terminalLoggerLevel);
    if (!_isRootLogListenerRegistered) {
      Logger.root.onRecord.listen(onLogRecord);
      _isRootLogListenerRegistered = true;
    }

    if (!enable) {
      $.info("detected debug mode; file logging disabled.");
    }
    if (fileIsEnabled) {
      $.info("log file for today: $logFile with prefix ${appConfig.prefix}");
    }

    unawaited(
      getDeviceInfo().then((info) {
        $.info("Device Info: $info");
      }),
    );

    unawaited(
      checkDeviceTotalRAM().then((ram) {
        if (ram != null) $.info("Device RAM: ${ram}MB");
      }),
    );

    if (appConfig.body == null) return;

    if (kDebugMode) {
      // Keep debug-only until we're sure this doesn't cause regressions.
      await _runWithUnhandledErrorLogging(appConfig.body!);
    } else {
      await appConfig.body!();
    }
  }

  static Future<void> _runWithUnhandledErrorLogging(
    FutureOrVoidCallback body,
  ) async {
    final previousFlutterError = FlutterError.onError;
    FlutterError.onError = (details) {
      previousFlutterError?.call(details);
      $.severe("Unhandled Flutter error", details.exception, details.stack);
    };
    WidgetsBinding.instance.platformDispatcher.onError =
        (Object error, StackTrace stack) {
          $.severe("Unhandled platform error", error, stack);
          return false;
        };

    await runZonedGuarded(() async => body(), (Object error, StackTrace stack) {
      $.severe("Unhandled zone error", error, stack);
    });
  }

  static String _lastExtraLines = '';

  static const Level rootLoggerLevel = kDebugMode ? Level.ALL : Level.INFO;

  static const _logLevelDefine = String.fromEnvironment('ENTE_LOG_LEVEL');

  static final Level _terminalLoggerLevel = _levelFromEnv(
    _logLevelDefine,
    rootLoggerLevel,
  );

  static Level _levelFromEnv(String value, Level fallback) {
    final levelName = value.trim().toLowerCase();
    return Level.LEVELS.firstWhere(
      (level) => level.name.toLowerCase() == levelName,
      orElse: () => fallback,
    );
  }

  static bool shouldPrintLogRecord(LogRecord rec) {
    final matchesPrefix =
        _loggerPrefixDefine.isEmpty ||
        rec.loggerName.toLowerCase().startsWith(_loggerPrefixDefine);
    return matchesPrefix && rec.level.value >= _terminalLoggerLevel.value;
  }

  static Future onLogRecord(LogRecord rec) async {
    String? extraLines = "app version: '$appVersion'\n";
    if (extraLines != _lastExtraLines) {
      _lastExtraLines = extraLines;
    } else {
      extraLines = null;
    }

    final str = (config.prefix) + " " + rec.toPrettyString(extraLines);

    if (shouldPrintLogRecord(rec)) {
      printLog(str);
    }

    saveLogString(str, rec.error, rec: rec);
  }

  // Offline fork: `error`, `rec` and `stackTrace` fed the crash reporter.
  // They are unused now; the signature stays for the isolate log sink.
  static void saveLogString(
    String str,
    Object? error, {
    LogRecord? rec,
    StackTrace? stackTrace,
  }) {
    if (fileIsEnabled) {
      fileQueueEntries.add(str + '\n');
      if (fileQueueEntries.length == 1) {
        flushQueue();
      }
    }
  }

  static final Queue<String> fileQueueEntries = Queue();
  static bool isFlushing = false;

  static void flushQueue() async {
    if (isFlushing || logFile == null) {
      return;
    }
    isFlushing = true;
    // Offline fork: all queued lines in one write, and no fsync. Upstream
    // made one open, append and fsync for each line. Without the fsync the
    // lines still reach the file when the app crashes; only a loss of power
    // can lose the last lines.
    final buffer = StringBuffer();
    while (fileQueueEntries.isNotEmpty) {
      buffer.write(fileQueueEntries.removeFirst());
    }
    try {
      await logFile!.writeAsString(buffer.toString(), mode: FileMode.append);
    } finally {
      isFlushing = false;
    }
    if (fileQueueEntries.isNotEmpty) {
      flushQueue();
    }
  }

  // Chunk long logs to avoid truncation.
  // https://github.com/flutter/flutter/issues/22665
  static var logChunkSize = 800;

  static void printLog(String text) {
    // Offline fork: `--dart-define=OFFLINE_FORK_LOGCAT=true` also prints the
    // log in release builds, so `adb logcat` can read it on a test device.
    if (kDebugMode || kOfflineLogToConsole) {
      // ignore: avoid_print
      text.chunked(logChunkSize).forEach(print);
    }
  }

  static File? logFile;

  static bool fileIsEnabled = false;

  static Future<void> setupLogDir() async {
    var dirPath = config.logDirPath;

    if (dirPath == null || dirPath.isEmpty) {
      final root = await getExternalStorageDirectory();
      dirPath = '${root!.path}/logs';
    }

    final dir = Directory(dirPath);
    await dir.create(recursive: true);

    final files = <File>[];
    final dates = <File, DateTime>{};

    await for (final file in dir.list()) {
      try {
        final date = config.dateFmt!.parse(basename(file.path));
        dates[file as File] = date;
        files.add(file);
      } on FormatException catch (_) {}
    }
    final nowTime = DateTime.now();

    if (files.length > config.maxLogFiles) {
      files.sort(
        (a, b) => (dates[a] ?? nowTime).compareTo((dates[b] ?? nowTime)),
      );

      final extra = files.length - config.maxLogFiles;
      final toDelete = files.sublist(0, extra);

      for (final file in toDelete) {
        try {
          $.fine("deleting log file ${file.path}");
          await file.delete();
        } catch (_) {}
      }
    }

    logFile = File("$dirPath/${config.dateFmt!.format(DateTime.now())}.log");
  }

  static String? appVersion;

  static Future<String> getAppVersion() async {
    final pkgInfo = await PackageInfo.fromPlatform();
    return "${pkgInfo.version}+${pkgInfo.buildNumber}";
  }
}
