import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/di.dart';
import '../monetization/entitlement_service.dart';

enum AiProvider {
  gemini('Google Gemini', 'https://aistudio.google.com/app/apikey',
      'Free (15 RPM / 1,500 req/day)'),
  groq('Groq', 'https://console.groq.com/keys', 'Fast & Free (Llama 3.3 70B)'),
  openRouter('OpenRouter', 'https://openrouter.ai/keys', 'Multi-model hub'),
  github('GitHub Models', 'https://github.com/settings/tokens',
      'Free for GitHub users'),
  openAi(
      'OpenAI', 'https://platform.openai.com/api-keys', 'GPT-6.2 Sol / Luna'),
  anthropic(
      'Anthropic Claude', 'https://console.anthropic.com/', 'Claude Haiku 5.5'),
  unknown('Custom / Unknown', '', '');

  final String displayName;
  final String keyPortalUrl;
  final String description;

  const AiProvider(this.displayName, this.keyPortalUrl, this.description);
}

AiProvider detectAiProvider(String apiKey) {
  final clean = apiKey.trim();
  if (clean.startsWith('AIza') || clean.startsWith('AQ')) {
    return AiProvider.gemini;
  }
  if (clean.startsWith('gsk_')) return AiProvider.groq;
  if (clean.startsWith('sk-ant-')) return AiProvider.anthropic;
  if (clean.startsWith('sk-or-')) return AiProvider.openRouter;
  if (clean.startsWith('ghp_') || clean.startsWith('github_pat_')) {
    return AiProvider.github;
  }
  if (clean.startsWith('sk-')) return AiProvider.openAi;
  return AiProvider.unknown;
}

class AiException implements Exception {
  final String message;
  final int? statusCode;

  const AiException(this.message, [this.statusCode]);

  @override
  String toString() => message;
}

class AiService {
  static const _legacySecureApiKey = 'ai_user_api_key';
  static const _legacyPrefApiKey = 'ai_user_api_key';
  static const _secureKeyPrefix = 'ai_api_key_';
  static const _activeProviderKey = 'ai_active_provider';
  static const _modelPrefPrefix = 'ai_model_';
  static const _syncedModelsPrefix = 'ai_synced_models_';
  static const _syncedModelsTimestampPrefix = 'ai_synced_models_ts_';
  static const _dailyCountKey = 'ai_daily_usage_count';
  static const _dailyDateKey = 'ai_daily_usage_date';
  static const _dailyBonusKey = 'ai_daily_bonus_count';
  static const _dailyBonusDateKey = 'ai_daily_bonus_date';

  static const int freeDailyQuota = 3;
  static const Duration modelSyncTtl = Duration(hours: 24);

  static const List<AiProvider> supportedProviders = [
    AiProvider.gemini,
    AiProvider.groq,
    AiProvider.openRouter,
    AiProvider.github,
    AiProvider.openAi,
    AiProvider.anthropic,
  ];

  static const Map<AiProvider, List<String>> defaultModelsByProvider = {
    AiProvider.gemini: [
      'gemini-3.5-flash-lite',
      'gemini-3.8-flash',
      'gemini-4-hydrogen',
      'gemini-4-argon',
      'gemini-4-neon',
    ],
    AiProvider.groq: [
      'llama-3.3-70b-versatile',
      'llama-3.1-8b-instant',
      'openai/gpt-oss-120b',
      'openai/gpt-oss-20b',
    ],
    AiProvider.openRouter: [
      'openrouter/free',
      'google/gemma-4-31b-it:free',
      'nvidia/nemotron-3-ultra-550b-a55b:free',
      'anthropic/claude-sonnet-5-5',
      'openai/gpt-6.2-sol',
    ],
    AiProvider.github: [
      'gpt-6.2-sol',
      'gpt-6-luna',
      'Meta-Llama-3.3-70B-Instruct',
      'Phi-4',
    ],
    AiProvider.openAi: [
      'gpt-6-luna',
      'gpt-6.1-terra',
      'gpt-6.2-sol',
      'gpt-6.2-astra',
    ],
    AiProvider.anthropic: [
      'claude-haiku-5-5',
      'claude-sonnet-5-5',
      'claude-opus-5-5',
      'claude-fable-5-2',
    ],
  };

  static String maskApiKey(String key) {
    final clean = key.trim();
    if (clean.isEmpty) return '';
    if (clean.length <= 8) {
      return '•' * clean.length;
    }
    return '${clean.substring(0, 4)}••••${clean.substring(clean.length - 4)}';
  }

  static List<String> modelsForProvider(AiProvider provider) {
    return defaultModelsByProvider[provider] ?? const [];
  }

  static String defaultModelFor(AiProvider provider) {
    final list = modelsForProvider(provider);
    return list.isNotEmpty ? list.first : '';
  }

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secureStorage;
  final FlutterSecureStorage? _legacySecureStorage;
  final http.Client _client;

  final Map<AiProvider, String> _cachedKeys = {};
  bool _migratedLegacy = false;
  String? _workingGeminiModel;

  AiService({
    required SharedPreferences prefs,
    FlutterSecureStorage? secureStorage,
    http.Client? client,
  })  : _prefs = prefs,
        _secureStorage = secureStorage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(
                encryptedSharedPreferences: true,
                resetOnError: true,
              ),
            ),
        _legacySecureStorage =
            secureStorage == null ? const FlutterSecureStorage() : null,
        _client = client ?? http.Client();

  String _storageKeyFor(AiProvider provider) =>
      '$_secureKeyPrefix${provider.name}';

  Future<void> _migrateLegacyKeysIfNeeded() async {
    if (_migratedLegacy) return;
    _migratedLegacy = true;

    String? legacyKey;
    try {
      final fromEncrypted = await _secureStorage.read(key: _legacySecureApiKey);
      if (fromEncrypted != null && fromEncrypted.isNotEmpty) {
        legacyKey = fromEncrypted;
      }
    } catch (_) {}

    if (legacyKey == null && _legacySecureStorage != null) {
      try {
        final fromDefault =
            await _legacySecureStorage.read(key: _legacySecureApiKey);
        if (fromDefault != null && fromDefault.isNotEmpty) {
          legacyKey = fromDefault;
        }
      } catch (_) {}
    }

    final fromPrefs = _prefs.getString(_legacyPrefApiKey);
    if (fromPrefs != null && fromPrefs.isNotEmpty) {
      legacyKey ??= fromPrefs;
    }

    if (legacyKey != null && legacyKey.isNotEmpty) {
      final provider = detectAiProvider(legacyKey);
      final existing = await _readSecureKey(provider);
      if (existing == null || existing.isEmpty) {
        await _writeSecureKey(provider, legacyKey);
        _cachedKeys[provider] = legacyKey;
      }
      if (!_prefs.containsKey(_activeProviderKey)) {
        await _prefs.setString(_activeProviderKey, provider.name);
      }
    }

    try {
      await _secureStorage.delete(key: _legacySecureApiKey);
    } catch (_) {}
    if (_legacySecureStorage != null) {
      try {
        await _legacySecureStorage.delete(key: _legacySecureApiKey);
      } catch (_) {}
    }
    if (_prefs.containsKey(_legacyPrefApiKey)) {
      await _prefs.remove(_legacyPrefApiKey);
    }
  }

  Future<String?> _readSecureKey(AiProvider provider) async {
    final storageKey = _storageKeyFor(provider);
    try {
      final value = await _secureStorage.read(key: storageKey);
      if (value != null && value.isNotEmpty) {
        return value;
      }
    } catch (_) {}

    if (_legacySecureStorage != null) {
      try {
        final legacy = await _legacySecureStorage.read(key: storageKey);
        if (legacy != null && legacy.isNotEmpty) {
          await _secureStorage.write(key: storageKey, value: legacy);
          await _legacySecureStorage.delete(key: storageKey);
          return legacy;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<void> _writeSecureKey(AiProvider provider, String value) async {
    await _secureStorage.write(key: _storageKeyFor(provider), value: value);
  }

  Future<void> _deleteSecureKey(AiProvider provider) async {
    try {
      await _secureStorage.delete(key: _storageKeyFor(provider));
    } catch (_) {}
    if (_legacySecureStorage != null) {
      try {
        await _legacySecureStorage.delete(key: _storageKeyFor(provider));
      } catch (_) {}
    }
  }

  AiProvider? _parseProvider(String? name) {
    if (name == null || name.isEmpty) return null;
    for (final p in AiProvider.values) {
      if (p.name == name) return p;
    }
    return null;
  }

  Future<AiProvider> getActiveProvider() async {
    await _migrateLegacyKeysIfNeeded();
    final saved = _parseProvider(_prefs.getString(_activeProviderKey));
    if (saved != null) {
      final savedKey = await getApiKeyForProvider(saved);
      if (savedKey != null && savedKey.isNotEmpty) {
        return saved;
      }
    }

    for (final p in AiProvider.values) {
      final key = await getApiKeyForProvider(p);
      if (key != null && key.isNotEmpty) {
        await _prefs.setString(_activeProviderKey, p.name);
        return p;
      }
    }
    return AiProvider.unknown;
  }

  Future<void> setActiveProvider(AiProvider provider) async {
    await _prefs.setString(_activeProviderKey, provider.name);
  }

  Future<String?> getApiKeyForProvider(AiProvider provider) async {
    await _migrateLegacyKeysIfNeeded();
    final cached = _cachedKeys[provider];
    if (cached != null && cached.isNotEmpty) return cached;

    final key = await _readSecureKey(provider);
    if (key != null && key.isNotEmpty) {
      _cachedKeys[provider] = key;
      return key;
    }
    return null;
  }

  Future<void> setApiKeyForProvider(AiProvider provider, String apiKey) async {
    final clean = apiKey.trim();
    if (clean.isEmpty) {
      await removeApiKeyForProvider(provider);
      return;
    }

    _cachedKeys[provider] = clean;
    await _writeSecureKey(provider, clean);
    await _prefs.remove(_legacyPrefApiKey);

    if (provider == AiProvider.gemini) {
      _workingGeminiModel = null;
      await _prefs.remove('ai_working_gemini_model');
    }

    final currentActive = _parseProvider(_prefs.getString(_activeProviderKey));
    if (currentActive == null || currentActive == AiProvider.unknown) {
      await setActiveProvider(provider);
    }
  }

  Future<void> removeApiKeyForProvider(AiProvider provider) async {
    _cachedKeys.remove(provider);
    await _deleteSecureKey(provider);
    if (provider == AiProvider.gemini) {
      _workingGeminiModel = null;
      await _prefs.remove('ai_working_gemini_model');
    }

    final currentActive = _parseProvider(_prefs.getString(_activeProviderKey));
    if (currentActive == provider) {
      await _prefs.remove(_activeProviderKey);
      for (final p in AiProvider.values) {
        if (p == provider) continue;
        final nextKey = await getApiKeyForProvider(p);
        if (nextKey != null && nextKey.isNotEmpty) {
          await setActiveProvider(p);
          return;
        }
      }
    }
  }

  Future<Set<AiProvider>> getConfiguredProviders() async {
    await _migrateLegacyKeysIfNeeded();
    final configured = <AiProvider>{};
    for (final p in supportedProviders) {
      final key = await getApiKeyForProvider(p);
      if (key != null && key.isNotEmpty) {
        configured.add(p);
      }
    }
    return configured;
  }

  Future<String?> getMaskedKeyForProvider(AiProvider provider) async {
    final key = await getApiKeyForProvider(provider);
    if (key == null || key.isEmpty) return null;
    return maskApiKey(key);
  }

  String getModelForProvider(AiProvider provider) {
    final saved = _prefs.getString('$_modelPrefPrefix${provider.name}');
    if (saved != null && saved.isNotEmpty) return saved;
    if (provider == AiProvider.gemini) {
      final working =
          _workingGeminiModel ?? _prefs.getString('ai_working_gemini_model');
      if (working != null && working.isNotEmpty) return working;
    }
    return defaultModelFor(provider);
  }

  Future<void> setModelForProvider(AiProvider provider, String model) async {
    final clean = model.trim();
    if (clean.isEmpty) {
      await _prefs.remove('$_modelPrefPrefix${provider.name}');
      return;
    }
    await _prefs.setString('$_modelPrefPrefix${provider.name}', clean);
    if (provider == AiProvider.gemini) {
      _workingGeminiModel = clean;
      await _prefs.setString('ai_working_gemini_model', clean);
    }
  }

  List<String> getModelsForProvider(AiProvider provider) {
    final raw = _prefs.getString('$_syncedModelsPrefix${provider.name}');
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = (jsonDecode(raw) as List)
            .whereType<String>()
            .where((m) => m.isNotEmpty)
            .toList();
        if (decoded.isNotEmpty) return decoded;
      } catch (_) {}
    }
    return modelsForProvider(provider);
  }

  Future<List<String>> syncModelsForProvider(
    AiProvider provider, {
    bool force = false,
  }) async {
    if (provider == AiProvider.unknown) return const [];

    if (!force) {
      final raw = _prefs.getString('$_syncedModelsPrefix${provider.name}');
      final ts = _prefs.getInt('$_syncedModelsTimestampPrefix${provider.name}');
      if (raw != null && raw.isNotEmpty && ts != null) {
        final age =
            DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ts));
        if (age >= Duration.zero && age < modelSyncTtl) {
          return getModelsForProvider(provider);
        }
      }
    }

    final apiKey = await getApiKeyForProvider(provider);
    final requiresKey =
        provider != AiProvider.openRouter && provider != AiProvider.github;
    if (requiresKey && (apiKey == null || apiKey.trim().isEmpty)) {
      return getModelsForProvider(provider);
    }

    try {
      final fetched = await _fetchLiveModelsForProvider(provider, apiKey);
      final deduped = fetched.where((m) => m.isNotEmpty).toSet().toList();
      if (deduped.isEmpty) {
        return getModelsForProvider(provider);
      }

      await _prefs.setString(
          '$_syncedModelsPrefix${provider.name}', jsonEncode(deduped));
      await _prefs.setInt(
        '$_syncedModelsTimestampPrefix${provider.name}',
        DateTime.now().millisecondsSinceEpoch,
      );

      final currentModel = getModelForProvider(provider);
      if (currentModel.isEmpty || !deduped.contains(currentModel)) {
        await setModelForProvider(provider, deduped.first);
      }

      return deduped;
    } catch (_) {
      return getModelsForProvider(provider);
    }
  }

  Future<List<String>> _fetchLiveModelsForProvider(
    AiProvider provider,
    String? apiKey,
  ) async {
    final cleanKey = apiKey?.trim() ?? '';
    switch (provider) {
      case AiProvider.gemini:
        return (await fetchSupportedGeminiModels(cleanKey))
            .where((m) => !m.contains('tts') && !m.contains('image'))
            .toList();
      case AiProvider.groq:
        final ids = await _fetchOpenAiStyleModels(
          'https://api.groq.com/openai/v1/models',
          headers: {'Authorization': 'Bearer $cleanKey'},
        );
        return ids
            .where((id) => !id.contains('whisper') && !id.contains('tts'))
            .toList();
      case AiProvider.openRouter:
        return _fetchOpenAiStyleModels(
          'https://openrouter.ai/api/v1/models',
          headers: cleanKey.isNotEmpty
              ? {'Authorization': 'Bearer $cleanKey'}
              : const {},
        );
      case AiProvider.github:
        return _fetchGitHubCatalogModels(cleanKey);
      case AiProvider.openAi:
        final ids = await _fetchOpenAiStyleModels(
          'https://api.openai.com/v1/models',
          headers: {'Authorization': 'Bearer $cleanKey'},
        );
        return ids.where(_isOpenAiChatOrReasoningModel).toList();
      case AiProvider.anthropic:
        return _fetchOpenAiStyleModels(
          'https://api.anthropic.com/v1/models',
          headers: {
            'x-api-key': cleanKey,
            'anthropic-version': '2023-06-01',
          },
        );
      case AiProvider.unknown:
        return const [];
    }
  }

  Future<List<String>> _fetchOpenAiStyleModels(
    String url, {
    Map<String, String> headers = const {},
  }) async {
    final res = await _client
        .get(Uri.parse(url), headers: headers)
        .timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) {
      throw AiException(
          'Failed to fetch models (${res.statusCode})', res.statusCode);
    }
    final decoded = jsonDecode(res.body);
    final List items;
    if (decoded is Map<String, dynamic>) {
      items = (decoded['data'] as List?) ??
          (decoded['models'] as List?) ??
          const [];
    } else if (decoded is List) {
      items = decoded;
    } else {
      items = const [];
    }
    return _extractModelIds(items);
  }

  Future<List<String>> _fetchGitHubCatalogModels(String cleanKey) async {
    final headers = <String, String>{
      'Accept': 'application/vnd.github+json',
      if (cleanKey.isNotEmpty) 'Authorization': 'Bearer $cleanKey',
    };
    return _fetchOpenAiStyleModels(
      'https://models.github.ai/catalog/models',
      headers: headers,
    );
  }

  List<String> _extractModelIds(List items) {
    final result = <String>[];
    for (final item in items) {
      if (item is Map) {
        final id = (item['id'] as String?) ?? (item['name'] as String?) ?? '';
        if (id.isNotEmpty) result.add(id);
      } else if (item is String && item.isNotEmpty) {
        result.add(item);
      }
    }
    return result;
  }

  bool _isOpenAiChatOrReasoningModel(String id) {
    final lower = id.toLowerCase();
    final isChatPrefix = lower.startsWith('gpt-') ||
        lower.startsWith('o1') ||
        lower.startsWith('o3') ||
        lower.startsWith('o4') ||
        lower.startsWith('chatgpt-');
    if (!isChatPrefix) return false;
    const excluded = [
      'embedding',
      'tts',
      'whisper',
      'dall-e',
      'moderation',
      'audio',
      'realtime',
      'image',
    ];
    for (final term in excluded) {
      if (lower.contains(term)) return false;
    }
    return true;
  }

  Future<String?> getApiKey() async {
    final active = await getActiveProvider();
    if (active != AiProvider.unknown) {
      final key = await getApiKeyForProvider(active);
      if (key != null && key.isNotEmpty) return key;
    }
    return getApiKeyForProvider(AiProvider.unknown);
  }

  Future<void> setApiKey(String apiKey) async {
    final clean = apiKey.trim();
    if (clean.isEmpty) {
      final active = await getActiveProvider();
      await removeApiKeyForProvider(active);
      return;
    }

    final detected = detectAiProvider(clean);
    await setApiKeyForProvider(detected, clean);
    await setActiveProvider(detected);
  }

  Future<AiProvider> getProvider() async {
    final active = await getActiveProvider();
    final key = await getApiKeyForProvider(active);
    if (key == null || key.isEmpty) return AiProvider.unknown;
    if (active != AiProvider.unknown) return active;
    return detectAiProvider(key);
  }

  DateTime _effectiveNow() {
    if (sl.isRegistered<EntitlementService>()) {
      return sl<EntitlementService>().effectiveNow.toLocal();
    }
    return DateTime.now();
  }

  String _getTodayString() => _effectiveNow().toIso8601String().split('T')[0];

  int getUsedQuotaToday() {
    final today = _getTodayString();
    final storedDate = _prefs.getString(_dailyDateKey);
    if (storedDate == null || today.compareTo(storedDate) > 0) {
      return 0;
    }
    return _prefs.getInt(_dailyCountKey) ?? 0;
  }

  int getBonusQuotaToday() {
    final today = _getTodayString();
    final storedDate = _prefs.getString(_dailyBonusDateKey);
    if (storedDate != today) return 0;
    return _prefs.getInt(_dailyBonusKey) ?? 0;
  }

  int getTotalQuotaToday() => freeDailyQuota + getBonusQuotaToday();

  Future<void> grantBonusQuota(int amount) async {
    if (amount <= 0) return;
    final today = _getTodayString();
    final storedDate = _prefs.getString(_dailyBonusDateKey);
    if (storedDate != null && today.compareTo(storedDate) < 0) return;
    final current =
        storedDate == today ? (_prefs.getInt(_dailyBonusKey) ?? 0) : 0;
    await _prefs.setString(_dailyBonusDateKey, today);
    await _prefs.setInt(_dailyBonusKey, current + amount);
  }

  int getRemainingQuotaToday(bool isPro) {
    if (isPro) return -1;
    final total = getTotalQuotaToday();
    final used = getUsedQuotaToday();
    return (total - used).clamp(0, total);
  }

  bool canRequest(bool isPro) {
    if (isPro) return true;
    return getRemainingQuotaToday(false) > 0;
  }

  Future<void> recordRequest(bool isPro) async {
    if (isPro) return;
    final today = _getTodayString();
    final storedDate = _prefs.getString(_dailyDateKey);
    if (storedDate == null || today.compareTo(storedDate) > 0) {
      await _prefs.setString(_dailyDateKey, today);
      await _prefs.setInt(_dailyCountKey, 1);
      return;
    }
    final count = _prefs.getInt(_dailyCountKey) ?? 0;
    await _prefs.setInt(_dailyCountKey, count + 1);
  }

  Future<String> complete({
    required String prompt,
    String? systemPrompt,
    bool isPro = false,
  }) {
    return chat(
      messages: [
        {'role': 'user', 'content': prompt}
      ],
      systemPrompt: systemPrompt,
      isPro: isPro,
    );
  }

  Future<String> chat({
    required List<Map<String, String>> messages,
    String? systemPrompt,
    bool isPro = false,
  }) async {
    final provider = await getProvider();
    final apiKey = await getApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw const AiException(
          'No API key configured. Paste an API key in Settings.');
    }

    if (!canRequest(isPro)) {
      throw const AiException(
          'Daily free AI limit reached (3/3). Upgrade to Pro for unlimited AI.');
    }

    final responseText = await _dispatchMessages(
      provider: provider,
      apiKey: apiKey,
      messages: messages,
      systemPrompt: systemPrompt,
    );

    await recordRequest(isPro);
    return responseText;
  }

  Future<String> _dispatchMessages({
    required AiProvider provider,
    required String apiKey,
    required List<Map<String, String>> messages,
    String? systemPrompt,
  }) async {
    final selectedModel = getModelForProvider(provider);
    switch (provider) {
      case AiProvider.gemini:
        return _callGemini(apiKey, messages, systemPrompt);
      case AiProvider.groq:
        return _callOpenAiCompatible(
          url: 'https://api.groq.com/openai/v1/chat/completions',
          model: selectedModel.isNotEmpty
              ? selectedModel
              : 'llama-3.3-70b-versatile',
          apiKey: apiKey,
          messages: messages,
          systemPrompt: systemPrompt,
        );
      case AiProvider.openRouter:
        return _callOpenAiCompatible(
          url: 'https://openrouter.ai/api/v1/chat/completions',
          model: selectedModel.isNotEmpty ? selectedModel : 'openrouter/free',
          apiKey: apiKey,
          messages: messages,
          systemPrompt: systemPrompt,
        );
      case AiProvider.github:
        return _callOpenAiCompatible(
          url: 'https://models.inference.ai.azure.com/chat/completions',
          model: selectedModel.isNotEmpty ? selectedModel : 'gpt-6-luna',
          apiKey: apiKey,
          messages: messages,
          systemPrompt: systemPrompt,
        );
      case AiProvider.openAi:
        return _callOpenAiCompatible(
          url: 'https://api.openai.com/v1/chat/completions',
          model: selectedModel.isNotEmpty ? selectedModel : 'gpt-6-luna',
          apiKey: apiKey,
          messages: messages,
          systemPrompt: systemPrompt,
        );
      case AiProvider.unknown:
        throw const AiException(
          'Unrecognized API key format. Supported:\n'
          '• Google Gemini (AIza... or AQ...)\n'
          '• Groq (gsk_...)\n'
          '• Anthropic Claude (sk-ant-...)\n'
          '• OpenRouter (sk-or-...)\n'
          '• OpenAI (sk-...)\n'
          '• GitHub Models (ghp_...)',
        );
      case AiProvider.anthropic:
        return _callAnthropic(
          apiKey,
          messages,
          systemPrompt,
          model: selectedModel.isNotEmpty ? selectedModel : 'claude-haiku-5-5',
        );
    }
  }

  Future<List<String>> fetchSupportedGeminiModels(String apiKey) async {
    final clean = apiKey.trim();
    if (clean.isEmpty) return [];

    final headers = {
      'Content-Type': 'application/json',
      'x-goog-api-key': clean,
    };

    // The key travels only in the header. A `?key=` query string is recorded by
    // proxies, crash reports and error messages; Google accepts the header on
    // every Generative Language endpoint.
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models',
    );
    final res = await _client.get(uri, headers: headers);
    if (res.statusCode != 200) {
      final errorData = _safeJsonDecode(res.body);
      final msg = errorData?['error']?['message'] as String? ??
          'Failed to list models (${res.statusCode})';
      throw AiException(msg, res.statusCode);
    }

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final models = (data['models'] as List?) ?? [];
    final supported = <String>[];

    for (final item in models) {
      if (item is Map) {
        final methods =
            (item['supportedGenerationMethods'] as List?)?.cast<dynamic>() ??
                [];
        if (methods.contains('generateContent')) {
          final rawName = item['name'] as String? ?? '';
          if (rawName.isNotEmpty) {
            supported.add(rawName.replaceFirst('models/', ''));
          }
        }
      }
    }

    return supported;
  }

  Future<void> setActiveGeminiModel(String model) async {
    await setModelForProvider(AiProvider.gemini, model);
  }

  Future<String> verifyAndResolveActiveGeminiModel(String apiKey) async {
    final supported = await fetchSupportedGeminiModels(apiKey);
    if (supported.isEmpty) {
      throw const AiException(
          'No models supporting content generation found for this API key.');
    }

    const preferredPriority = [
      'gemini-3.5-flash-lite',
      'gemini-flash-lite-latest',
      'gemini-3.6-flash',
      'gemini-3.5-flash',
      'gemini-3.8-flash-lite',
      'gemini-3.8-flash',
      'gemini-3.7-flash',
      'gemini-flash-latest',
    ];

    final sorted = List<String>.from(supported);
    sorted.sort((a, b) {
      final idxA = preferredPriority.indexOf(a);
      final idxB = preferredPriority.indexOf(b);
      final rankA = idxA == -1 ? 999 : idxA;
      final rankB = idxB == -1 ? 999 : idxB;
      return rankA.compareTo(rankB);
    });

    final headers = {
      'Content-Type': 'application/json',
      'x-goog-api-key': apiKey.trim(),
    };
    final probeBody = jsonEncode({
      'contents': [
        {
          'parts': [
            {'text': 'ping'}
          ]
        }
      ]
    });

    for (final candidate in sorted) {
      if (candidate.contains('tts') || candidate.contains('image')) continue;
      try {
        final uri = Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/$candidate:generateContent',
        );
        final res = await _client
            .post(uri, headers: headers, body: probeBody)
            .timeout(const Duration(seconds: 6));
        if (res.statusCode == 200) {
          await setActiveGeminiModel(candidate);
          return candidate;
        }
      } catch (_) {}
    }

    final fallback = sorted.firstWhere(
      (m) => !m.contains('tts') && !m.contains('image'),
      orElse: () => sorted.first,
    );
    await setActiveGeminiModel(fallback);
    return fallback;
  }

  Future<String> resolveActiveGeminiModel(String apiKey) async {
    final explicitModel = _prefs.getString('${_modelPrefPrefix}gemini');
    if (explicitModel != null && explicitModel.isNotEmpty) {
      _workingGeminiModel = explicitModel;
      return explicitModel;
    }

    if (_workingGeminiModel != null) return _workingGeminiModel!;

    final cachedPref = _prefs.getString('ai_working_gemini_model');
    if (cachedPref != null && cachedPref.isNotEmpty) {
      _workingGeminiModel = cachedPref;
      return cachedPref;
    }

    return verifyAndResolveActiveGeminiModel(apiKey);
  }

  Future<String> _callGemini(String apiKey, List<Map<String, String>> messages,
      String? systemPrompt) async {
    const preferredPriority = [
      'gemini-3.5-flash-lite',
      'gemini-flash-lite-latest',
      'gemini-3.6-flash',
      'gemini-3.5-flash',
      'gemini-3.8-flash-lite',
      'gemini-3.8-flash',
      'gemini-3.7-flash',
      'gemini-flash-latest',
    ];

    final contents = <Map<String, dynamic>>[];
    final requestBody = <String, dynamic>{
      if (systemPrompt != null && systemPrompt.isNotEmpty)
        'system_instruction': {
          'parts': [
            {'text': systemPrompt}
          ]
        },
      'contents': contents,
    };

    for (final m in messages) {
      contents.add({
        'role': m['role'] == 'assistant' ? 'model' : 'user',
        'parts': [
          {'text': m['content'] ?? ''}
        ],
      });
    }

    final headers = {
      'Content-Type': 'application/json',
      'x-goog-api-key': apiKey,
    };

    final activeModel = await resolveActiveGeminiModel(apiKey);

    http.Response? res;
    String? currentModel = activeModel;

    try {
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$currentModel:generateContent',
      );
      res = await _client
          .post(
            uri,
            headers: headers,
            body: jsonEncode(requestBody),
          )
          .timeout(const Duration(seconds: 12));
    } catch (_) {
      res = null;
    }

    if (res == null || res.statusCode != 200) {
      _workingGeminiModel = null;
      await _prefs.remove('ai_working_gemini_model');
      try {
        final allSupported = await fetchSupportedGeminiModels(apiKey);
        final sortedFallbacks = List<String>.from(allSupported);
        sortedFallbacks.sort((a, b) {
          final idxA = preferredPriority.indexOf(a);
          final idxB = preferredPriority.indexOf(b);
          final rankA = idxA == -1 ? 999 : idxA;
          final rankB = idxB == -1 ? 999 : idxB;
          return rankA.compareTo(rankB);
        });

        for (final fallbackModel in sortedFallbacks) {
          if (fallbackModel == currentModel) continue;
          if (fallbackModel.contains('tts') || fallbackModel.contains('image')) {
            continue;
          }

          try {
            final retryUri = Uri.parse(
              'https://generativelanguage.googleapis.com/v1beta/models/$fallbackModel:generateContent',
            );
            final retryRes = await _client
                .post(
                  retryUri,
                  headers: headers,
                  body: jsonEncode(requestBody),
                )
                .timeout(const Duration(seconds: 12));
            if (retryRes.statusCode == 200) {
              res = retryRes;
              currentModel = fallbackModel;
              await setActiveGeminiModel(fallbackModel);
              break;
            }
          } catch (_) {}
        }
      } catch (_) {}
    }

    if (res != null && res.statusCode == 200) {
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final candidates = data['candidates'] as List?;
      if (candidates != null && candidates.isNotEmpty) {
        final content = candidates[0]['content'] as Map<String, dynamic>?;
        final parts = content?['parts'] as List?;
        if (parts != null && parts.isNotEmpty) {
          return parts[0]['text'] as String? ?? '';
        }
      }
      return '';
    }

    if (res == null) {
      throw const AiException(
          'Network connection error or timeout while calling Gemini.');
    }

    final errorData = _safeJsonDecode(res.body);
    final msg = errorData?['error']?['message'] as String? ??
        'Gemini API error (${res.statusCode})';
    throw AiException(msg, res.statusCode);
  }

  Future<String> _callOpenAiCompatible({
    required String url,
    required String model,
    required String apiKey,
    required List<Map<String, String>> messages,
    String? systemPrompt,
  }) async {
    final uri = Uri.parse(url);
    final formattedMessages = <Map<String, String>>[
      if (systemPrompt != null && systemPrompt.isNotEmpty)
        {'role': 'system', 'content': systemPrompt},
      for (final m in messages)
        {'role': m['role'] ?? 'user', 'content': m['content'] ?? ''},
    ];

    try {
      final res = await _client.post(
        uri,
        headers: {
          'Authorization': 'Bearer $apiKey',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'model': model,
          'messages': formattedMessages,
          'temperature': 0.2,
        }),
      );

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final choices = data['choices'] as List?;
        if (choices != null && choices.isNotEmpty) {
          final msg = choices[0]['message'] as Map<String, dynamic>?;
          return msg?['content'] as String? ?? '';
        }
        return '';
      }

      final errorData = _safeJsonDecode(res.body);
      final msg = errorData?['error']?['message'] as String? ??
          'AI error (${res.statusCode})';
      throw AiException(msg, res.statusCode);
    } catch (e) {
      if (e is AiException) rethrow;
      throw AiException('Network connection error: $e');
    }
  }

  Future<String> _callAnthropic(
    String apiKey,
    List<Map<String, String>> messages,
    String? systemPrompt, {
    String model = 'claude-haiku-5-5',
  }) async {
    final uri = Uri.parse('https://api.anthropic.com/v1/messages');
    final formattedMessages = <Map<String, String>>[
      for (final m in messages)
        {
          'role': m['role'] == 'assistant' ? 'assistant' : 'user',
          'content': m['content'] ?? ''
        },
    ];

    try {
      final res = await _client.post(
        uri,
        headers: {
          'x-api-key': apiKey,
          'anthropic-version': '2023-06-01',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'model': model,
          'max_tokens': 2048,
          if (systemPrompt != null && systemPrompt.isNotEmpty)
            'system': systemPrompt,
          'messages': formattedMessages,
        }),
      );

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final content = data['content'] as List?;
        if (content != null && content.isNotEmpty) {
          return content[0]['text'] as String? ?? '';
        }
        return '';
      }

      final errorData = _safeJsonDecode(res.body);
      final msg = errorData?['error']?['message'] as String? ??
          'Anthropic API error (${res.statusCode})';
      throw AiException(msg, res.statusCode);
    } catch (e) {
      if (e is AiException) rethrow;
      throw AiException('Network connection error: $e');
    }
  }

  Map<String, dynamic>? _safeJsonDecode(String body) {
    try {
      return jsonDecode(body) as Map<String, dynamic>?;
    } catch (_) {
      return null;
    }
  }
}
