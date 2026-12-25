import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Verifies that Swift, Dart, and watch_protocol.md declare the same requests and pushes.
const _helper = 'lib/services/watch_helper.dart';
const _protocol = 'lib/services/watch_protocol.md';
const _watchApp = 'ios/FinampWatch Watch App';
const _bridge = 'ios/Runner/WatchBridge.swift';

Set<String> _names(String text, String pattern) =>
    RegExp(pattern, multiLine: true).allMatches(text).map((match) => match.group(1)!).toSet();

String _between(String text, String start, String end) {
  final from = text.indexOf(start);
  if (from == -1) throw StateError('missing "$start"');
  final to = text.indexOf(end, from + start.length);
  return text.substring(from, to == -1 ? text.length : to);
}

void main() {
  final helper = [
    File(_helper),
    ...Directory('lib/services/watch').listSync().whereType<File>().where((f) => f.path.endsWith('.dart')),
  ].map((f) => f.readAsStringSync()).join('\n');
  final protocol = File(_protocol).readAsStringSync();
  // Every watch source: each feature's requests are in its own folder (`Features/<Name>/`).
  final watch = Directory(_watchApp)
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.swift'))
      .map((f) => f.readAsStringSync())
      .join('\n');
  final bridge = File(_bridge).readAsStringSync();

  // The core's request table and each feature's (`requests:` in its `_WatchFeature`), top-level entries only.
  final core = _between(helper, 'final Map<String, _WatchRequest> _coreRequests = {', '\n};');
  final features = RegExp(r'^  requests: \{\n(.*?)^  \},|requests: \{([^\n]*)\}', multiLine: true, dotAll: true)
      .allMatches(helper)
      // A table the formatter keeps on one line lists its entries one per line here, as a longer table has them.
      .map((match) => match.group(1) ?? match.group(2)!.replaceAll(RegExp(r",\s*"), "\n"))
      .join('\n');
  final handled = {..._names(core, r"^  '(\w+)':"), ..._names(features, r"^(?:    )?'(\w+)':")}
    ..remove('watchState'); // iOS's own query
  final answeredNatively = _names(bridge, r'method == "(\w+)"');
  final sent = _names(watch, r'request\("(\w+)"');
  final documentedRequests = _names(_between(protocol, '## Requests', '## Pushes'), r'^\| `(\w+)` \|');

  // The bridge's own pushes too (`systemVolume`, read on the iPhone without Flutter).
  final bridgePushed = _names(bridge, r'push\(key: "(\w+)"');
  final pushed = _names(helper, r"_pushIfChanged\('(\w+)'")
    ..addAll(_names(helper, r"invokeMethod\('(nowPlaying)'"))
    ..addAll(bridgePushed);
  // Watch Mode's own Artists switch is applied under its own key; the phone never pushes one.
  final applied = _names(watch, r'values\["(\w+)"\]')..remove('albumArtists');
  final relayed = _names(bridge, r'"(\w+)" where call\.arguments is')..addAll(bridgePushed); // what iOS sends the watch
  final documentedPushes = _names(_between(protocol, '## Pushes', '## Flutter'), r'^\| `(\w+)` \|');

  test('every request the watch sends is answered on the phone', () {
    expect(sent.difference(handled.union(answeredNatively)), isEmpty);
  });

  test('the phone answers no request the watch never sends', () {
    expect(handled.difference(sent), isEmpty);
  });

  // The bridge's own calls into Finamp (and Finamp's into it) are refused when a watch message names them: one of them
  // answers with the server's login header, which must never reach the watch.
  test('every call the bridge itself makes into Finamp is refused from the watch', () {
    final refused = _names(_between(bridge, 'static let ownCalls: Set<String> = [', ']'), r'"(\w+)"');
    final ownCalls = _names(bridge, r'invokeMethod\("(\w+)"').difference(sent)
      ..addAll(_names(bridge, r'^\s*case "(\w+)":'));
    expect(ownCalls.difference(refused), isEmpty);
    expect(refused, contains('watchFileAccess'));
  });

  test('watch_protocol.md lists exactly the requests the watch sends', () {
    expect(documentedRequests, equals(sent));
  });

  test('the phone pushes exactly what iOS forwards and the watch applies, as documented', () {
    expect(relayed, equals(pushed));
    expect(applied, equals(pushed));
    expect(documentedPushes, equals(pushed));
  });
}
