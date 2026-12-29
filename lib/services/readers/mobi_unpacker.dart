import 'dart:convert';
import 'dart:typed_data';

import '../../models/ebook_document.dart';

const int _palmDbHeaderLength = 78;
const int _palmDocHeaderLength = 16;
const int _noOffset = 0xFFFFFFFF;
const int _utf8Encoding = 65001;
const int _compressionNone = 1;
const int _compressionPalmDoc = 2;

const List<int> _cp1252Extra = <int>[
  0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
  0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
  0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
];

const Set<String> _sentinelTags = <String>{
  'FLIS',
  'FCIS',
  'INDX',
  'FDST',
  'FONT',
  'RESC',
  'DATP',
  'SRCS',
  'CMET',
};

/// Unpacked MOBI/AZW3 payload prior to shared HTML-to-block conversion.
class UnpackedMobi {
  final String title;
  final String? author;
  final String html;
  final Map<String, Uint8List> images;

  const UnpackedMobi({
    required this.title,
    this.author,
    required this.html,
    required this.images,
  });
}

class _MobiSectionHeader {
  final int recordIndex;
  final int compression;
  final int textRecordCount;
  final int encryptionType;
  final int textEncoding;
  final int mobiVersion;
  final int firstImageIndex;
  final int extraRecordDataFlags;
  final String? title;
  final String? author;
  final int? kf8BoundaryIndex;

  const _MobiSectionHeader({
    required this.recordIndex,
    required this.compression,
    required this.textRecordCount,
    required this.encryptionType,
    required this.textEncoding,
    required this.mobiVersion,
    required this.firstImageIndex,
    required this.extraRecordDataFlags,
    this.title,
    this.author,
    this.kf8BoundaryIndex,
  });
}

/// Decompresses a single PalmDOC LZ77-compressed record.
Uint8List palmDocLz77Decompress(Uint8List record) {
  final output = <int>[];
  var i = 0;

  while (i < record.length) {
    final byte = record[i++];
    if (byte == 0x00) {
      output.add(0x00);
    } else if (byte <= 0x08) {
      if (i + byte > record.length) {
        throw const EbookFormatException(
          'Truncated PalmDOC LZ77 literal run.',
        );
      }
      for (var k = 0; k < byte; k++) {
        output.add(record[i++]);
      }
    } else if (byte <= 0x7F) {
      output.add(byte);
    } else if (byte <= 0xBF) {
      if (i >= record.length) {
        throw const EbookFormatException(
          'Truncated PalmDOC LZ77 back-reference.',
        );
      }
      final next = record[i++];
      final combined = ((byte << 8) | next) & 0x3FFF;
      final distance = combined >> 3;
      final length = (combined & 0x07) + 3;
      if (distance == 0 || distance > output.length) {
        throw EbookFormatException(
          'Invalid PalmDOC LZ77 back-reference distance: $distance '
          '(output length: ${output.length}).',
        );
      }
      for (var k = 0; k < length; k++) {
        output.add(output[output.length - distance]);
      }
    } else {
      output.add(0x20);
      output.add(byte ^ 0x80);
    }
  }

  return Uint8List.fromList(output);
}

String _decodeText(Uint8List bytes, int encoding) {
  if (encoding == _utf8Encoding) {
    return utf8.decode(bytes, allowMalformed: true);
  }
  final codes = List<int>.generate(bytes.length, (i) {
    final b = bytes[i];
    if (b >= 0x80 && b <= 0x9F) {
      return _cp1252Extra[b - 0x80];
    }
    return b;
  }, growable: false);
  return String.fromCharCodes(codes);
}

String _decodeNullTerminatedLatin1(Uint8List bytes, int start, int end) {
  var stop = start;
  while (stop < end && bytes[stop] != 0) {
    stop++;
  }
  return latin1.decode(Uint8List.sublistView(bytes, start, stop)).trim();
}

bool _matchesAscii(Uint8List bytes, int offset, String tag) {
  if (offset < 0 || offset + tag.length > bytes.length) {
    return false;
  }
  for (var i = 0; i < tag.length; i++) {
    if (bytes[offset + i] != tag.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}

List<Uint8List> _parsePalmDbRecords(Uint8List bytes) {
  if (bytes.length < _palmDbHeaderLength) {
    throw const EbookFormatException(
      'File is too small to be a valid MOBI/AZW3 file.',
    );
  }

  final view = ByteData.sublistView(bytes);
  final numRecords = view.getUint16(76, Endian.big);
  if (numRecords == 0) {
    throw const EbookFormatException('MOBI file contains no PalmDB records.');
  }

  final tableEnd = _palmDbHeaderLength + numRecords * 8;
  if (tableEnd > bytes.length) {
    throw const EbookFormatException(
      'MOBI PalmDB record offset table is truncated.',
    );
  }

  final offsets = List<int>.generate(
    numRecords,
    (i) => view.getUint32(_palmDbHeaderLength + i * 8, Endian.big),
    growable: false,
  );
  if (offsets[0] < tableEnd) {
    throw const EbookFormatException(
      'MOBI PalmDB first record offset overlaps the record offset table.',
    );
  }

  final records = <Uint8List>[];
  for (var i = 0; i < numRecords; i++) {
    final start = offsets[i];
    final end = (i + 1 < numRecords) ? offsets[i + 1] : bytes.length;
    if (start < tableEnd || start > end || end > bytes.length) {
      throw EbookFormatException('Invalid PalmDB bounds for record $i.');
    }
    records.add(Uint8List.sublistView(bytes, start, end));
  }
  return records;
}

_MobiSectionHeader _parseSectionHeader(Uint8List record, int recordIndex) {
  if (record.length < _palmDocHeaderLength) {
    throw const EbookFormatException(
      'MOBI PalmDOC header record is truncated.',
    );
  }

  final view = ByteData.sublistView(record);
  final compression = view.getUint16(0, Endian.big);
  final textRecordCount = view.getUint16(8, Endian.big);
  final encryptionType = view.getUint16(12, Endian.big);

  if (encryptionType != 0) {
    throw const DrmProtectedBookException('MOBI');
  }

  var textEncoding = _utf8Encoding;
  var mobiVersion = 0;
  var firstImageIndex = _noOffset;
  var extraRecordDataFlags = 0;
  String? fullName;
  String? author;
  String? updatedTitle;
  int? kf8BoundaryIndex;

  if (_matchesAscii(record, 16, 'MOBI') && record.length >= 24) {
    final headerLength = view.getUint32(20, Endian.big);
    if (record.length >= 32) {
      textEncoding = view.getUint32(28, Endian.big);
    }
    if (record.length >= 40) {
      mobiVersion = view.getUint32(36, Endian.big);
    }
    if (headerLength >= 76 && record.length >= 92) {
      final nameOffset = view.getUint32(84, Endian.big);
      final nameLength = view.getUint32(88, Endian.big);
      if (nameLength > 0 && nameOffset + nameLength <= record.length) {
        final decoded = _decodeText(
          Uint8List.sublistView(record, nameOffset, nameOffset + nameLength),
          textEncoding,
        ).replaceAll('\x00', '').trim();
        if (decoded.isNotEmpty) {
          fullName = decoded;
        }
      }
    }
    if (headerLength >= 96 && record.length >= 112) {
      firstImageIndex = view.getUint32(108, Endian.big);
    }
    if (headerLength >= 116 && record.length >= 132) {
      final exthFlags = view.getUint32(128, Endian.big);
      final exthOffset = 16 + headerLength;
      if ((exthFlags & 0x40) != 0 &&
          exthOffset + 12 <= record.length &&
          _matchesAscii(record, exthOffset, 'EXTH')) {
        final exthCount = view.getUint32(exthOffset + 8, Endian.big);
        final authors = <String>[];
        var pos = exthOffset + 12;

        for (var i = 0; i < exthCount; i++) {
          if (pos + 8 > record.length) break;
          final recType = view.getUint32(pos, Endian.big);
          final recLen = view.getUint32(pos + 4, Endian.big);
          if (recLen < 8 || pos + recLen > record.length) break;
          final payload = Uint8List.sublistView(record, pos + 8, pos + recLen);

          if (recType == 100 && payload.isNotEmpty) {
            final value = _decodeText(payload, textEncoding)
                .replaceAll('\x00', '')
                .trim();
            if (value.isNotEmpty) authors.add(value);
          } else if (recType == 503 && payload.isNotEmpty) {
            final value = _decodeText(payload, textEncoding)
                .replaceAll('\x00', '')
                .trim();
            if (value.isNotEmpty) updatedTitle ??= value;
          } else if (recType == 121 && payload.length >= 4) {
            final boundary =
                ByteData.sublistView(payload).getUint32(0, Endian.big);
            if (boundary != _noOffset) {
              kf8BoundaryIndex = boundary;
            }
          }
          pos += recLen;
        }

        if (authors.isNotEmpty) {
          author = authors.join(', ');
        }
      }
    }
    if (headerLength >= 228 && record.length >= 244) {
      extraRecordDataFlags = view.getUint16(242, Endian.big);
    }
  }

  return _MobiSectionHeader(
    recordIndex: recordIndex,
    compression: compression,
    textRecordCount: textRecordCount,
    encryptionType: encryptionType,
    textEncoding: textEncoding,
    mobiVersion: mobiVersion,
    firstImageIndex: firstImageIndex,
    extraRecordDataFlags: extraRecordDataFlags,
    title: fullName ?? updatedTitle,
    author: author,
    kf8BoundaryIndex: kf8BoundaryIndex,
  );
}

int _getTrailingEntrySize(Uint8List record, int endPos) {
  var value = 0;
  var shift = 0;
  var pos = endPos;
  while (pos > 0 && shift < 28) {
    pos--;
    final b = record[pos];
    value |= (b & 0x7F) << shift;
    shift += 7;
    if ((b & 0x80) != 0) {
      return value;
    }
  }
  return 0;
}

Uint8List _stripExtraDataBytes(Uint8List record, int flags) {
  if (flags == 0 || record.isEmpty) return record;
  var end = record.length;

  for (var bit = flags >> 1; bit != 0; bit >>= 1) {
    if ((bit & 1) != 0) {
      final size = _getTrailingEntrySize(record, end);
      if (size <= 0 || size > end) return record;
      end -= size;
    }
  }

  if ((flags & 1) != 0 && end > 0) {
    final overlap = (record[end - 1] & 0x03) + 1;
    if (overlap <= end) {
      end -= overlap;
    }
  }

  return end == record.length ? record : Uint8List.sublistView(record, 0, end);
}

bool _isBoundaryRecord(Uint8List record) {
  return record.length == 8 && _matchesAscii(record, 0, 'BOUNDARY');
}

bool _isSentinelRecord(Uint8List record) {
  if (record.isEmpty) return true;
  if (_isBoundaryRecord(record)) return true;
  if (record.length >= 4 &&
      record[0] == 0xE9 &&
      record[1] == 0x8E &&
      record[2] == 0x0D &&
      record[3] == 0x0A) {
    return true;
  }
  for (final tag in _sentinelTags) {
    if (_matchesAscii(record, 0, tag)) return true;
  }
  return false;
}

_MobiSectionHeader? _tryFindKf8Header(
  List<Uint8List> records,
  _MobiSectionHeader mobi6,
) {
  if (mobi6.mobiVersion >= 8) return null;

  int? boundaryIndex = mobi6.kf8BoundaryIndex;
  if (boundaryIndex != null) {
    if (boundaryIndex < 0 ||
        boundaryIndex + 1 >= records.length ||
        !_isBoundaryRecord(records[boundaryIndex])) {
      boundaryIndex = null;
    }
  }

  if (boundaryIndex == null) {
    for (var i = mobi6.textRecordCount + 1; i + 1 < records.length; i++) {
      if (_isBoundaryRecord(records[i])) {
        boundaryIndex = i;
        break;
      }
    }
  }

  if (boundaryIndex == null) return null;
  final kf8HeaderIndex = boundaryIndex + 1;
  final kf8Record = records[kf8HeaderIndex];
  if (kf8Record.length < _palmDocHeaderLength ||
      !_matchesAscii(kf8Record, 16, 'MOBI')) {
    return null;
  }

  final kf8 = _parseSectionHeader(kf8Record, kf8HeaderIndex);
  final hasSupportedCompression =
      kf8.compression == _compressionNone ||
      kf8.compression == _compressionPalmDoc;
  final hasValidTextBounds =
      kf8.textRecordCount > 0 &&
      kf8HeaderIndex + kf8.textRecordCount < records.length;

  if (kf8.mobiVersion >= 8 && hasSupportedCompression && hasValidTextBounds) {
    return kf8;
  }
  return null;
}

int? _resolveFirstImageIndex(
  _MobiSectionHeader active,
  _MobiSectionHeader fallback,
  int totalRecords,
) {
  // In KindleGen dual-MOBI files, shared images sit before BOUNDARY and KF8
  // often repeats mobi6.firstImageIndex verbatim as an absolute PalmDB index.
  if (active.recordIndex != fallback.recordIndex &&
      active.firstImageIndex != _noOffset &&
      active.firstImageIndex == fallback.firstImageIndex) {
    return active.firstImageIndex < totalRecords
        ? active.firstImageIndex
        : null;
  }
  if (active.firstImageIndex != _noOffset) {
    if (active.firstImageIndex >= active.recordIndex + 1 &&
        active.firstImageIndex < totalRecords) {
      return active.firstImageIndex;
    }
    final relative = active.recordIndex + active.firstImageIndex;
    if (active.recordIndex > 0 && relative < totalRecords) {
      return relative;
    }
  }
  if (fallback.firstImageIndex != _noOffset &&
      fallback.firstImageIndex < totalRecords) {
    return fallback.firstImageIndex;
  }
  return null;
}

/// Parses raw `.mobi` / `.azw3` bytes into metadata, decoded HTML, and images.
UnpackedMobi unpackMobiBytes(Uint8List bytes, {String? fallbackTitle}) {
  final records = _parsePalmDbRecords(bytes);
  final mobi6 = _parseSectionHeader(records[0], 0);
  final kf8 = _tryFindKf8Header(records, mobi6);
  final active = kf8 ?? mobi6;

  final textStart = active.recordIndex + 1;
  if (textStart + active.textRecordCount > records.length) {
    throw const EbookFormatException(
      'MOBI text record range exceeds PalmDB record count.',
    );
  }
  if (active.compression != _compressionNone &&
      active.compression != _compressionPalmDoc) {
    throw EbookFormatException(
      'Unsupported MOBI compression: ${active.compression}',
    );
  }

  // Accumulate all decompressed text record bytes before UTF-8 decoding so
  // multi-byte characters split across 4096-byte record boundaries stay intact.
  final textBuilder = BytesBuilder(copy: false);
  for (var i = 0; i < active.textRecordCount; i++) {
    final raw = _stripExtraDataBytes(
      records[textStart + i],
      active.extraRecordDataFlags,
    );
    final chunk = active.compression == _compressionNone
        ? raw
        : palmDocLz77Decompress(raw);
    textBuilder.add(chunk);
  }
  final html = _decodeText(textBuilder.takeBytes(), active.textEncoding);

  final images = <String, Uint8List>{};
  final firstImageIndex = _resolveFirstImageIndex(active, mobi6, records.length);
  if (firstImageIndex != null) {
    var recIndex = 1;
    for (var i = firstImageIndex; i < records.length; i++, recIndex++) {
      final rec = records[i];
      if (_isSentinelRecord(rec)) {
        break;
      }
      images['mobi_img_$recIndex'] = Uint8List.fromList(rec);
    }
  }

  final dbName = _decodeNullTerminatedLatin1(bytes, 0, 32);
  final title = active.title ??
      mobi6.title ??
      (dbName.isNotEmpty ? dbName : (fallbackTitle ?? 'Untitled'));
  final author = active.author ?? mobi6.author;

  return UnpackedMobi(
    title: title,
    author: author,
    html: html,
    images: images,
  );
}
