import 'dart:convert';
import 'dart:typed_data';

/// One message on the Cast channel: JSON text, addressed between two ids and
/// labelled with the protocol it speaks.
class CastMessage {
  const CastMessage({
    required this.sourceId,
    required this.destinationId,
    required this.namespace,
    required this.payload,
  });

  final String sourceId;
  final String destinationId;
  final String namespace;
  final String payload;

  /// The payload as a JSON object, or null for anything else.
  Map<String, dynamic>? get json {
    try {
      final decoded = jsonDecode(payload);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// The wire form: a big-endian length, then a protobuf `CastMessage`.
  Uint8List encode() {
    final body = BytesBuilder()..add(const [0x08, 0x00]); // protocol_version = CASTV2_1_0
    void addString(int field, String value) {
      final bytes = utf8.encode(value);
      body
        ..addByte(field << 3 | 2)
        ..add(_varint(bytes.length))
        ..add(bytes);
    }

    addString(2, sourceId);
    addString(3, destinationId);
    addString(4, namespace);
    body.add(const [0x28, 0x00]); // payload_type = STRING
    addString(6, payload);

    final bytes = body.takeBytes();
    return (BytesBuilder()
          ..add((ByteData(4)..setUint32(0, bytes.length)).buffer.asUint8List())
          ..add(bytes))
        .takeBytes();
  }

  /// Throws [FormatException] when [bytes] are not a Cast message.
  static CastMessage decode(Uint8List bytes) {
    final strings = <int, String>{};
    var offset = 0;

    int readVarint() {
      var value = 0;
      for (var shift = 0; shift < 35; shift += 7) {
        if (offset >= bytes.length) throw const FormatException('Truncated Cast message');
        final byte = bytes[offset++];
        value |= (byte & 0x7f) << shift;
        if (byte & 0x80 == 0) return value;
      }
      throw const FormatException('Bad number in Cast message');
    }

    while (offset < bytes.length) {
      final tag = readVarint();
      switch (tag & 7) {
        case 0:
          readVarint();
        case 2:
          final length = readVarint();
          final end = offset + length;
          if (end > bytes.length) throw const FormatException('Truncated Cast message');
          strings[tag >> 3] = utf8.decode(Uint8List.sublistView(bytes, offset, end), allowMalformed: true);
          offset = end;
        default:
          throw const FormatException('Unknown field in Cast message');
      }
    }
    return CastMessage(
      sourceId: strings[2] ?? '',
      destinationId: strings[3] ?? '',
      namespace: strings[4] ?? '',
      payload: strings[6] ?? '',
    );
  }

  static List<int> _varint(int value) {
    final out = <int>[];
    var rest = value;
    while (rest > 0x7f) {
      out.add(rest & 0x7f | 0x80);
      rest >>= 7;
    }
    return out..add(rest);
  }
}

/// Cuts a byte stream back into [CastMessage]s.
class CastFrameReader {
  /// The protocol caps a message at 64 KiB. More than this is not Cast.
  static const int _maxLength = 1 << 20;

  Uint8List _buffer = Uint8List(0);

  List<CastMessage> add(List<int> chunk) {
    _buffer =
        (BytesBuilder()
              ..add(_buffer)
              ..add(chunk))
            .takeBytes();
    final messages = <CastMessage>[];
    var offset = 0;
    while (_buffer.length - offset >= 4) {
      final length = ByteData.sublistView(_buffer, offset).getUint32(0);
      if (length > _maxLength) throw const FormatException('Oversized Cast message');
      if (_buffer.length - offset - 4 < length) break;
      messages.add(CastMessage.decode(Uint8List.sublistView(_buffer, offset + 4, offset + 4 + length)));
      offset += 4 + length;
    }
    if (offset > 0) _buffer = Uint8List.sublistView(_buffer, offset);
    return messages;
  }
}
