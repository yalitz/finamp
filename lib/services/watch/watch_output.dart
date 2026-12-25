part of '../watch_helper.dart';

// The Output sheet: where the sound goes (the iPhone, headphones, AirPlay), followed while it's open.
final _outputFeature = _WatchFeature(
  requests: {'output': (_) => _output()},
  follow: (_) {
    unawaited(_pushOutputRoute());
    return [
      // The Output sheet follows the route while it's open (headphones connected or removed, AirPlay chosen).
      AVAudioSession().routeChangeStream.listen((_) => _pushOutputRoute()).cancel,
    ];
  },
);

// iOS can fail to report the route; the sheet then keeps the last one rather than the error going unhandled.
Future<void> _pushOutputRoute() async {
  try {
    _pushIfChanged('outputRoute', await _outputRoute());
  } catch (error) {
    _logger.warning("Watch output route unavailable: $error");
  }
}

Future<Map<String, Object>> _output() async {
  return {...await _outputRoute(), 'volume': FinampSettingsHelper.finampSettings.currentVolume};
}

Future<Map<String, Object>> _outputRoute() async {
  final outputs = (await AVAudioSession().currentRoute).outputs;
  return {
    'route': outputs.map((port) => port.portName).join(" + "),
    'routeType': outputs.firstOrNull?.portType.name ?? "",
  };
}
