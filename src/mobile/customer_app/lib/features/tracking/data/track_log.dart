import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../../core/logging/remote_logger.dart';

/// Step-by-step breadcrumbs for the Track Booking screen, shipped through
/// [RemoteLogger] so a problem on a real phone can be followed without a
/// debugger.
///
/// Every line is prefixed `[Track b=<booking id> t=<trace>]` where the trace is
/// a short id that changes each time the screen is opened, so the lines from
/// one visit can be pulled out of the log in order. The last line written
/// before a native crash is the step it died on.
///
/// Never log personal data here: no addresses, coordinates, names, phone
/// numbers, tokens or payload values. Booking ids, status names, counts,
/// timings and exception types are fine.
class TrackLog {
  TrackLog._();

  static const String _source = 'Tracking';

  static String _bookingId = '-';
  static String _trace = '------';
  static String? _lastLine;
  static DateTime? _lastAt;

  /// The most recent step, for attaching to an error report. Null once it is
  /// older than [maxAge] (a stale breadcrumb would mislead).
  static String? lastStep({Duration maxAge = const Duration(seconds: 60)}) {
    final at = _lastAt;
    if (at == null || DateTime.now().difference(at) > maxAge) return null;
    return _lastLine;
  }

  /// A Track button was tapped (before the screen exists), so a crash while
  /// the screen is being built still leaves a line.
  static void tapped(String bookingId, String from, {String? status}) {
    _bookingId = bookingId;
    _trace = _newTrace();
    _tappedAt = DateTime.now();
    _changedValues.clear();
    step('track tapped from=$from${status == null ? '' : ' status=$status'}');
  }

  static DateTime? _tappedAt;
  static final Map<String, String> _changedValues = {};

  /// Logs [message] only when it differs from the last one logged under [key].
  /// For lines written from `build`, which runs on every redraw.
  static void changed(String key, String message) {
    if (_changedValues[key] == message) return;
    _changedValues[key] = message;
    step(message);
  }

  /// Marks the start of a tracking visit and logs the environment once.
  static void begin(String bookingId, {String? extra}) {
    // Keep the trace started by the tap that opened this screen, so the whole
    // visit (tap -> screen) reads as one sequence.
    final tapped = _tappedAt;
    final fromTap =
        tapped != null &&
        _bookingId == bookingId &&
        DateTime.now().difference(tapped) < const Duration(seconds: 15);
    if (!fromTap) {
      _bookingId = bookingId;
      _trace = _newTrace();
      _changedValues.clear();
    }
    step('opened${extra == null ? '' : ' $extra'}');
    _logEnvironment();
  }

  static void step(String message) => _write('info', message);

  static void warn(String message) => _write('warning', message);

  /// Logs a caught error with its type, a trimmed message and the top of the
  /// stack, so it can be located without shipping a full trace.
  static void error(String where, Object error, [StackTrace? stack]) {
    var msg = error.toString().replaceAll('\n', ' ');
    if (msg.length > 220) msg = '${msg.substring(0, 220)}…';
    final frames = stack == null ? '' : ' @ ${_topFrames(stack)}';
    _write('error', '$where failed: ${error.runtimeType}: $msg$frames');
  }

  /// Runs [body], logging how long it took and any error, then rethrowing.
  static Future<T> timed<T>(String label, Future<T> Function() body) async {
    final sw = Stopwatch()..start();
    try {
      final result = await body();
      step('$label ok in ${sw.elapsedMilliseconds}ms');
      return result;
    } catch (e, s) {
      error('$label (after ${sw.elapsedMilliseconds}ms)', e, s);
      rethrow;
    }
  }

  static void _write(String level, String message) {
    // Skip an identical line repeated within a few seconds (rebuilds, polls).
    final now = DateTime.now();
    final line = '[Track b=$_bookingId t=$_trace] $message';
    if (line == _lastLine &&
        _lastAt != null &&
        now.difference(_lastAt!) < const Duration(seconds: 5)) {
      return;
    }
    _lastLine = line;
    _lastAt = now;
    switch (level) {
      case 'error':
        RemoteLogger.error(_source, line);
      case 'warning':
        RemoteLogger.warn(_source, line);
      default:
        RemoteLogger.info(_source, line);
    }
  }

  static bool _envLogged = false;

  /// App version, OS and display settings, once per app run: the first things
  /// to check when a crash only happens on some phones.
  static Future<void> _logEnvironment() async {
    if (_envLogged) return;
    _envLogged = true;
    try {
      final info = await PackageInfo.fromPlatform();
      final mode = kReleaseMode
          ? 'release'
          : kProfileMode
          ? 'profile'
          : 'debug';
      final os = kIsWeb ? 'web' : Platform.operatingSystemVersion;
      step('env app=${info.version}+${info.buildNumber} mode=$mode os="$os"');
    } catch (_) {
      // Diagnostics only.
    }
  }

  static String _topFrames(StackTrace stack) {
    final lines = stack
        .toString()
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .take(3)
        .map((l) => l.length > 90 ? '${l.substring(0, 90)}…' : l);
    return lines.join(' | ');
  }

  static String _newTrace() {
    const chars = 'abcdefghjkmnpqrstuvwxyz23456789';
    final t = DateTime.now().microsecondsSinceEpoch;
    var n = t;
    final b = StringBuffer();
    for (var i = 0; i < 6; i++) {
      b.write(chars[n % chars.length]);
      n ~/= chars.length;
    }
    return b.toString();
  }
}
