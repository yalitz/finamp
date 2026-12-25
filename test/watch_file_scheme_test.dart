import 'dart:io';
import 'dart:ui' as ui;

import 'package:finamp/services/theme_provider.dart';
import 'package:finamp/services/watch_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:palette_generator/palette_generator.dart';

// A cover's colours made on the CPU while Finamp is in the background (`_fileScheme`): the file read and decoded in a
// worker, then Finamp's own palette scoring and dark theme.
void main() {
  late Directory directory;
  setUpAll(() => directory = Directory.systemTemp.createTempSync('watch_file_scheme_test'));
  tearDownAll(() => directory.deleteSync(recursive: true));

  img.Image cover(int width, int height) {
    final picture = img.Image(width: width, height: height);
    for (final pixel in picture) {
      pixel
        ..r = (pixel.x * 255) ~/ width
        ..g = (pixel.y * 255) ~/ height
        ..b = ((pixel.x + pixel.y) * 97) % 256;
    }
    return picture;
  }

  // Finamp's theme of the same pixels, made here without the watch's code.
  Future<ColorScheme> finampScheme(img.Image picture) async {
    final rgba = picture.convert(format: img.Format.uint8, numChannels: 4, alpha: 255);
    final palette = await PaletteGenerator.fromByteData(
      EncodedImage(
        rgba.getBytes(order: img.ChannelOrder.rgba).buffer.asByteData(),
        width: rgba.width,
        height: rgba.height,
      ),
      useIsolate: false,
    );
    return colorSchemeFromRawTheme(rawThemeFromPalette(palette), ui.Brightness.dark, highContrast: false);
  }

  test("a cover file gives Finamp's dark theme of its pixels", () async {
    final picture = cover(64, 48);
    final file = File('${directory.path}/cover.png')..writeAsBytesSync(img.encodePng(picture));
    final scheme = await watchFileScheme(file);
    expect(scheme, isNotNull);
    expect(scheme, await finampScheme(picture));
  });

  test('a large cover is shrunk to 512 px on its longer side first', () async {
    final picture = cover(800, 400);
    final file = File('${directory.path}/large.png')..writeAsBytesSync(img.encodePng(picture));
    expect(await watchFileScheme(file), await finampScheme(img.copyResize(picture, width: 512)));
  });

  test('a missing or unreadable file gives no colours', () async {
    expect(await watchFileScheme(File('${directory.path}/missing.png')), isNull);
    final junk = File('${directory.path}/junk.png')..writeAsBytesSync([1, 2, 3, 4]);
    expect(await watchFileScheme(junk), isNull);
  });
}
