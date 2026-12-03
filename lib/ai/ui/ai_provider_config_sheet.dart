import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/di.dart';
import '../../core/haptics.dart';
import '../ai_service.dart';

class AiProviderConfigSheet extends StatefulWidget {
  const AiProviderConfigSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const AiProviderConfigSheet(),
    );
  }

  @override
  State<AiProviderConfigSheet> createState() => _AiProviderConfigSheetState();
}

class _AiProviderConfigSheetState extends State<AiProviderConfigSheet> {
  final TextEditingController _keyController = TextEditingController();

  AiProvider _activeProvider = AiProvider.gemini;
  AiProvider _selectedProvider = AiProvider.gemini;
  Set<AiProvider> _configuredProviders = {};
  final Map<AiProvider, String> _maskedKeys = {};
  final Map<AiProvider, List<String>> _providerModels = {};

  bool _loading = true;
  bool _saving = false;
  bool _editingKey = false;
  bool _obscureKey = true;
  bool _loadingModels = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _loadState() async {
    if (!sl.isRegistered<AiService>()) {
      if (mounted) setState(() => _loading = false);
      return;
    }

    final ai = sl<AiService>();
    final active = await ai.getActiveProvider();
    final configured = await ai.getConfiguredProviders();
    final masked = <AiProvider, String>{};
    for (final p in configured) {
      final m = await ai.getMaskedKeyForProvider(p);
      if (m != null && m.isNotEmpty) {
        masked[p] = m;
      }
    }

    final initialSelected = active != AiProvider.unknown
        ? active
        : (configured.isNotEmpty ? configured.first : AiProvider.gemini);

    if (!mounted) return;
    setState(() {
      _activeProvider = active;
      _selectedProvider = initialSelected;
      _configuredProviders = configured;
      _maskedKeys
        ..clear()
        ..addAll(masked);
      _editingKey = !configured.contains(initialSelected);
      _obscureKey = true;
      _loading = false;
    });

    if (initialSelected == AiProvider.gemini && configured.contains(AiProvider.gemini)) {
      _refreshGeminiModels();
    }
  }

  Future<void> _refreshGeminiModels() async {
    if (!sl.isRegistered<AiService>() || _loadingModels) return;
    final ai = sl<AiService>();
    final key = await ai.getApiKeyForProvider(AiProvider.gemini);
    if (key == null || key.isEmpty) return;

    if (mounted) setState(() => _loadingModels = true);
    try {
      final fetched = await ai.fetchSupportedGeminiModels(key);
      final filtered = fetched
          .where((m) => !m.contains('tts') && !m.contains('image'))
          .toList();
      if (mounted && filtered.isNotEmpty) {
        setState(() {
          _providerModels[AiProvider.gemini] = filtered;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  List<String> _modelsFor(AiProvider provider) {
    final dynamicList = _providerModels[provider];
    final defaults = AiService.modelsForProvider(provider);
    final merged = <String>{
      if (sl.isRegistered<AiService>()) sl<AiService>().getModelForProvider(provider),
      ...?dynamicList,
      ...defaults,
    }.where((m) => m.isNotEmpty).toList();
    return merged;
  }

  Future<void> _selectProvider(AiProvider provider) async {
    Haptics.light();
    _keyController.clear();
    setState(() {
      _selectedProvider = provider;
      _editingKey = !_configuredProviders.contains(provider);
      _obscureKey = true;
      _error = null;
    });

    if (_configuredProviders.contains(provider) && sl.isRegistered<AiService>()) {
      await sl<AiService>().setActiveProvider(provider);
      if (mounted) {
        setState(() => _activeProvider = provider);
      }
      if (provider == AiProvider.gemini) {
        _refreshGeminiModels();
      }
    }
  }

  Future<void> _selectModel(String model) async {
    if (!sl.isRegistered<AiService>()) return;
    Haptics.light();
    await sl<AiService>().setModelForProvider(_selectedProvider, model);
    if (mounted) setState(() {});
  }

  Future<void> _saveKey() async {
    final clean = _keyController.text.trim();
    if (clean.isEmpty || !sl.isRegistered<AiService>()) return;
    Haptics.light();

    setState(() {
      _saving = true;
      _error = null;
    });

    final ai = sl<AiService>();
    final targetProvider = _selectedProvider;

    try {
      String? resolvedModel;
      if (targetProvider == AiProvider.gemini) {
        resolvedModel = await ai.verifyAndResolveActiveGeminiModel(clean);
      }

      await ai.setApiKeyForProvider(targetProvider, clean);
      await ai.setActiveProvider(targetProvider);
      if (resolvedModel != null) {
        await ai.setModelForProvider(targetProvider, resolvedModel);
      }

      final masked = AiService.maskApiKey(clean);
      _keyController.clear();

      if (!mounted) return;
      setState(() {
        _configuredProviders.add(targetProvider);
        _maskedKeys[targetProvider] = masked;
        _activeProvider = targetProvider;
        _editingKey = false;
        _obscureKey = true;
        _saving = false;
        _error = null;
      });

      if (targetProvider == AiProvider.gemini) {
        _refreshGeminiModels();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Key check failed: $e';
        });
      }
    }
  }

  Future<void> _removeKey() async {
    if (!sl.isRegistered<AiService>()) return;
    Haptics.light();
    final ai = sl<AiService>();
    await ai.removeApiKeyForProvider(_selectedProvider);
    final nextActive = await ai.getActiveProvider();
    final configured = await ai.getConfiguredProviders();
    _keyController.clear();

    if (!mounted) return;
    setState(() {
      _configuredProviders = configured;
      _maskedKeys.remove(_selectedProvider);
      _activeProvider = nextActive;
      _editingKey = true;
      _obscureKey = true;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final ai = sl.isRegistered<AiService>() ? sl<AiService>() : null;
    final currentModel = ai?.getModelForProvider(_selectedProvider) ??
        AiService.defaultModelFor(_selectedProvider);
    final models = _modelsFor(_selectedProvider);
    final hasKey = _configuredProviders.contains(_selectedProvider);
    final maskedKey = _maskedKeys[_selectedProvider];

    return Container(
      constraints: BoxConstraints(maxHeight: media.size.height * 0.85),
      decoration: const BoxDecoration(
        color: Color(0xFF0B0F17),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(top: 10, bottom: 8),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  const Icon(Icons.tune_rounded, color: Color(0xFF00E676), size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'AI Provider, Keys & Models',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20, color: Colors.white70),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Color(0xFF1E293B)),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: CircularProgressIndicator(color: Color(0xFF00E676)),
              )
            else
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Provider',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: AiService.supportedProviders.map((provider) {
                          final isSelected = provider == _selectedProvider;
                          final isActive = provider == _activeProvider;
                          final isConfigured = _configuredProviders.contains(provider);
                          return InkWell(
                            onTap: () => _selectProvider(provider),
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? const Color(0xFF00E676).withValues(alpha: 0.14)
                                    : const Color(0xFF111827),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isSelected
                                      ? const Color(0xFF00E676)
                                      : const Color(0xFF1F2937),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (isConfigured) ...[
                                    Icon(
                                      isActive ? Icons.check_circle_rounded : Icons.key_rounded,
                                      size: 14,
                                      color: const Color(0xFF00E676),
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                  Text(
                                    provider.displayName,
                                    style: TextStyle(
                                      color: isSelected ? Colors.white : Colors.white70,
                                      fontSize: 12.5,
                                      fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          const Text(
                            'Model',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          if (_selectedProvider == AiProvider.gemini && hasKey)
                            _loadingModels
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Color(0xFF00E676),
                                    ),
                                  )
                                : InkWell(
                                    onTap: _refreshGeminiModels,
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.refresh_rounded,
                                            size: 14, color: Color(0xFF4FC3F7)),
                                        SizedBox(width: 4),
                                        Text(
                                          'Refresh models',
                                          style: TextStyle(
                                            color: Color(0xFF4FC3F7),
                                            fontSize: 11,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF111827),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFF1F2937)),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: models.contains(currentModel) ? currentModel : models.firstOrNull,
                            isExpanded: true,
                            dropdownColor: const Color(0xFF111827),
                            style: const TextStyle(color: Colors.white, fontSize: 13),
                            iconEnabledColor: Colors.white70,
                            items: models
                                .map(
                                  (m) => DropdownMenuItem<String>(
                                    value: m,
                                    child: Text(m, overflow: TextOverflow.ellipsis),
                                  ),
                                )
                                .toList(),
                            onChanged: (val) {
                              if (val != null) _selectModel(val);
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      const Text(
                        'API Key (Android Keystore)',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (hasKey && !_editingKey)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(
                            color: const Color(0xFF111827),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0xFF1F2937)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.lock_outline_rounded,
                                  color: Color(0xFF00E676), size: 18),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  maskedKey ?? '••••••••',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontFamily: 'monospace',
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              TextButton(
                                onPressed: () => setState(() {
                                  _editingKey = true;
                                  _obscureKey = true;
                                  _error = null;
                                }),
                                child: const Text('Replace'),
                              ),
                              TextButton(
                                style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
                                onPressed: _removeKey,
                                child: const Text('Remove'),
                              ),
                            ],
                          ),
                        )
                      else ...[
                        TextField(
                          controller: _keyController,
                          obscureText: _obscureKey,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontFamily: 'monospace',
                          ),
                          decoration: InputDecoration(
                            hintText: 'Enter ${_selectedProvider.displayName} API key',
                            hintStyle: const TextStyle(color: Colors.white30, fontSize: 12),
                            filled: true,
                            fillColor: const Color(0xFF111827),
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: const BorderSide(color: Color(0xFF1F2937)),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: const BorderSide(color: Color(0xFF00E676)),
                            ),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscureKey
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined,
                                color: Colors.white54,
                                size: 18,
                              ),
                              tooltip: _obscureKey ? 'Show key' : 'Hide key',
                              onPressed: () => setState(() => _obscureKey = !_obscureKey),
                            ),
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _error!,
                            style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                          ),
                        ],
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            if (_selectedProvider.keyPortalUrl.isNotEmpty)
                              Expanded(
                                child: OutlinedButton.icon(
                                  icon: const Icon(Icons.open_in_new, size: 14),
                                  label: Text(
                                    'Get ${_selectedProvider.displayName} Key',
                                    style: const TextStyle(fontSize: 12),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: const Color(0xFF4FC3F7),
                                    side: const BorderSide(color: Color(0xFF4FC3F7)),
                                  ),
                                  onPressed: () => launchUrl(
                                    Uri.parse(_selectedProvider.keyPortalUrl),
                                    mode: LaunchMode.externalApplication,
                                  ),
                                ),
                              ),
                            if (_selectedProvider.keyPortalUrl.isNotEmpty)
                              const SizedBox(width: 8),
                            if (hasKey)
                              TextButton(
                                onPressed: () => setState(() {
                                  _keyController.clear();
                                  _editingKey = false;
                                  _obscureKey = true;
                                  _error = null;
                                }),
                                child: const Text('Cancel'),
                              ),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF00E676),
                                foregroundColor: Colors.black,
                              ),
                              onPressed:
                                  (_keyController.text.trim().isEmpty || _saving) ? null : _saveKey,
                              child: _saving
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.black,
                                      ),
                                    )
                                  : const Text('Save Key',
                                      style: TextStyle(fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
