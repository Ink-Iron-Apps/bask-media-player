import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'app_exit_service.dart';
import 'app_update_service.dart';
import 'portable_mode.dart';

/// Replaces a portable Windows copy with a downloaded one.
///
/// A running program cannot overwrite its own files, so the swap is left to a
/// script that waits for this process to end. It moves the old files aside
/// before putting the new ones in, and puts them back if anything goes wrong,
/// so a copy that could not be updated is still a copy that runs.
///
/// `bask-data` is never touched, and neither is any file the new version does
/// not bring one of: somebody's own files may be sitting in the folder.
class PortableUpdater {
  PortableUpdater._();

  /// Set aside and restored by name. Kept to plain ASCII, because Windows
  /// PowerShell reads a script without a byte order mark in the machine's own
  /// code page. Paths arrive as arguments for the same reason.
  @visibleForTesting
  static const String script = r"""
param(
  [Parameter(Mandatory)][int]$AppId,
  [Parameter(Mandatory)][string]$Source,
  [Parameter(Mandatory)][string]$Target,
  [Parameter(Mandatory)][string]$Aside,
  [Parameter(Mandatory)][string]$Executable
)
$ErrorActionPreference = 'Stop'

$app = Get-Process -Id $AppId -ErrorAction SilentlyContinue
if ($app -and -not $app.WaitForExit(90000)) { exit 1 }

if (Test-Path -LiteralPath $Aside) { Remove-Item -LiteralPath $Aside -Recurse -Force }
New-Item -ItemType Directory -Path $Aside -Force | Out-Null

# A virus scanner can hold a file for a moment after the program that used it
# has gone.
function Move-Patiently($From, $To) {
  for ($try = 1; ; $try++) {
    try { Move-Item -LiteralPath $From -Destination $To; return }
    catch { if ($try -ge 20) { throw }; Start-Sleep -Milliseconds 500 }
  }
}

$placed = @()
$code = 0
try {
  foreach ($item in Get-ChildItem -LiteralPath $Source -Force) {
    if ($item.Name -eq 'bask-data') { continue }
    $there = Join-Path $Target $item.Name
    if (Test-Path -LiteralPath $there) { Move-Patiently $there (Join-Path $Aside $item.Name) }
    $placed += $item.Name
    Move-Patiently $item.FullName $there
  }
} catch {
  $code = 2
  foreach ($name in $placed) {
    $there = Join-Path $Target $name
    $old = Join-Path $Aside $name
    if (Test-Path -LiteralPath $there) { Remove-Item -LiteralPath $there -Recurse -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $old) { Move-Item -LiteralPath $old -Destination $there -ErrorAction SilentlyContinue }
  }
}

Start-Process -FilePath (Join-Path $Target $Executable) -WorkingDirectory $Target
if ($code -eq 0) { Remove-Item -LiteralPath $Aside, $Source -Recurse -Force -ErrorAction SilentlyContinue }
exit $code
""";

  /// Unpacks [archive], hands over to the script and closes the app.
  static Future<void> replaceAndRestart(File archive) async {
    final data = PortableMode.root;
    if (data == null) throw const AppUpdateException('Only a portable copy can replace itself.');

    // Inside the portable folder, so that every move is a rename on one disk.
    final work = Directory(p.join(data.path, 'update'));
    if (work.existsSync()) await work.delete(recursive: true);
    final unpacked = await Directory(p.join(work.path, 'new')).create(recursive: true);

    final system = p.join(Platform.environment['SystemRoot'] ?? r'C:\Windows', 'System32');
    final unpack = await Process.run(p.join(system, 'tar.exe'), ['-xf', archive.path, '-C', unpacked.path]);
    final executable = p.basename(Platform.resolvedExecutable);
    final source = bundleIn(unpacked, executable: executable);
    if (unpack.exitCode != 0 || source == null) {
      throw const AppUpdateException('The download could not be unpacked.');
    }
    await archive.delete();

    final swap = await File(p.join(work.path, 'swap.ps1')).writeAsString(script);
    await Process.start(p.join(system, 'WindowsPowerShell', 'v1.0', 'powershell.exe'), [
      '-NoProfile',
      '-NonInteractive',
      '-WindowStyle',
      'Hidden',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      swap.path,
      '-AppId',
      '$pid',
      '-Source',
      source.path,
      '-Target',
      p.dirname(Platform.resolvedExecutable),
      '-Aside',
      p.join(work.path, 'previous'),
      '-Executable',
      executable,
    ], mode: ProcessStartMode.detached);
    await AppExitService.requestGracefulExit();
  }

  /// The folder of an unpacked release that is the app: the one with the
  /// executable, its libraries' folder and the portable marker. Anything less
  /// is not a build to replace a working one with.
  @visibleForTesting
  static Directory? bundleIn(Directory unpacked, {required String executable}) {
    for (final directory in [unpacked, ...unpacked.listSync().whereType<Directory>()]) {
      if (File(p.join(directory.path, executable)).existsSync() &&
          File(p.join(directory.path, PortableMode.markerFileName)).existsSync() &&
          Directory(p.join(directory.path, 'data')).existsSync()) {
        return directory;
      }
    }
    return null;
  }
}
