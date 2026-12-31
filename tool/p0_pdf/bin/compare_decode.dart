import 'dart:io';
import 'package:image/image.dart' as img;

void main() {
  final pairs = [
    ('01_clear.png', 'page_000.png'),
    ('02_vertical_sfx.png', 'page_001.png'),
    ('03_spread.png', 'page_002.png'),
    ('04_tone.png', 'page_003.png'),
  ];
  for (final (g, p) in pairs) {
    final a = img.decodePng(
        File('D:/projects/manga-dog/build/p0_ocr/manga_golden/pages/$g')
            .readAsBytesSync())!;
    final b = img.decodePng(
        File('D:/projects/manga-dog/build/p0_pdf/results/dpi72_fixed/$p')
            .readAsBytesSync())!;
    final ac = a.convert(format: img.Format.uint8, numChannels: 3);
    final bc = b.convert(format: img.Format.uint8, numChannels: 3);
    final ad = (ac.data! as img.ImageDataUint8).data;
    final bd = (bc.data! as img.ImageDataUint8).data;
    var diff = 0;
    var max = 0;
    for (var i = 0; i < ad.length; i++) {
      final d = (ad[i] - bd[i]).abs();
      if (d != 0) diff++;
      if (d > max) max = d;
    }
    print('$g: golden(${a.format},ch=${a.numChannels}) vs '
        'pdf(${b.format},ch=${b.numChannels}) -> '
        'diffBytes=$diff/${ad.length} max=$max');
  }
}
