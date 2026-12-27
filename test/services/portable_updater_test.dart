import 'dart:io';

import 'package:bask/services/app_update_service.dart';
import 'package:bask/services/portable_updater.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('only a whole portable build is taken for one', () {
    final root = Directory.systemTemp.createTempSync('portable_updater');
    addTearDown(() => root.deleteSync(recursive: true));
    Directory? found() => PortableUpdater.bundleIn(root, executable: 'bask.exe');

    expect(found(), isNull);
    final bundle = Directory(p.join(root.path, 'Bask-v9.9.9-windows-x64'))..createSync();
    File(p.join(bundle.path, 'bask.exe')).createSync();
    Directory(p.join(bundle.path, 'data')).createSync();
    expect(found(), isNull, reason: 'without the marker it would lose sight of its own data');
    File(p.join(bundle.path, 'portable.txt')).createSync();
    expect(found()?.path, bundle.path);
  });

  test('the script is plain ASCII, which Windows PowerShell reads the same everywhere', () {
    expect(PortableUpdater.script.codeUnits.every((unit) => unit < 128), isTrue);
  });

  test('a release has a portable build once the Windows job has attached it', () {
    final apk = {'name': 'Bask-v9.9.9-arm64-v8a.apk'};
    final zip = {'name': 'Bask-v9.9.9-windows-x64-portable.zip'};
    expect(selectPortableAsset([apk]), isNull);
    expect(selectPortableAsset([apk, zip]), zip);
  });
}
