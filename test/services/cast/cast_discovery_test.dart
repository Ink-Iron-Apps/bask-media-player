import 'dart:convert';
import 'dart:typed_data';

import 'package:bask/services/cast/cast_discovery.dart';
import 'package:flutter_test/flutter_test.dart';

/// A reply shaped like a real receiver's: the answer is the PTR record, the
/// rest ride along, and every later name points back into the packet.
Uint8List _answer({String capabilities = '231429', bool withAddress = true}) {
  final out = BytesBuilder()..add([0, 0, 0x84, 0, 0, 1, 0, 1, 0, 0, 0, withAddress ? 3 : 2]);
  void label(String text) {
    final bytes = utf8.encode(text);
    out
      ..addByte(bytes.length)
      ..add(bytes);
  }

  void header(int type, int length) => out.add([0, type, 0x80, 1, 0, 0, 0, 120, length >> 8, length & 0xff]);

  label('_googlecast'); // at 12
  label('_tcp');
  label('local');
  out.add([0, 0, 12, 0x80, 1]);
  out.add([0xc0, 12]);
  header(12, 9 + 1 + 2);
  final instance = out.length;
  label('Den-1234x');
  out.add([0xc0, 12]);

  final text = BytesBuilder();
  for (final entry in ['id=abc123', 'md=Chromecast', 'fn=Den TV', 'ca=$capabilities', 'nf=1']) {
    final bytes = utf8.encode(entry);
    text
      ..addByte(bytes.length)
      ..add(bytes);
  }
  out.add([0xc0, instance]);
  header(16, text.length);
  out.add(text.takeBytes());

  out.add([0xc0, instance]);
  header(33, 6 + 2);
  out.add([0, 0, 0, 0, 0x1f, 0x49, 0xc0, 12]);
  if (withAddress) {
    out.add([0xc0, instance]);
    header(1, 4);
    out.add([192, 168, 1, 20]);
  }
  return out.takeBytes();
}

void main() {
  test('reads a receiver out of its answer', () {
    final device = CastDiscovery.parseAnswer(_answer(), sender: '192.168.1.99')!;
    expect(device.id, 'abc123');
    expect(device.name, 'Den TV');
    expect(device.model, 'Chromecast');
    expect(device.host, '192.168.1.20');
    expect(device.port, 8009);
  });

  test('an answer without an address came from the receiver itself', () {
    expect(CastDiscovery.parseAnswer(_answer(withAddress: false), sender: '192.168.1.99')!.host, '192.168.1.99');
  });

  test('a speaker cannot show a video', () {
    expect(CastDiscovery.parseAnswer(_answer(capabilities: '4'), sender: '192.168.1.99'), isNull);
  });

  test('its own question, noise and broken packets are not receivers', () {
    expect(CastDiscovery.parseAnswer(CastDiscovery.buildQuestion(), sender: '10.0.0.1'), isNull);
    expect(CastDiscovery.parseAnswer(Uint8List(3), sender: '10.0.0.1'), isNull);
    final whole = _answer();
    for (var length = 0; length < whole.length; length++) {
      CastDiscovery.parseAnswer(Uint8List.sublistView(whole, 0, length), sender: '10.0.0.1');
    }
    // A name that points at itself must not spin.
    final looped = Uint8List.fromList([0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0xc0, 12]);
    expect(CastDiscovery.parseAnswer(looped, sender: '10.0.0.1'), isNull);
  });
}
