// Checking for a newer version of Akshara.
//
// This is the only code that uses the internet. It runs when the user asks
// for it, or once a day if the user turned that on (the app asks once and
// does nothing until then). It reads the number of the latest release from
// one fixed address at GitHub over HTTPS and sends nothing about the user,
// the computer, the documents or the installed version. Only a plain version
// number is taken from the answer; the page to download from is fixed, and
// nothing is ever downloaded or installed by Akshara.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import 'native.dart';
import 'paths.dart';

/// Where the latest (published, not preview) release is described.
final Uri latestReleaseApi = Uri.https('api.github.com', '/repos/revurpk/akshara/releases/latest');

/// Largest answer that is read, and the longest time it may take.
const _maxAnswer = 1 << 20;
const _timeout = Duration(seconds: 15);

/// A version such as 0.3.4.
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch);

  final int major, minor, patch;

  /// Parses exactly `1.2.3` or `v1.2.3`; null for anything else.
  static AppVersion? parse(Object? text) {
    final m = text is String ? RegExp(r'^v?(\d{1,5})\.(\d{1,5})\.(\d{1,5})$').firstMatch(text) : null;
    return m == null ? null : AppVersion(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }

  @override
  int compareTo(AppVersion o) {
    final a = major.compareTo(o.major), b = minor.compareTo(o.minor);
    return a != 0 ? a : (b != 0 ? b : patch.compareTo(o.patch));
  }

  /// The page with the release notes and downloads.
  Uri get page => Uri.https('github.com', '/revurpk/akshara/releases/tag/v$this');

  @override
  String toString() => '$major.$minor.$patch';
}

/// The version in GitHub's description of a release; throws a
/// [FormatException] if there is none.
AppVersion parseRelease(String answer) {
  final data = jsonDecode(answer);
  if (data is Map<String, dynamic> && data['draft'] != true && data['prerelease'] != true) {
    final version = AppVersion.parse(data['tag_name']);
    if (version != null) return version;
  }
  throw const FormatException('unexpected answer');
}

Future<String> _fetchLatest() async {
  final client = HttpClient()
    ..connectionTimeout = _timeout
    ..userAgent = 'Akshara-Office';
  try {
    return await Future(() async {
      final request = await client.getUrl(latestReleaseApi);
      request
        ..followRedirects = false
        ..headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) throw HttpException('HTTP ${response.statusCode}');
      final bytes = BytesBuilder(copy: false);
      await for (final part in response) {
        bytes.add(part);
        if (bytes.length > _maxAnswer) throw const HttpException('the answer is too long');
      }
      return utf8.decode(bytes.takeBytes());
    }).timeout(_timeout);
  } finally {
    client.close(force: true);
  }
}

class UpdateChecker extends ChangeNotifier {
  UpdateChecker({this.fetch = _fetchLatest});

  static UpdateChecker instance = UpdateChecker();

  /// Reads the description of the latest release.
  final Future<String> Function() fetch;

  Settings? _store;
  AppVersion? _current;
  DateTime? _tried;
  bool _dismissed = false;

  bool checking = false;

  /// Why the last check failed, or null.
  String? error;

  /// Whether a check succeeded since the app started.
  bool checked = false;

  void load(Settings store, {AppVersion? current}) {
    _store = store;
    _current = current ?? _installed();
    notifyListeners();
  }

  static AppVersion? _installed() {
    try {
      return AppVersion.parse((core({'op': 'version'}) as Map<String, dynamic>)['version']);
    } catch (_) {
      return null; // the app shows that the core cannot be loaded
    }
  }

  AppVersion? get current => _current;

  /// Whether to check once a day; null until the user has decided.
  bool? get automatic {
    final v = _store?.value('update_check');
    return v is bool ? v : null;
  }

  set automatic(bool? on) {
    _store?.setValue('update_check', on);
    notifyListeners();
    unawaited(checkIfDue());
  }

  /// The latest version if it is newer than this one.
  AppVersion? get available {
    final latest = AppVersion.parse(_store?.value('update_latest'));
    final current = _current;
    return latest != null && current != null && latest.compareTo(current) > 0 ? latest : null;
  }

  /// [available], unless the user skipped it or chose to decide later.
  AppVersion? get recommended {
    final v = available;
    return v == null || _dismissed || _store?.value('update_skipped') == '$v' ? null : v;
  }

  /// Hides the recommendation until the app is started again.
  void later() {
    _dismissed = true;
    notifyListeners();
  }

  /// Never recommends this version again (but newer ones).
  void skip() {
    _store?.setValue('update_skipped', '$available');
    notifyListeners();
  }

  /// Checks if the user allowed it and the last check was a day ago. After
  /// a failure (no internet, for example) it waits an hour.
  Future<void> checkIfDue() async {
    if (automatic != true || _store == null) return;
    final now = DateTime.now();
    bool recent(DateTime? time, Duration d) => time != null && !time.isAfter(now) && now.difference(time) < d;
    final last = _store?.value('update_checked');
    DateTime? lastTime;
    if (last is int && last > 0 && last <= now.millisecondsSinceEpoch) lastTime = DateTime.fromMillisecondsSinceEpoch(last);
    if (recent(lastTime, const Duration(days: 1)) || recent(_tried, const Duration(hours: 1))) return;
    await check();
  }

  Future<void> check() async {
    if (checking) return;
    _tried = DateTime.now();
    checking = true;
    error = null;
    notifyListeners();
    try {
      final latest = parseRelease(await fetch());
      _store
        ?..setValue('update_latest', '$latest')
        ..setValue('update_checked', DateTime.now().millisecondsSinceEpoch);
      checked = true;
      _dismissed = false;
    } on TimeoutException {
      error = t('GitHub did not answer in time.');
    } on FormatException {
      error = t('GitHub gave an unexpected answer.');
    } on IOException catch (e) {
      error = switch (e) {
        HttpException() => e.message,
        TlsException() => e.osError?.message ?? e.message,
        _ => t('GitHub could not be reached. Is this device connected to the internet?'),
      };
    } finally {
      checking = false;
      notifyListeners();
    }
  }
}

/// Opens the page of [version] in the browser, or shows its address.
Future<void> openReleasePage(BuildContext context, AppVersion version) async {
  final url = '${version.page}';
  final command = Platform.isWindows ? 'explorer.exe' : (Platform.isMacOS ? 'open' : (Platform.isLinux ? 'xdg-open' : null));
  if (command != null) {
    try {
      await Process.start(command, [url], mode: ProcessStartMode.detached);
      return;
    } on ProcessException {
      // Show the address instead.
    }
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(t('Open this page in your browser')),
      content: SelectableText(url),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(t('Close'))),
        FilledButton(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: url));
            Navigator.pop(c);
          },
          child: Text(t('Copy')),
        ),
      ],
    ),
  );
}

/// What to know before updating on this platform, if anything.
String? updateWarning({bool? android}) => (android ?? Platform.isAndroid)
    ? t('Copy your documents to a computer first. On Android the old version must be uninstalled before the new one is installed, and that deletes the documents stored in Akshara.')
    : null;

/// Recommends a newer version, above the document. Takes no space otherwise.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final updates = UpdateChecker.instance;
    return ListenableBuilder(
      listenable: updates,
      builder: (context, _) {
        final version = updates.recommended;
        if (version == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final warning = updateWarning();
        return Material(
          color: theme.colorScheme.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(Icons.system_update_alt, size: 20, color: theme.colorScheme.onSecondaryContainer),
                Text(
                  t('Akshara {latest} is available (you have {current}). Updating is recommended: new versions also fix security problems.', {
                    'latest': version,
                    'current': updates.current,
                  }),
                  style: TextStyle(color: theme.colorScheme.onSecondaryContainer),
                ),
                if (warning != null)
                  Text(warning, style: TextStyle(color: theme.colorScheme.onSecondaryContainer, fontWeight: FontWeight.bold)),
                FilledButton(onPressed: () => openReleasePage(context, version), child: Text(t('Get the update'))),
                TextButton(onPressed: updates.later, child: Text(t('Later'))),
                TextButton(onPressed: updates.skip, child: Text(t('Skip this version'))),
              ],
            ),
          ),
        );
      },
    );
  }
}

String _privacyText() => t(
      'Once a day, Akshara asks GitHub for the number of the latest version. Nothing about you or your documents is sent; like every website, GitHub sees your internet address. Akshara never downloads or installs anything by itself.',
    );

/// Asks once, on the home screen, whether to check automatically.
class UpdateQuestion extends StatelessWidget {
  const UpdateQuestion({super.key});

  @override
  Widget build(BuildContext context) {
    final updates = UpdateChecker.instance;
    return ListenableBuilder(
      listenable: updates,
      builder: (context, _) => updates.automatic != null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.only(bottom: 28),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(t('Check for new versions automatically?'), style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 4),
                      Text(_privacyText()),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [
                          FilledButton(onPressed: () => updates.automatic = true, child: Text(t('Check automatically'))),
                          TextButton(onPressed: () => updates.automatic = false, child: Text(t('No, thanks'))),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// The update settings in the About dialog.
class UpdateSettings extends StatelessWidget {
  const UpdateSettings({super.key});

  @override
  Widget build(BuildContext context) {
    final updates = UpdateChecker.instance;
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: updates,
      builder: (context, _) {
        final version = updates.available;
        final warning = updateWarning();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Divider(height: 32),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(t('Check for new versions automatically')),
              subtitle: Text(_privacyText()),
              value: updates.automatic ?? false,
              onChanged: (on) => updates.automatic = on,
            ),
            if (updates.error != null)
              Text(t('The check failed: {error}', {'error': updates.error}), style: TextStyle(color: theme.colorScheme.error))
            else if (version != null) ...[
              Text(t('Akshara {latest} is available. Updating is recommended.', {'latest': version}), style: theme.textTheme.titleSmall),
              if (warning != null) Text(warning),
            ] else if (updates.checked)
              Text(t('You have the latest version.')),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton(
                  onPressed: updates.checking ? null : updates.check,
                  child: Text(updates.checking ? t('Checking…') : t('Check now')),
                ),
                if (version != null) FilledButton(onPressed: () => openReleasePage(context, version), child: Text(t('Get the update'))),
              ],
            ),
          ],
        );
      },
    );
  }
}
