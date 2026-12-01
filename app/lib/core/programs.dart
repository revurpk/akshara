// Starting other programs. Always by their full path: a name alone can stand
// for a program in the current folder. Windows looks there before its own
// folder, and it is the folder of the document when Akshara is started by
// opening one, so a download could bring its own "explorer.exe".
// (test/programs_test.dart checks that nothing else starts programs by name.)

import 'dart:io';

import 'package:material_ui/material_ui.dart' show visibleForTesting;

/// Overrides where [findProgram] looks.
@visibleForTesting
String? programDirectoryOverride;

/// The full path of an installed program, or null. Only looks in absolute
/// folders, never the current one.
String? findProgram(String name) {
  if (Platform.isAndroid || Platform.isIOS) return null;
  final override = programDirectoryOverride;
  final dirs = override != null
      ? [override]
      : [
          ...(Platform.environment['PATH'] ?? '').split(Platform.isWindows ? ';' : ':'),
          // Apps started from the Finder do not get the shell's PATH.
          if (Platform.isMacOS) ...['/opt/homebrew/bin', '/usr/local/bin'],
        ];
  for (final dir in dirs) {
    if (!Directory(dir).isAbsolute) continue;
    final path = '$dir${Platform.pathSeparator}$name${Platform.isWindows ? '.exe' : ''}';
    if (File(path).existsSync()) return path;
  }
  return null;
}

/// The full path of the program that opens files and web pages with the
/// system's default application, or null.
@visibleForTesting
String? openerOn(String system, Map<String, String> environment) {
  switch (system) {
    case 'windows':
      final windows = environment['SystemRoot'] ?? '';
      return '${windows.startsWith(RegExp(r'[A-Za-z]:\\')) ? windows : r'C:\Windows'}\\explorer.exe';
    case 'macos':
      return '/usr/bin/open';
    case 'linux':
      return findProgram('xdg-open');
    default:
      return null;
  }
}

/// Opens a file or a web page with the system's default application. Throws a
/// [ProcessException] if there is no way to do so.
Future<void> openWithSystem(String target) async {
  final opener = openerOn(Platform.operatingSystem, Platform.environment);
  if (opener == null) throw ProcessException('xdg-open', [target], 'not found');
  await Process.start(opener, [target], mode: ProcessStartMode.detached);
}

/// Runs an installed program. Throws a [ProcessException] if it is missing.
Future<ProcessResult> runProgram(String name, List<String> arguments) {
  final program = findProgram(name);
  if (program == null) throw ProcessException(name, arguments, 'not found');
  return Process.run(program, arguments);
}
