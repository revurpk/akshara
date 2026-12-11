// Settings for voice input and the AI chat, kept in settings.json.

import 'package:material_ui/material_ui.dart';

import '../core/paths.dart';
import '../l10n/l10n.dart';

/// Voice input languages: Whisper codes, in menu order.
const voiceLanguages = <String>['en', 'te', 'hi', 'sa'];

/// The label for a voice language code ('auto' detects among them).
String voiceLanguageName(String code) => switch (code) {
      'en' => t('English'),
      'te' => t('Telugu'),
      'hi' => t('Hindi'),
      'sa' => t('Sanskrit'),
      _ => t('Detect language'),
    };

/// A two-letter badge for the toolbar.
String voiceLanguageBadge(String code) => switch (code) {
      'en' => 'EN',
      'te' => 'తె',
      'hi' => 'हि',
      'sa' => 'सं',
      _ => 'A',
    };

/// The local Ollama address used unless the user changes it.
const defaultOllamaUrl = 'http://127.0.0.1:11434';

/// The number parameters of the AI chat, as Ollama calls them, with their
/// range. The core checks the same ranges.
const aiParameters = <String, ({num min, num max, bool whole})>{
  'temperature': (min: 0, max: 2, whole: false),
  'num_ctx': (min: 512, max: 16 << 20, whole: true),
  'num_predict': (min: 1, max: 1 << 20, whole: true),
  'top_p': (min: 0, max: 1, whole: false),
  'top_k': (min: 0, max: 1000, whole: true),
  'repeat_penalty': (min: 0.1, max: 2, whole: false),
  'seed': (min: 0, max: 0x7fffffff, whole: true),
};

/// The values of the parameter "think".
const aiThinkModes = ['off', 'on', 'low', 'medium', 'high', 'max'];

/// Whether [value] can be used for the parameter [key].
bool isAiParameter(String key, Object? value) {
  if (key == 'think') return aiThinkModes.contains(value);
  final p = aiParameters[key];
  return p != null && value is num && (!p.whole || value is int) && value >= p.min && value <= p.max;
}

class AssistSettings extends ChangeNotifier {
  AssistSettings._();

  static final AssistSettings instance = AssistSettings._();

  Settings? _store;

  void load(Settings store) {
    _store = store;
    notifyListeners();
  }

  String? _str(String key) {
    final v = _store?.value(key);
    return v is String && v.isNotEmpty ? v : null;
  }

  void _set(String key, Object? value) {
    _store?.setValue(key, value);
    notifyListeners();
  }

  /// Path of the whisper.cpp model file, or null if none was chosen.
  String? get voiceModel => _str('voice_model');
  set voiceModel(String? path) => _set('voice_model', path);

  /// Which recogniser the microphone uses: 'whisper' (built in, the
  /// default) or 'system' (the operating system's on-device recogniser,
  /// see system_speech.dart).
  String get voiceEngine => _str('voice_engine') == 'system' ? 'system' : 'whisper';
  set voiceEngine(String engine) => _set('voice_engine', engine == 'system' ? 'system' : null);

  /// 'auto' or one of [voiceLanguages].
  String get voiceLanguage {
    final v = _str('voice_language');
    return v != null && (v == 'auto' || voiceLanguages.contains(v)) ? v : 'auto';
  }

  set voiceLanguage(String code) => _set('voice_language', code);

  /// Whether the AI chat (which talks to Ollama on this computer) is on.
  bool get aiEnabled => _store?.value('ai_enabled') == true;
  set aiEnabled(bool on) => _set('ai_enabled', on);

  /// Whether AI chats are saved on this computer. Change it with
  /// ChatStore.setSaving, which also writes or deletes the saved copies.
  bool get saveChats => _store?.value('ai_save_chats') != false;
  set saveChats(bool on) => _set('ai_save_chats', on ? null : false);

  /// Whether the AI chat learns notes about the user and uses them in later
  /// chats. Change it with MemoryStore.setEnabled.
  bool get aiMemory => _store?.value('ai_memory') == true;
  set aiMemory(bool on) => _set('ai_memory', on ? true : null);

  /// Whether the memory also reads files attached to chats; what it learns
  /// from them waits for the user. Change it with MemoryStore.setFilesEnabled.
  bool get aiMemoryFiles => _store?.value('ai_memory_files') == true;
  set aiMemoryFiles(bool on) => _set('ai_memory_files', on ? true : null);

  String get aiUrl => _str('ai_url') ?? defaultOllamaUrl;
  set aiUrl(String url) => _set('ai_url', url == defaultOllamaUrl ? null : url);

  String? get aiModel => _str('ai_model');
  set aiModel(String? name) => _set('ai_model', name);

  /// Whether Ollama passes chats with the model on to the internet. Ollama
  /// says so in the list of models, which [setModel] remembers; the names of
  /// its own cloud models are also known.
  bool get aiModelIsCloud => _isCloud(aiModel, 'ai_cloud_model');

  bool _isCloud(String? model, String key) =>
      model != null && (_str(key) == model || model.contains(RegExp(r':([^:]*-)?cloud$', caseSensitive: false)));

  void setModel(String? name, {required bool cloud}) {
    _store?.setValue('ai_cloud_model', cloud ? name : null);
    aiModel = name;
  }

  /// The model that reads scanned pages; null for the chat's. It is never
  /// changed automatically, or pages meant for a model on this computer
  /// could go to another one.
  String? get ocrModel => _str('ai_ocr_model');

  bool get ocrModelIsCloud => _isCloud(ocrModel, 'ai_ocr_cloud_model');

  void setOcrModel(String? name, {required bool cloud}) {
    _store?.setValue('ai_ocr_cloud_model', cloud ? name : null);
    _set('ai_ocr_model', name);
  }

  /// How the model answers: [aiParameters] and "think". What is missing is
  /// left to the model.
  Map<String, Object> get aiOptions {
    final v = _store?.value('ai_options');
    return {
      if (v is Map)
        for (final e in v.entries)
          if (e.key is String && isAiParameter(e.key as String, e.value)) e.key as String: e.value as Object,
    };
  }

  set aiOptions(Map<String, Object> options) => _set('ai_options', options.isEmpty ? null : options);
}
