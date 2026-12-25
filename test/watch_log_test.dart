import 'package:finamp/services/watch_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';

// The watch's log lines in Finamp's log (`watchLog`, `_logFromWatch`): each kept line once, as it was written, and a
// line Finamp's log level drops not formatted at all.
void main() {
  final lines = [
    {'l': 'fine', 't': 1700000000, 'm': 'asked\nfor a page'},
    {'l': 'info', 't': 1700000001.5, 'm': 'played'},
    {'l': 'warning', 't': 'not a time', 'm': 'failed'},
  ];
  String at(num seconds) => DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round()).toIso8601String();

  late List<LogRecord> records;
  late Level before;
  setUp(() {
    before = Logger.root.level;
    records = [];
    final sub = Logger('FinampWatch').onRecord.where((r) => r.loggerName == 'FinampWatch').listen(records.add);
    addTearDown(sub.cancel);
  });
  tearDown(() => Logger.root.level = before);

  test('without Verbose Logging, only info and warning lines, with the same text', () {
    Logger.root.level = Level.INFO;
    WatchHandler.logFromWatchForTest(lines);
    expect(records.map((r) => r.level), [Level.INFO, Level.WARNING]);
    expect(records.first.message, 'Watch ${at(1700000001.5)} played');
    expect(records.last.message, startsWith('Watch '));
    expect(records.last.message, endsWith(' failed'));
  });

  test('with Verbose Logging, every line once, control characters made spaces', () {
    Logger.root.level = Level.ALL;
    WatchHandler.logFromWatchForTest(lines);
    expect(records.map((r) => r.level), [Level.FINE, Level.INFO, Level.WARNING]);
    expect(records.first.message, 'Watch ${at(1700000000)} asked for a page');
  });
}
