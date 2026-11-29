// Checking for a newer version of Akshara.
//
// This is the only code that uses the internet. It runs when the user asks
// for it, or once a day if the user turned that on (the app asks once and
// does nothing until then). It reads the number of the latest release from
// one fixed address at GitHub over HTTPS and sends nothing about the user,
// the computer, the documents or the installed version. The page to download
// from is fixed, and nothing is ever downloaded or installed by Akshara.
//
// In builds with a public key, GitHub is not trusted: the release must be signed with a key of the makers
// of Akshara, which is never on GitHub (see crates/release). The version is
// taken from the signed part of the release notes, and that part is kept to
// check downloaded files. Signing is optional, though: builds without a public
// key use the plain version number instead, and so trust GitHub.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import 'file_dialog.dart';
import 'look.dart';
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

/// The version and notes in GitHub's description of a release; throws a
/// [FormatException] if it is not a published release with a plain version.
({AppVersion version, String notes}) parseRelease(String answer) {
  final data = jsonDecode(answer);
  if (data is Map<String, dynamic> && data['draft'] != true && data['prerelease'] != true) {
    final version = AppVersion.parse(data['tag_name']);
    final notes = data['body'];
    if (version != null) return (version: version, notes: notes is String ? notes : '');
  }
  throw const FormatException('unexpected answer');
}

/// The part of release notes that [ReleaseSignatures.version] checks, or
/// null. Only this is kept, because the settings file has to stay small.
String? signedPart(String notes) {
  // GitHub may use either kind of line end.
  final part = RegExp(r'^-----BEGIN AKSHARA RELEASE-----$.*?^-----END AKSHARA RELEASE-----$', multiLine: true, dotAll: true)
      .stringMatch(notes.replaceAll('\r\n', '\n'));
  return part == null || part.length > 1 << 15 ? null : part;
}

/// Checks signatures with the keys built into the core.
class ReleaseSignatures {
  const ReleaseSignatures();

  /// Whether this build has keys, and so requires signatures.
  bool get required => core({'op': 'release.signed'}) == true;

  /// The version that [signed] describes; throws a [CoreError] unless its
  /// signature is valid.
  AppVersion version(String signed) {
    final r = core({'op': 'release.verify', 'notes': signed}) as Map<String, dynamic>;
    return AppVersion.parse(r['version'])!;
  }

  /// The name of the release's file with the content of the file at [path];
  /// throws a [CoreError] if there is none.
  Future<String> checkFile(String signed, String path) async =>
      await coreAsync({'op': 'release.check_file', 'notes': signed, 'path': path}) as String;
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

class _NotSigned implements Exception {
  const _NotSigned();
}

String _notSigned() => t('The latest release is not signed by the makers of Akshara. Do not install it.');

class UpdateChecker extends ChangeNotifier {
  UpdateChecker({this.fetch = _fetchLatest, this.signatures = const ReleaseSignatures()});

  static UpdateChecker instance = UpdateChecker();

  /// Reads the description of the latest release.
  final Future<String> Function() fetch;

  final ReleaseSignatures signatures;

  Settings? _store;
  AppVersion? _current;
  AppVersion? _latest;

  /// The signed part of the latest release's notes, if it was checked.
  String? get signed => _signed;
  String? _signed;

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
    _latest = null;
    _signed = null;
    try {
      if (signatures.required) {
        // Never the plain number, which a build without keys may have kept.
        final kept = store.value('update_signed');
        if (kept is String) {
          _latest = signatures.version(kept);
          _signed = kept;
        }
      } else {
        _latest = AppVersion.parse(store.value('update_latest'));
      }
    } catch (_) {
      // Not signed, or the core cannot be loaded: nothing to recommend.
    }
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
    final latest = _latest;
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
      final release = parseRelease(await fetch());
      if (signatures.required) {
        final part = signedPart(release.notes);
        // The tag is not signed; another version's signature does not count.
        if (part == null || signatures.version(part).compareTo(release.version) != 0) throw const _NotSigned();
        _signed = part;
      }
      _latest = release.version;
      _store
        ?..setValue('update_latest', '$_latest')
        ..setValue('update_signed', _signed)
        ..setValue('update_checked', DateTime.now().millisecondsSinceEpoch);
      checked = true;
      _dismissed = false;
    } on _NotSigned {
      error = _notSigned();
    } on CoreError {
      error = _notSigned();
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

/// Whether downloaded files can be checked: phones install them without
/// Akshara being able to read them.
bool get _canCheckFiles => UpdateChecker.instance.signed != null && !Platform.isAndroid && !Platform.isIOS;

/// Lets the user choose a downloaded file and says whether it is genuine.
Future<void> checkDownloadedFile(BuildContext context) async {
  final updates = UpdateChecker.instance;
  final signed = updates.signed;
  final version = updates.available;
  if (signed == null || version == null) return;
  final downloads = Directory('${homeDirectory()}${Platform.pathSeparator}Downloads');
  final path = await showDialog<String>(
    context: context,
    builder: (_) => FileDialog(
      title: t('Choose the downloaded file'),
      startDir: downloads.existsSync() ? downloads.path : documentsDirectory(),
      extensions: const {'exe', 'zip', 'gz', 'dmg', 'apk', 'ipa'},
    ),
  );
  if (path == null || !context.mounted) return;
  String title, message;
  var genuine = false;
  try {
    final name = await updates.signatures.checkFile(signed, path);
    genuine = true;
    title = t('This file is genuine');
    message = t('{name} is exactly the file that the makers of Akshara signed.', {'name': name});
  } on CoreError catch (e) {
    title = e.kind == 'io' ? t('Cannot open {name}', {'name': baseName(path)}) : t('Do not open this file');
    message = e.kind == 'io'
        ? e.message
        : t('It is not part of Akshara {version}, or it was changed or damaged. Delete it and download it again.', {'version': version});
  }
  if (!context.mounted) return;
  await showChoice<void>(
    context,
    icon: Icon(genuine ? Icons.verified_user_outlined : Icons.gpp_bad_outlined),
    title: title,
    message: message,
    choices: [DialogChoice(t('OK'), null, primary: true)],
  );
}

/// Opens the page of [version] in the browser, or shows its address.
Future<void> openReleasePage(BuildContext context, AppVersion version) async {
  if (_canCheckFiles) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(t('Before you install it, check the downloaded file: About → Check a downloaded file…')),
        duration: const Duration(seconds: 15),
      ),
    );
  }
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
                if (version != null && _canCheckFiles)
                  OutlinedButton(onPressed: () => checkDownloadedFile(context), child: Text(t('Check a downloaded file…'))),
              ],
            ),
          ],
        );
      },
    );
  }
}
