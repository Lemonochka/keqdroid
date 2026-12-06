import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../core/app_logger.dart';
import '../models/app_internals.dart';
import '../utils/off_ui_isolate.dart';
import 'app_internals_service.dart';
import 'debug_log_service.dart';

enum AppLogSource { app, native }

enum LogLevel { debug, info, warn, error }

class LogEntry {
  const LogEntry(this.level, this.text);

  final LogLevel level;
  final String text;

  bool get isProblem => level == LogLevel.warn || level == LogLevel.error;
}

class AppLogService {
  AppLogService._();

  static const _channel = MethodChannel('keqdroid_vpn_channel');

  static List<AppLogSource> get sources => [
    AppLogSource.app,
    if (Platform.isAndroid) AppLogSource.native,
  ];

  static const _offThreadMinChars = 32 * 1024;

  static Future<List<LogEntry>> read(AppLogSource source) async =>
      parseAsync(source, await readRaw(source));

  static Future<String> readRaw(AppLogSource source) async {
    try {
      return switch (source) {
        AppLogSource.app => await AppLogger.instance.readFileLog(),
        AppLogSource.native =>
          await _channel.invokeMethod<String>('getNativeLog') ?? '',
      };
    } catch (_) {
      return '';
    }
  }

  static Future<List<LogEntry>> parseAsync(
    AppLogSource source,
    String text,
  ) async {
    if (text.length < _offThreadMinChars) return parse(source, text);
    return OffUiIsolate.run(
      _parseIsolate,
      (source: source, text: text),
      debugName: 'parseAppLog',
    );
  }

  static List<LogEntry> _parseIsolate(
    ({AppLogSource source, String text}) input,
  ) => parse(input.source, input.text);

  static final _head = RegExp(
    r'^\d{4}-\d{2}-\d{2}T\S+ \[(DEBUG|INFO|WARN|ERROR)\] ',
  );

  static List<LogEntry> parse(AppLogSource source, String text) {
    final lines = const LineSplitter().convert(text);
    final entries = <LogEntry>[];
    for (final line in lines) {
      final head = _head.firstMatch(line);
      if (head != null) {
        entries.add(LogEntry(_levels[head.group(1)]!, line));
      } else if (entries.isNotEmpty) {
        final last = entries.removeLast();
        entries.add(LogEntry(last.level, '${last.text}\n$line'));
      } else if (line.trim().isNotEmpty) {
        entries.add(LogEntry(LogLevel.info, line));
      }
    }
    return entries;
  }

  static const _levels = {
    'DEBUG': LogLevel.debug,
    'INFO': LogLevel.info,
    'WARN': LogLevel.warn,
    'ERROR': LogLevel.error,
  };

  // null: все записи, что отдало чтение
  static Future<String> bundle({int? tailEntries = 300}) async {
    final out = StringBuffer('# keqdroid log\n');
    for (final source in sources) {
      final entries = await read(source);
      final tail = tailEntries != null && entries.length > tailEntries
          ? entries.sublist(entries.length - tailEntries)
          : entries;
      out
        ..writeln()
        ..writeln('## ${source.name}');
      for (final entry in tail) {
        out.writeln(entry.text);
      }
    }
    final core = await _coreTail(tailEntries ?? 300);
    if (core.isNotEmpty) {
      out
        ..writeln()
        ..writeln('## core')
        ..writeln(core);
    }
    final exits = await processExits();
    if (exits.isNotEmpty) {
      out
        ..writeln()
        ..writeln('## process exits')
        ..write(AppInternalsService.exitLines(exits));
    }
    return out.toString();
  }

  static Future<File> writeBundleFile(Directory dir, {DateTime? now}) async {
    final at = now ?? DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final name =
        'keqdroid-log-${at.year}-${two(at.month)}-${two(at.day)}'
        '-${two(at.hour)}${two(at.minute)}.txt';
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    await file.writeAsString(await bundle(tailEntries: null), flush: true);
    return file;
  }

  static Future<List<ProcessExit>> processExits() =>
      AppInternalsService.processExits();

  static Future<String> _coreTail(int lines) async {
    try {
      return (await DebugLogService.getXrayLogs(maxLines: lines)).trim();
    } catch (_) {
      return '';
    }
  }
}
