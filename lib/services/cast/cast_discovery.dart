import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../utils/app_logger.dart';
import '../../utils/udp_broadcast_sockets.dart';

/// A receiver that can be cast to.
class CastDevice {
  const CastDevice({required this.id, required this.name, required this.host, this.port = defaultPort, this.model});

  /// A receiver reached by an address the viewer typed.
  const CastDevice.byAddress(String address) : this(id: address, name: address, host: address);

  static const int defaultPort = 8009;

  final String id;
  final String name;
  final String host;
  final int port;
  final String? model;

  @override
  bool operator ==(Object other) =>
      other is CastDevice && other.id == id && other.host == host && other.port == port && other.name == name;

  @override
  int get hashCode => Object.hash(id, host, port, name);
}

/// Finds receivers on the local network.
///
/// They answer multicast DNS. The question asks for the reply to come straight
/// back to the asking socket, so nothing here has to join the multicast group:
/// Android would need a lock held for that, and Windows already owns the port.
class CastDiscovery {
  static final InternetAddress _group = InternetAddress('224.0.0.251');
  static const int _port = 5353;
  static const String _service = '_googlecast._tcp.local';

  /// Every device found so far, each time another answers. Asks a few times,
  /// since a sleeping receiver or a busy network can miss one question.
  static Stream<List<CastDevice>> scan({Duration duration = const Duration(seconds: 6)}) {
    final found = <String, CastDevice>{};
    late final StreamController<List<CastDevice>> controller;
    UdpBroadcastSocketSet? sockets;
    Timer? repeat;
    Timer? end;

    Future<void> stop() async {
      repeat?.cancel();
      end?.cancel();
      await sockets?.close();
      sockets = null;
      if (!controller.isClosed) unawaited(controller.close());
    }

    Future<void> start() async {
      final bound = await UdpBroadcastSockets.bind();
      if (controller.isClosed || !controller.hasListener) return bound.close();
      sockets = bound;
      bound.listen((datagram) {
        final device = parseAnswer(datagram.data, sender: datagram.address.address);
        if (device == null || found[device.id] == device || controller.isClosed) return;
        found[device.id] = device;
        controller.add(found.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())));
      }, debugLabel: 'Cast discovery');
      final question = buildQuestion();
      void ask() => bound.send(question, _group, _port);
      ask();
      repeat = Timer.periodic(const Duration(seconds: 2), (_) => ask());
      end = Timer(duration, () => unawaited(stop()));
    }

    controller = StreamController<List<CastDevice>>(
      onListen: () => unawaited(
        start().catchError((Object e, StackTrace stackTrace) {
          appLogger.w('Cast discovery failed', error: e, stackTrace: stackTrace);
          return stop();
        }),
      ),
      onCancel: stop,
    );
    return controller.stream;
  }

  static Uint8List buildQuestion() {
    final out = BytesBuilder()..add(const [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    for (final label in _service.split('.')) {
      final bytes = ascii.encode(label);
      out
        ..addByte(bytes.length)
        ..add(bytes);
    }
    // Root label, type PTR, class IN with the "reply to me alone" bit.
    return (out..add(const [0, 0, 12, 0x80, 1])).takeBytes();
  }

  /// The receiver a reply describes, or null when it is not one that can show
  /// a picture. [sender] stands in when the reply carries no address record.
  static CastDevice? parseAnswer(Uint8List data, {required String sender}) {
    try {
      return _parse(data, sender);
    } on FormatException {
      return null;
    } on RangeError {
      return null;
    }
  }

  static CastDevice? _parse(Uint8List data, String sender) {
    final view = ByteData.sublistView(data);
    if (data.length < 12 || view.getUint8(2) & 0x80 == 0) return null;
    var offset = 12;
    for (var i = view.getUint16(4); i > 0; i--) {
      offset = _readName(data, offset).next + 4;
    }

    var isCast = false;
    int? port;
    String? address;
    final details = <String, String>{};
    for (var i = view.getUint16(6) + view.getUint16(8) + view.getUint16(10); i > 0; i--) {
      final name = _readName(data, offset);
      offset = name.next;
      final type = view.getUint16(offset);
      final length = view.getUint16(offset + 8);
      final start = offset + 10;
      offset = start + length;
      switch (type) {
        case 1 when length == 4:
          address = data.sublist(start, offset).join('.');
        case 12:
          if (name.name.toLowerCase() == _service) isCast = true;
        case 16 when name.name.toLowerCase().endsWith(_service):
          for (var at = start; at < offset;) {
            final size = data[at];
            final entry = utf8.decode(data.sublist(at + 1, at + 1 + size), allowMalformed: true);
            final split = entry.indexOf('=');
            if (split > 0) details[entry.substring(0, split)] = entry.substring(split + 1);
            at += 1 + size;
          }
        case 33 when name.name.toLowerCase().endsWith(_service):
          port = view.getUint16(start + 4);
      }
    }
    if (!isCast) return null;
    // Bit 0 of the capabilities is "has a screen". Speakers have none.
    final capabilities = int.tryParse(details['ca'] ?? '');
    if (capabilities != null && capabilities & 1 == 0) return null;
    final host = address ?? sender;
    final model = details['md'];
    return CastDevice(
      id: details['id'] ?? host,
      name: details['fn'] ?? model ?? host,
      host: host,
      port: port ?? CastDevice.defaultPort,
      model: model,
    );
  }

  static ({String name, int next}) _readName(Uint8List data, int start) {
    final labels = <String>[];
    var offset = start;
    int? next;
    // Bounded, because a name may point back into the packet and a hostile one
    // could point at itself.
    for (var hops = 0; hops < 64; hops++) {
      final length = data[offset];
      if (length == 0) return (name: labels.join('.'), next: next ?? offset + 1);
      if (length & 0xc0 == 0xc0) {
        next ??= offset + 2;
        offset = (length & 0x3f) << 8 | data[offset + 1];
        continue;
      }
      labels.add(utf8.decode(data.sublist(offset + 1, offset + 1 + length), allowMalformed: true));
      offset += 1 + length;
    }
    throw const FormatException('Endless name in DNS answer');
  }
}
