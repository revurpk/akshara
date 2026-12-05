// Programs and libraries are only started and loaded by their full path.

import 'dart:io';

import 'package:akshara/core/programs.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no program is started by its name', () {
    final calls = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final m in RegExp(r'Process\.(?:run|runSync|start)\(\s*([^,]+),').allMatches(f.readAsStringSync())) {
        calls.add('${f.uri.pathSegments.last}: ${m[1]!.trim()}');
      }
    }
    // Each of these variables has a full path. Check new ones before adding
    // them here.
    expect(calls, unorderedEquals(['programs.dart: opener', 'programs.dart: program', 'chat_files.dart: program']));
  });

  test('the system opens files with its own program', () {
    expect(openerOn('windows', {'SystemRoot': r'D:\WINNT'}), r'D:\WINNT\explorer.exe');
    for (final bad in [null, '', 'Windows', r'\\server\share', '.']) {
      expect(openerOn('windows', {'SystemRoot': ?bad}), r'C:\Windows\explorer.exe', reason: '$bad');
    }
    expect(openerOn('macos', {}), '/usr/bin/open');
    expect(openerOn('android', {}), isNull);
  });

  test('Windows system libraries are loaded from System32 by full path', () {
    expect(windowsSystemLibrary('comdlg32.dll', {'SystemRoot': r'D:\WINNT'}), r'D:\WINNT\System32\comdlg32.dll');
    for (final bad in [null, '', 'Windows', r'\\server\share', '.']) {
      expect(windowsSystemLibrary('gdi32.dll', {'SystemRoot': ?bad}), r'C:\Windows\System32\gdi32.dll', reason: '$bad');
    }
    // No library is opened by a bare .dll name anywhere.
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      expect(f.readAsStringSync(), isNot(contains(RegExp(r"DynamicLibrary\.open\('[^'/\\]*\.dll'\)"))), reason: f.path);
    }
  });

  test('programs are not looked for in relative folders', () {
    addTearDown(() => programDirectoryOverride = null);
    final dir = Directory.systemTemp.createTempSync('akshara-programs-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final name = Platform.isWindows ? 'tool.exe' : 'tool';
    File('${dir.path}${Platform.pathSeparator}$name').createSync();
    final current = Directory.current;
    addTearDown(() => Directory.current = current);
    Directory.current = dir;
    for (final relative in ['.', '']) {
      programDirectoryOverride = relative;
      expect(findProgram('tool'), isNull);
    }
    programDirectoryOverride = dir.path;
    expect(findProgram('tool'), endsWith(name));
    expect(() => runProgram('missing', []), throwsA(isA<ProcessException>()));
  });

  test('libraries of Akshara are only loaded from its own folder', () {
    final source = File('lib/core/native.dart').readAsStringSync();
    final names = [for (final m in RegExp(r"DynamicLibrary\.open\('([^']*)'\)").allMatches(source)) m[1]];
    // Android only has the libraries of the app.
    expect(names, ['libakshara.so']);
    expect(source, isNot(contains(RegExp(r"^\s*'(?:lib)?akshara\.", multiLine: true))));
  });
}
