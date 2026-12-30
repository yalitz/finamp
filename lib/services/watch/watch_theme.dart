part of '../watch_helper.dart';

// An item's cover theme as Finamp draws it in dark theme, whatever the phone's own theme is, because the watch is
// always dark. Finamp's theme providers declare no dependencies, so a child container that overrides only the
// brightness would still read the root's themes, made for the phone's brightness. The child therefore also creates the
// one theme provider that reads the brightness, `finampThemeFromImageProvider`, for this item's cover. That is
// everything `finampThemeProvider` does besides finding the cover (`lib/services/theme_provider.dart`, `finampTheme`).
// The cover's palette is
// cached by Finamp under its blurhash, so with the cover known only the cheap scheme step is repeated.
class WatchDarkTheme {
  WatchDarkTheme(ThemeInfo info, this._onChange) {
    _image = _root.listen(themeImageProvider(info), (_, image) => _use(image.colorRequest), fireImmediately: true);
  }

  final void Function(ColorScheme scheme) _onChange;
  late final ProviderSubscription<FinampThemeImage> _image;
  ThemeColorRequest? _request;
  ProviderContainer? _child;
  ProviderSubscription<ColorScheme>? _scheme;

  static ProviderContainer get _root => GetIt.instance<ProviderContainer>();

  // The current scheme, grey until the cover is analysed. Finamp's stored theme of the cover when there is one: it is
  // at Finamp's normal contrast as the watch's other colours (`_watchHighContrast`), where Finamp's provider would follow
  // the iPhone's "Use High Contrast Colors" (Finamp stores the theme before delivering its full-quality scheme).
  ColorScheme get scheme => _preferStored(_scheme!.read());

  ColorScheme _preferStored(ColorScheme fromFinamp) => _storedScheme(_request?.blurHash, _stored) ?? fromFinamp;
  // The stored theme's scheme, made once per stored theme (`_storedScheme`).
  final _stored = _ArtworkTheme();

  // Finamp analysed the full picture (the player's request), not its BlurHash preview.
  bool get fullQuality => _request?.fullQuality ?? false;

  // Finamp's cover changed, as when its full picture arrives, so its theme is made again for the new request.
  void _use(ThemeColorRequest request) {
    if (request == _request) return;
    final first = _request == null;
    _request = request;
    _scheme?.close();
    _child?.dispose();
    final child = _child = ProviderContainer(
      parent: _root,
      overrides: [
        // Finamp: `lib/services/widget_bindings_observer_provider.dart`, `brightnessProvider`
        brightnessProvider.overrideWith((ref) => ui.Brightness.dark),
        finampThemeFromImageProvider(request).overrideWith(FinampThemeFromImage.new),
      ],
    );
    final scheme = _scheme = child.listen(
      finampThemeFromImageProvider(request),
      (_, scheme) => _onChange(_preferStored(scheme)),
    );
    if (!first) _onChange(_preferStored(scheme.read()));
  }

  void close() {
    _image.close();
    _scheme?.close();
    _child?.dispose();
  }
}

// File leases belong to one image identity. Only the theme can be shared by
// distinct image keys with the same BlurHash (`lib/services/theme_provider.dart`, `FinampThemeFromImage.build`).
class _ArtworkPair {
  final files = <int, Future<_Cover?>>{};
  String? blurHash;
  var theme = _ArtworkTheme();
}

class _ArtworkTheme {
  RawThemeResult? storedKey;
  ColorScheme? stored;
  Map<String, Object>? colors;
  // The BlurHash's palette being made.
  Future<Map<String, Object>?>? standIn;

  // Finamp's own full-quality theme (`'final': true`) is never replaced by a stand-in.
  void accept(Map<String, Object> incoming) {
    if (incoming['final'] != true && colors?['final'] == true) return;
    colors = incoming;
  }
}

// A stored player theme needs only the cover's BlurHash. Read it before looking for a file so the menu
// also has its colours when the server is out of reach. Watch analysis never writes to CachedThemes: that box holds
// only Finamp's own full-resolution player themes.
// Finamp: `lib/services/theme_provider.dart`, `FinampThemeFromImage._getImageTheme`
ColorScheme? _storedScheme(String? blurHash, [_ArtworkTheme? theme]) {
  if (blurHash == null || !Hive.isBoxOpen('CachedThemes')) return null;
  final raw = Hive.box<RawThemeResult>('CachedThemes').get(blurHash);
  if (raw == null) return null;
  // A whole album's tracks share a hash. Build its Material scheme just once, even on a long queue page. Always at
  // Finamp's normal contrast: the watch's own High Contrast only darkens Playback's cover.
  if (theme == null) return colorSchemeFromRawTheme(raw, ui.Brightness.dark, highContrast: _watchHighContrast);
  if (theme.storedKey == raw) return theme.stored;
  theme.storedKey = raw;
  return theme.stored = colorSchemeFromRawTheme(raw, ui.Brightness.dark, highContrast: _watchHighContrast);
}

// The stand-in colours: Finamp's palette scoring on the cover's 32-pixel BlurHash (as Finamp's own preview theme,
// `lib/services/theme_provider.dart`, `themeImage`), in a worker so it never waits on the image pipeline. Shown only
// until Finamp's own
// full-quality theme of the cover arrives (`WatchHandler.watchArtworkEntry`).
const _blurHashSide = 32;

// The phone makes the watch's colours at Finamp's normal contrast, ignoring Finamp's "Use High Contrast Colors"
// setting so iPhone preferences do not alter the watch.
const _watchHighContrast = false;

// Each stand-in is its own worker; an uncached page asks for many at once (up to 100 rows), so a few run at a time.
final _hashSchemeSlots = _WorkerSlots(3);

Future<ColorScheme?> _hashScheme(String blurHash, String label) async {
  try {
    final palette = await _hashSchemeSlots.run(
      () => Isolate.run(() async {
        final pixels = await optimizedBlurHashDecode(blurHash: blurHash, width: _blurHashSide, height: _blurHashSide);
        return PaletteGenerator.fromByteData(
          EncodedImage(ByteData.sublistView(pixels), width: _blurHashSide, height: _blurHashSide),
          useIsolate: false,
        );
      }),
    );
    return _darkSchemeFromPalette(palette);
  } catch (e) {
    _logger.warning("$label: BlurHash stand-in failed", e);
    return null;
  }
}

// The cover's full-quality theme without the GPU (iOS blocks it while Finamp is in the background): the full cover file
// decoded on the CPU in a worker, shrunk to at most 512 px on its longer side, then Finamp's `PaletteGenerator` and
// scoring (`rawThemeFromPalette`). 512 px keeps small highlights (unlike the BlurHash) at a fraction of the memory and
// time of the full picture, so a backgrounded Finamp isn't killed for it. Finamp's player analyses the full picture, so
// this is very close to Finamp's colour but not guaranteed identical: it is never written to CachedThemes, and once
// Finamp plays the cover, its own stored theme (`_storedScheme`) takes over.
const _bgDecodeMaxSide = 512;
// The decode itself holds the whole picture (4 bytes a pixel) before it is shrunk, so a huge original (an 8000 px scan is
// about 250 MB) is skipped: its size is read from the file's header, and the BlurHash colours stay until Finamp's own
// theme takes over. 12 MP still takes a 3000 px cover, the largest common size. Only the first frame of an animated
// cover is decoded: the palette reads no other.
const _bgDecodeMaxPixels = 12000000;

// A picture's width and height from its header alone. JPEG and PNG are read here: the `image` package's own JPEG header
// read (`startDecode`) already allocates the whole picture's coefficients. Other formats go through their decoder's.
(int, int)? _headerSize(Uint8List bytes) {
  if (bytes.length >= 24 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47) {
    final data = ByteData.sublistView(bytes);
    return (data.getUint32(16), data.getUint32(20)); // IHDR
  }
  if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
    var at = 2;
    while (at + 8 < bytes.length) {
      if (bytes[at] != 0xFF) return null;
      final marker = bytes[at + 1];
      if (marker == 0xFF) {
        at++; // fill byte
        continue;
      }
      // A start-of-frame segment (SOF0-SOF15, not DHT, JPG or DAC): precision, then height and width.
      if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
        return ((bytes[at + 7] << 8) | bytes[at + 8], (bytes[at + 5] << 8) | bytes[at + 6]);
      }
      at += 2 + ((bytes[at + 2] << 8) | bytes[at + 3]);
    }
    return null;
  }
  final info = img.findDecoderForData(bytes)?.startDecode(bytes);
  return info == null ? null : (info.width, info.height);
}

Future<ColorScheme?> _fileScheme(File file, String label) async {
  // Read in the worker too: the picture is never held on the UI isolate, nor copied to the worker.
  final path = file.path;
  try {
    final palette = await Isolate.run(() async {
      final bytes = await File(path).readAsBytes();
      final size = _headerSize(bytes);
      if (size == null || size.$1 * size.$2 > _bgDecodeMaxPixels) return null;
      var decoded = img.decodeImage(bytes, frame: 0);
      if (decoded == null) return null;
      if (decoded.width > _bgDecodeMaxSide || decoded.height > _bgDecodeMaxSide) {
        decoded = img.copyResize(
          decoded,
          width: decoded.width >= decoded.height ? _bgDecodeMaxSide : null,
          height: decoded.height > decoded.width ? _bgDecodeMaxSide : null,
        );
      }
      final rgba = decoded.convert(format: img.Format.uint8, numChannels: 4, alpha: 255);
      final raw = rgba.getBytes(order: img.ChannelOrder.rgba);
      return PaletteGenerator.fromByteData(
        EncodedImage(ByteData.sublistView(raw), width: rgba.width, height: rgba.height),
        useIsolate: false,
      );
    });
    if (palette == null) return null;
    return _darkSchemeFromPalette(palette);
  } catch (e) {
    _logger.warning("$label: background full-image theme failed", e);
    return null;
  }
}

// Finamp's own dark theme of a palette, as its theme provider makes it (`rawThemeFromPalette`,
// `colorSchemeFromRawTheme`).
ColorScheme _darkSchemeFromPalette(PaletteGenerator palette) =>
    colorSchemeFromRawTheme(rawThemeFromPalette(palette), ui.Brightness.dark, highContrast: _watchHighContrast);

@visibleForTesting
Future<ColorScheme?> watchHashScheme(String blurHash) async =>
    _storedScheme(blurHash) ?? await _hashScheme(blurHash, 'test');

@visibleForTesting
Future<ColorScheme?> watchFileScheme(File file) => _fileScheme(file, 'test');
