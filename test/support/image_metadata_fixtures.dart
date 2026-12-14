import 'dart:typed_data';

const _crcPolynomial = 0xedb88320;

Uint8List pngWithExif(
  Uint8List source,
  int orientation, {
  bool afterPixels = false,
  bool bigEndian = false,
}) {
  final tiff = bigEndian
      ? _bigEndianTiff(orientation)
      : _tiffOrientation(orientation);
  final chunk = _pngChunk('eXIf', tiff);
  const firstChunkEnd = 33;
  const endChunkLength = 12;
  final offset = afterPixels ? source.length - endChunkLength : firstChunkEnd;
  return Uint8List.fromList([
    ...source.sublist(0, offset),
    ...chunk,
    ...source.sublist(offset),
  ]);
}

Uint8List _pngChunk(String type, List<int> payload) {
  final data = <int>[...type.codeUnits, ...payload];
  final length = ByteData(4)..setUint32(0, payload.length);
  final crc = ByteData(4)..setUint32(0, _crc32(data));
  return Uint8List.fromList([
    ...length.buffer.asUint8List(),
    ...data,
    ...crc.buffer.asUint8List(),
  ]);
}

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : _crcPolynomial);
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

List<int> _bigEndianTiff(int value) {
  final bytes = ByteData(26)
    ..setUint16(0, 0x4d4d)
    ..setUint16(2, 42)
    ..setUint32(4, 8)
    ..setUint16(8, 1)
    ..setUint16(10, 0x0112)
    ..setUint16(12, 3)
    ..setUint32(14, 1)
    ..setUint16(18, value);
  return bytes.buffer.asUint8List();
}

List<int> _tiffOrientation(int value) => [
  0x49,
  0x49,
  0x2a,
  0,
  8,
  0,
  0,
  0,
  1,
  0,
  0x12,
  1,
  3,
  0,
  1,
  0,
  0,
  0,
  value,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
];

Uint8List webpWithLateExif(int orientation) {
  const fillerLength = 512 * 1024 + 64;
  final contents = <int>[
    ...'WEBP'.codeUnits,
    ..._webpChunk('VP8X', [8, 0, 0, 0, 2, 0, 0, 1, 0, 0]),
    ..._webpChunk('JUNK', Uint8List(fillerLength)),
    ..._webpChunk('EXIF', _tiffOrientation(orientation)),
  ];
  final size = ByteData(4)..setUint32(0, contents.length, Endian.little);
  return Uint8List.fromList([
    ...'RIFF'.codeUnits,
    ...size.buffer.asUint8List(),
    ...contents,
  ]);
}

List<int> _webpChunk(String type, List<int> payload) {
  final size = ByteData(4)..setUint32(0, payload.length, Endian.little);
  return [
    ...type.codeUnits,
    ...size.buffer.asUint8List(),
    ...payload,
    if (payload.length.isOdd) 0,
  ];
}
