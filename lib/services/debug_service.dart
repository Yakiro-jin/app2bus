import 'package:flutter/foundation.dart';

enum DebugLevel { info, success, warning, error, socket }

class DebugEntry {
  final DateTime timestamp;
  final DebugLevel level;
  final String tag;
  final String message;

  DebugEntry({required this.level, required this.tag, required this.message})
    : timestamp = DateTime.now();

  String get levelLabel {
    switch (level) {
      case DebugLevel.info:
        return 'INFO';
      case DebugLevel.success:
        return 'OK  ';
      case DebugLevel.warning:
        return 'WARN';
      case DebugLevel.error:
        return 'ERR ';
      case DebugLevel.socket:
        return 'SOCK';
    }
  }
}

class DebugService extends ChangeNotifier {
  static final DebugService _instance = DebugService._internal();
  factory DebugService() => _instance;
  DebugService._internal();
  static DebugService get instance => _instance;

  final List<DebugEntry> _entries = [];
  static const int _maxEntries = 500;
  List<DebugEntry> get entries => List.unmodifiable(_entries);

  void log(
    String message, {
    DebugLevel level = DebugLevel.info,
    String tag = 'APP',
  }) {
    final entry = DebugEntry(level: level, tag: tag, message: message);
    _entries.add(entry);
    if (_entries.length > _maxEntries) _entries.removeAt(0);
    debugPrint('[${entry.levelLabel}][${entry.tag}] ${entry.message}');
    notifyListeners();
  }

  void info(String msg, {String tag = 'APP'}) =>
      log(msg, level: DebugLevel.info, tag: tag);
  void success(String msg, {String tag = 'APP'}) =>
      log(msg, level: DebugLevel.success, tag: tag);
  void warning(String msg, {String tag = 'APP'}) =>
      log(msg, level: DebugLevel.warning, tag: tag);
  void error(String msg, {String tag = 'APP'}) =>
      log(msg, level: DebugLevel.error, tag: tag);
  void socket(String msg, {String tag = 'SOCKET'}) =>
      log(msg, level: DebugLevel.socket, tag: tag);

  void clear() {
    _entries.clear();
    notifyListeners();
  }
}
