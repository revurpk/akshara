// Writer dialogs for fonts and colours at every scope (selected text, whole
// paragraphs, a page style, the whole document) and for managing page
// styles: their names, fonts, text and paper colours, and which pages use
// them.

import 'package:material_ui/material_ui.dart';

import '../core/fonts.dart';
import '../core/native.dart';
import '../l10n/l10n.dart';
import 'page_look.dart';

/// Text colours offered (null = automatic).
const textColorChoices = <Color?>[
  null, Color(0xFF000000), Color(0xFF404040), Color(0xFF7F7F7F), Color(0xFFC00000), Color(0xFFE36C09),
  Color(0xFF9C6500), Color(0xFF00843D), Color(0xFF1F5FBF), Color(0xFF6A3FA0), Color(0xFFFFFFFF),
];

/// Paper colours offered (null = white).
const paperColorChoices = <Color?>[
  null, Color(0xFFFFF8E1), Color(0xFFFFF4D6), Color(0xFFE8F5E9), Color(0xFFE3F2FD), Color(0xFFFCE4EC),
  Color(0xFFF3E5F5), Color(0xFFECEFF1), Color(0xFF263238), Color(0xFF1B2A41),
];

/// Text that shows a font's letters in the supported scripts.
const _sample = 'Aa Bb 123  अक्षर  অক্ষর  ଅକ୍ଷର  అక్షర  அக்ஷர  ಅಕ್ಷರ  അക്ഷര';

String hexOfColor(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

/// Picks a font: automatic (null), a bundled font, or any installed font
/// by name.
class FontPicker extends StatefulWidget {
  const FontPicker({super.key, required this.value, required this.onChanged});

  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  State<FontPicker> createState() => _FontPickerState();
}

class _FontPickerState extends State<FontPicker> {
  static const _other = '\u0000other';
  late final _name = TextEditingController(text: _isBundled(widget.value) ? '' : widget.value ?? '');
  late bool _typing = widget.value != null && !_isBundled(widget.value);

  static bool _isBundled(String? v) => v == null || documentFonts.any((f) => f.$1 == v);

  @override
  void didUpdateWidget(FontPicker old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value && !_typing) {
      _typing = !_isBundled(widget.value);
      if (_typing) _name.text = widget.value ?? '';
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = _typing ? _other : (widget.value ?? '');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      DropdownButtonFormField<String>(
        initialValue: selected,
        isExpanded: true,
        decoration: InputDecoration(labelText: t('Font')),
        items: [
          DropdownMenuItem(value: '', child: Text(t('Automatic'))),
          for (final (name, family) in documentFonts)
            DropdownMenuItem(value: name, child: Text(name, style: TextStyle(fontFamily: family), overflow: TextOverflow.ellipsis)),
          DropdownMenuItem(value: _other, child: Text(t('Other font…'))),
        ],
        onChanged: (v) {
          if (v == null) return;
          setState(() => _typing = v == _other);
          if (v == _other) {
            if (_name.text.trim().isNotEmpty) widget.onChanged(_name.text.trim());
          } else {
            widget.onChanged(v.isEmpty ? null : v);
          }
        },
      ),
      if (_typing)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: TextField(
            controller: _name,
            autofocus: true,
            decoration: InputDecoration(labelText: t('Font name'), border: const OutlineInputBorder(), isDense: true),
            onChanged: (v) => widget.onChanged(v.trim().isEmpty ? null : v.trim()),
          ),
        ),
    ]);
  }
}

/// A row of colour swatches; the null entry is "automatic".
class ColorPicker extends StatelessWidget {
  const ColorPicker({super.key, required this.label, required this.colors, required this.value, required this.onChanged});

  final String label;
  final List<Color?> colors;
  final Color? value;
  final ValueChanged<Color?> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(label, style: theme.textTheme.bodySmall),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final c in colors)
          Tooltip(
            message: c == null ? t('Automatic') : hexOfColor(c),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => onChanged(c),
              child: Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: c ?? theme.colorScheme.surface,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: c?.toARGB32() == value?.toARGB32() ? theme.colorScheme.primary : theme.colorScheme.outline,
                    width: c?.toARGB32() == value?.toARGB32() ? 3 : 1,
                  ),
                ),
                child: c == null ? Icon(Icons.format_color_reset, size: 16, color: theme.colorScheme.onSurface) : null,
              ),
            ),
          ),
      ]),
    ]);
  }
}

/// A small page showing a font and colours.
class LookPreview extends StatelessWidget {
  const LookPreview({super.key, required this.look});

  final PageLook look;

  @override
  Widget build(BuildContext context) {
    final style = look.apply(const TextStyle(fontSize: 15, height: 1.4), const Color(0xFF000000));
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: look.background ?? Colors.white,
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        boxShadow: const [BoxShadow(blurRadius: 3, color: Color(0x22000000))],
      ),
      child: Text(_sample, style: style, maxLines: 3, overflow: TextOverflow.fade),
    );
  }
}

/// Where a font and colour choice applies.
enum FontScope { selection, paragraphs, pageStyle, document }

/// A font and colour choice. Only what the user touched is changed for text
/// (other attributes of the selection stay); styles and the document get
/// both values.
class FontChoice {
  const FontChoice(this.scope, this.font, this.color, {required this.fontChanged, required this.colorChanged});

  final FontScope scope;
  final String? font;
  final Color? color;
  final bool fontChanged;
  final bool colorChanged;

  /// The `writer.format_range` patch for text scopes.
  Map<String, Object?> get patch => {
        if (fontChanged) 'font': font,
        if (colorChanged) 'color': color == null ? null : hexOfColor(color!),
      };
}

/// The current font and colour of each scope, to start the dialog with.
typedef ScopeValues = Map<FontScope, (String?, Color?)>;

/// Fonts and colours for the selected text, whole paragraphs, the current
/// page's style or the whole document. Returns null when cancelled.
Future<FontChoice?> showFontsDialog(
  BuildContext context, {
  required ScopeValues values,
  required String? pageStyle,
  FontScope initial = FontScope.selection,
}) {
  return showDialog<FontChoice>(
    context: context,
    builder: (_) => _FontsDialog(values: values, pageStyle: pageStyle, initial: initial),
  );
}

class _FontsDialog extends StatefulWidget {
  const _FontsDialog({required this.values, required this.pageStyle, required this.initial});

  final ScopeValues values;
  final String? pageStyle;
  final FontScope initial;

  @override
  State<_FontsDialog> createState() => _FontsDialogState();
}

class _FontsDialogState extends State<_FontsDialog> {
  late FontScope _scope = widget.initial;
  late String? _font = widget.values[_scope]?.$1;
  late Color? _color = widget.values[_scope]?.$2;
  bool _fontChanged = false, _colorChanged = false;
  int _picker = 0; // rebuilds the font picker when the scope changes

  void _setScope(FontScope s) => setState(() {
        _scope = s;
        _font = widget.values[s]?.$1;
        _color = widget.values[s]?.$2;
        _fontChanged = _colorChanged = false;
        _picker++;
      });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scopes = <(FontScope, String)>[
      (FontScope.selection, t('Selected text')),
      (FontScope.paragraphs, t('Whole paragraphs')),
      if (widget.pageStyle != null) (FontScope.pageStyle, t('Pages with the style “{name}”', {'name': widget.pageStyle!})),
      (FontScope.document, t('Whole document')),
    ];
    return AlertDialog(
      title: Text(t('Fonts and colours')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Text(t('Apply to'), style: theme.textTheme.bodySmall),
            RadioGroup<FontScope>(
              groupValue: _scope,
              onChanged: (v) => v == null ? null : _setScope(v),
              child: Column(children: [
                for (final (s, label) in scopes)
                  RadioListTile<FontScope>(value: s, title: Text(label), dense: true, contentPadding: EdgeInsets.zero),
              ]),
            ),
            const SizedBox(height: 8),
            FontPicker(
              key: ValueKey(_picker),
              value: _font,
              onChanged: (f) => setState(() {
                _font = f;
                _fontChanged = true;
              }),
            ),
            const SizedBox(height: 16),
            ColorPicker(
              label: t('Text colour'),
              colors: textColorChoices,
              value: _color,
              onChanged: (c) => setState(() {
                _color = c;
                _colorChanged = true;
              }),
            ),
            const SizedBox(height: 16),
            LookPreview(look: PageLook(font: _font, color: _color)),
            const SizedBox(height: 8),
            Text(
              t('Automatic: text takes the font and colour of its page style, and the page style those of the document.'),
              style: theme.textTheme.bodySmall,
            ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Cancel'))),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            FontChoice(_scope, _font, _color, fontChanged: _fontChanged, colorChanged: _colorChanged),
          ),
          child: Text(t('Apply')),
        ),
      ],
    );
  }
}

/// What the page styles dialog did.
class PageStylesOutcome {
  const PageStylesOutcome({this.newPageAt});

  /// Block index of the page break it inserted, if any.
  final int? newPageAt;
}

/// Manages the document's page styles: add, rename, delete, change their
/// font, text and paper colours, use one for the page [page] (0-based), or
/// start a new page with one by inserting a page break at block
/// [insertAt]. Changes go to the core as they are made (each undoable);
/// returns null if nothing changed.
Future<PageStylesOutcome?> showPageStylesDialog(BuildContext context, {required int doc, required int page, int? insertAt}) {
  return showDialog<PageStylesOutcome>(
    context: context,
    builder: (_) => _PageStylesDialog(doc: doc, page: page, insertAt: insertAt),
  );
}

class _PageStylesDialog extends StatefulWidget {
  const _PageStylesDialog({required this.doc, required this.page, this.insertAt});

  final int doc;
  final int page;
  final int? insertAt;

  @override
  State<_PageStylesDialog> createState() => _PageStylesDialogState();
}

class _PageStylesDialogState extends State<_PageStylesDialog> {
  List<Map<String, dynamic>> _styles = [];
  int _pageStyle = 0;
  int _selected = 0;
  final _name = TextEditingController();
  String? _error;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load(select: null);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Map<String, dynamic> get _style => _styles[_selected];

  /// Reloads the styles; selects [select] by name, else this page's style.
  void _load({String? select}) {
    final got = core({'op': 'writer.page_styles', 'doc': widget.doc}) as Map<String, dynamic>;
    final looks = PageLooks.fromJson(got);
    _styles = ((got['page_styles'] as List<dynamic>?) ?? const []).cast<Map<String, dynamic>>();
    _pageStyle = looks.styleOf(widget.page);
    final i = select == null ? -1 : _styles.indexWhere((s) => s['name'] == select);
    _selected = i >= 0 ? i : _pageStyle;
    _name.text = _style['name'] as String;
  }

  /// Runs a core request; errors are shown in the dialog.
  bool _run(Map<String, Object?> request) {
    try {
      core({'doc': widget.doc, ...request});
      _changed = true;
      _error = null;
      return true;
    } on CoreError catch (e) {
      setState(() => _error = e.message);
      return false;
    }
  }

  /// Saves the selected style with [font], [color] and [background]
  /// replaced where given, and the name from the text field.
  bool _save({Object? font = _keep, Object? color = _keep, Object? background = _keep}) {
    final s = _style;
    final old = s['name'] as String;
    final name = _name.text.trim();
    Object? pick(Object? v, String key) => identical(v, _keep) ? s[key] : v;
    final ok = _run({
      'op': 'writer.page_style',
      'old': old,
      'name': name.isEmpty ? old : name,
      'font': pick(font, 'font'),
      'color': pick(color, 'color'),
      'background': pick(background, 'background'),
    });
    setState(() => _load(select: ok ? (name.isEmpty ? old : name) : old));
    return ok;
  }

  static const _keep = Object();

  bool get _nameEdited => _name.text.trim().isNotEmpty && _name.text.trim() != _style['name'];

  /// Commits a pending rename before doing something else.
  bool _commitName() => !_nameEdited || _save();

  void _add() {
    if (!_commitName()) return;
    final names = _styles.map((s) => s['name']).toSet();
    var n = _styles.length + 1;
    while (names.contains(t('Page style {n}', {'n': '$n'}))) {
      n++;
    }
    final name = t('Page style {n}', {'n': '$n'});
    if (_run({'op': 'writer.page_style', 'name': name})) setState(() => _load(select: name));
  }

  void _delete() {
    if (_run({'op': 'writer.remove_page_style', 'name': _style['name']})) setState(() => _load());
  }

  void _useForPage() {
    if (!_commitName()) return;
    final name = _style['name'] as String;
    if (_run({'op': 'writer.set_page_style', 'page': widget.page, 'name': name})) setState(() => _load(select: name));
  }

  void _newPage() {
    if (!_commitName()) return;
    final at = widget.insertAt!;
    if (_run({'op': 'writer.insert_page_break', 'at': at, 'style': _style['name']})) {
      Navigator.pop(context, PageStylesOutcome(newPageAt: at));
    }
  }

  void _close() {
    if (!_commitName()) return;
    Navigator.pop(context, _changed ? const PageStylesOutcome() : null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = _style;
    final look = PageLook(font: s['font'] as String?, color: parseHexColor(s['color']), background: parseHexColor(s['background']));
    final list = ListView(
      shrinkWrap: true,
      children: [
        for (var i = 0; i < _styles.length; i++)
          ListTile(
            dense: true,
            selected: i == _selected,
            leading: Container(
              width: 18,
              height: 24,
              decoration: BoxDecoration(
                color: parseHexColor(_styles[i]['background']) ?? Colors.white,
                border: Border.all(color: theme.colorScheme.outline),
              ),
            ),
            title: Text(_styles[i]['name'] as String, overflow: TextOverflow.ellipsis),
            subtitle: i == _pageStyle ? Text(t('This page')) : null,
            onTap: () {
              if (i == _selected || !_commitName()) return;
              setState(() {
                _selected = i;
                _name.text = _styles[i]['name'] as String;
              });
            },
          ),
      ],
    );
    final editor = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      TextField(
        controller: _name,
        decoration: InputDecoration(labelText: t('Name'), border: const OutlineInputBorder(), isDense: true),
        onSubmitted: (_) => _commitName(),
      ),
      const SizedBox(height: 12),
      FontPicker(key: ValueKey('font-$_selected-${s['name']}'), value: s['font'] as String?, onChanged: (f) => _save(font: f)),
      const SizedBox(height: 12),
      ColorPicker(
        label: t('Text colour'),
        colors: textColorChoices,
        value: parseHexColor(s['color']),
        onChanged: (c) => _save(color: c == null ? null : hexOfColor(c)),
      ),
      const SizedBox(height: 12),
      ColorPicker(
        label: t('Page colour'),
        colors: paperColorChoices,
        value: parseHexColor(s['background']),
        onChanged: (c) => _save(background: c == null ? null : hexOfColor(c)),
      ),
      const SizedBox(height: 12),
      LookPreview(look: look),
      if (_error != null) ...[
        const SizedBox(height: 8),
        Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
      ],
    ]);
    final wide = MediaQuery.sizeOf(context).width > 640;
    return AlertDialog(
      title: Text(t('Page styles')),
      content: SizedBox(
        width: wide ? 620 : 400,
        child: SingleChildScrollView(
          child: wide
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 200, child: list),
                  const SizedBox(width: 16),
                  Expanded(child: editor),
                ])
              : Column(mainAxisSize: MainAxisSize.min, children: [list, const Divider(), editor]),
        ),
      ),
      actions: [
        Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.end, children: [
          TextButton.icon(onPressed: _add, icon: const Icon(Icons.add), label: Text(t('New page style'))),
          TextButton.icon(
            onPressed: _selected == 0 ? null : _delete,
            icon: const Icon(Icons.delete_outline),
            label: Text(t('Delete')),
          ),
          OutlinedButton(onPressed: _selected == _pageStyle ? null : _useForPage, child: Text(t('Use for this page'))),
          if (widget.insertAt != null) OutlinedButton(onPressed: _newPage, child: Text(t('Start a new page with this style'))),
          FilledButton(onPressed: _close, child: Text(t('Close'))),
        ]),
      ],
    );
  }
}
