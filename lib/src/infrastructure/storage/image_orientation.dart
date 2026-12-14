/// Read PNG and WebP EXIF orientation without decoding image pixels.
library;

import 'dart:io';
import 'dart:typed_data';

const _pngSignature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const _riffHeaderBytes = 12;
const _chunkHeaderBytes = 8;
const _pngChunkOverheadBytes = 12;
const _tiffHeaderBytes = 8;
const _tiffEntryBytes = 12;
const _orientationTag = 0x0112;
const _tiffShortType = 3;
const _identityOrientation = 1;
const _firstSwappedOrientation = 5;
const _lastOrientation = 8;

enum ImageContainer { png, webp, gif, other }

class ImageOrientation {
  const ImageOrientation(this.container, this.value, {this.animated = false});

  final ImageContainer container;
  final int value;
  final bool animated;

  bool get swapsDimensions =>
      value >= _firstSwappedOrientation && value <= _lastOrientation;
}

Future<ImageOrientation> readImageOrientation(File file) async {
  final reader = await file.open();
  try {
    final length = await reader.length();
    final signature = await reader.read(_riffHeaderBytes);
    if (_isPng(signature)) {
      final metadata = await _readPngMetadata(reader, length);
      return ImageOrientation(
        ImageContainer.png,
        metadata.orientation,
        animated: metadata.animated,
      );
    }
    if (_isWebp(signature)) {
      final metadata = await _readWebpMetadata(reader, signature, length);
      return ImageOrientation(
        ImageContainer.webp,
        metadata.orientation,
        animated: metadata.animated,
      );
    }
    if (_isGif(signature)) {
      return const ImageOrientation(ImageContainer.gif, _identityOrientation);
    }
    return const ImageOrientation(ImageContainer.other, _identityOrientation);
  } finally {
    await reader.close();
  }
}

bool _isPng(Uint8List bytes) {
  if (bytes.length < _pngSignature.length) return false;
  for (var index = 0; index < _pngSignature.length; index++) {
    if (bytes[index] != _pngSignature[index]) return false;
  }
  return true;
}

bool _isWebp(Uint8List bytes) =>
    bytes.length >= _riffHeaderBytes &&
    String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
    String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP';

bool _isGif(Uint8List bytes) =>
    bytes.length >= 6 &&
    (String.fromCharCodes(bytes.sublist(0, 6)) == 'GIF87a' ||
        String.fromCharCodes(bytes.sublist(0, 6)) == 'GIF89a');

Future<({int orientation, bool animated})> _readPngMetadata(
  RandomAccessFile reader,
  int length,
) async {
  var offset = _pngSignature.length;
  var orientation = _identityOrientation;
  var seenExif = false;
  var animated = false;
  while (offset + _pngChunkOverheadBytes <= length) {
    final header = await _readAt(reader, offset, _chunkHeaderBytes);
    final chunkLength = _uint32(header, 0, Endian.big);
    final end = offset + _pngChunkOverheadBytes + chunkLength;
    if (end > length) throw const FormatException('PNG 数据块超出文件范围');
    final type = String.fromCharCodes(header.sublist(4, 8));
    if (type == 'eXIf' && !seenExif) {
      orientation =
          await _readTiffOrientation(
            reader,
            offset + _chunkHeaderBytes,
            chunkLength,
          ) ??
          _identityOrientation;
      seenExif = true;
    }
    if (type == 'acTL') animated = true;
    if (type == 'IEND') return (orientation: orientation, animated: animated);
    offset = end;
  }
  throw const FormatException('PNG 数据块不完整');
}

Future<({int orientation, bool animated})> _readWebpMetadata(
  RandomAccessFile reader,
  Uint8List signature,
  int fileLength,
) async {
  final containerLength =
      _uint32(signature, 4, Endian.little) + _chunkHeaderBytes;
  if (containerLength > fileLength || containerLength < _riffHeaderBytes) {
    throw const FormatException('WebP 文件长度无效');
  }
  var offset = _riffHeaderBytes;
  var orientation = _identityOrientation;
  var seenExif = false;
  var animated = false;
  while (offset + _chunkHeaderBytes <= containerLength) {
    final header = await _readAt(reader, offset, _chunkHeaderBytes);
    final chunkLength = _uint32(header, 4, Endian.little);
    final end = offset + _chunkHeaderBytes + chunkLength + (chunkLength & 1);
    if (end > containerLength) {
      throw const FormatException('WebP 数据块超出文件范围');
    }
    final type = String.fromCharCodes(header.sublist(0, 4));
    if (type == 'EXIF' && !seenExif) {
      orientation =
          await _readTiffOrientation(
            reader,
            offset + _chunkHeaderBytes,
            chunkLength,
          ) ??
          _identityOrientation;
      seenExif = true;
    }
    if (type == 'ANIM' || type == 'ANMF') animated = true;
    offset = end;
  }
  if (offset != containerLength) {
    throw const FormatException('WebP 数据块不完整');
  }
  return (orientation: orientation, animated: animated);
}

Future<int?> _readTiffOrientation(
  RandomAccessFile reader,
  int start,
  int length,
) async {
  if (length < _tiffHeaderBytes) return null;
  final header = await _readAt(reader, start, _tiffHeaderBytes);
  final endian = switch (header.sublist(0, 4)) {
    [0x49, 0x49, 0x2a, 0] => Endian.little,
    [0x4d, 0x4d, 0, 0x2a] => Endian.big,
    _ => null,
  };
  if (endian == null) return null;
  final directory = _uint32(header, 4, endian);
  if (directory < _tiffHeaderBytes || directory + 2 > length) return null;
  final countBytes = await _readAt(reader, start + directory, 2);
  final count = _uint16(countBytes, 0, endian);
  final entriesLength = count * _tiffEntryBytes;
  if (directory + 2 + entriesLength > length) return null;
  final entries = await _readAt(reader, start + directory + 2, entriesLength);
  for (var index = 0; index < count; index++) {
    final offset = index * _tiffEntryBytes;
    if (_uint16(entries, offset, endian) != _orientationTag ||
        _uint16(entries, offset + 2, endian) != _tiffShortType ||
        _uint32(entries, offset + 4, endian) != 1) {
      continue;
    }
    final value = _uint16(entries, offset + 8, endian);
    return value >= _identityOrientation && value <= _lastOrientation
        ? value
        : null;
  }
  return null;
}

Future<Uint8List> _readAt(RandomAccessFile file, int offset, int length) async {
  await file.setPosition(offset);
  final result = await file.read(length);
  if (result.length != length) throw const FormatException('图片元数据不完整');
  return result;
}

int _uint16(Uint8List bytes, int offset, Endian endian) =>
    ByteData.sublistView(bytes).getUint16(offset, endian);

int _uint32(Uint8List bytes, int offset, Endian endian) =>
    ByteData.sublistView(bytes).getUint32(offset, endian);
