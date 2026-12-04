import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kriya_code/ai/ai_service.dart';
import 'package:kriya_code/ai/kriya_ai_context.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('detectAiProvider', () {
    test('detects Gemini from AIza and AQ prefixes', () {
      expect(detectAiProvider('AIzaSyD-dummy-key-12345'),
          equals(AiProvider.gemini));
      expect(
          detectAiProvider('AQ.Ab8RNdummykey12345'), equals(AiProvider.gemini));
      expect(detectAiProvider('AQdummykey12345'), equals(AiProvider.gemini));
    });

    test('detects Groq from gsk_ prefix', () {
      expect(
          detectAiProvider('gsk_dummygroqkey12345'), equals(AiProvider.groq));
    });

    test('detects Anthropic Claude from sk-ant- prefix', () {
      expect(detectAiProvider('sk-ant-api03-dummyclaude'),
          equals(AiProvider.anthropic));
    });

    test('detects OpenRouter from sk-or-v1- prefix', () {
      expect(detectAiProvider('sk-or-v1-dummyopenrouter'),
          equals(AiProvider.openRouter));
    });

    test('detects GitHub Models from ghp_ and github_pat_ prefix', () {
      expect(
          detectAiProvider('ghp_dummygithubtoken'), equals(AiProvider.github));
      expect(detectAiProvider('github_pat_dummygithubtoken'),
          equals(AiProvider.github));
    });

    test('detects OpenAI from sk- and sk-proj- prefix', () {
      expect(detectAiProvider('sk-dummyopenaikey'), equals(AiProvider.openAi));
      expect(detectAiProvider('sk-proj-dummyopenaikey'),
          equals(AiProvider.openAi));
    });

    test('returns unknown for unrecognized prefix', () {
      expect(detectAiProvider('random_key_123'), equals(AiProvider.unknown));
    });
  });

  group('AiService Quota & Key Management', () {
    late SharedPreferences prefs;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
    });

    test('stores and clears API key', () async {
      final service = AiService(prefs: prefs);
      expect(await service.getApiKey(), isNull);

      await service.setApiKey('AIzaSyTest123');
      expect(await service.getApiKey(), equals('AIzaSyTest123'));
      expect(await service.getProvider(), equals(AiProvider.gemini));

      await service.setApiKey('');
      expect(await service.getApiKey(), isNull);
    });

    test('never stores API keys in SharedPreferences and migrates legacy key',
        () async {
      await prefs.setString('ai_user_api_key', 'gsk_legacy_pref_key_9999');
      final service = AiService(prefs: prefs);

      final key = await service.getApiKey();
      expect(key, equals('gsk_legacy_pref_key_9999'));
      expect(await service.getProvider(), equals(AiProvider.groq));
      expect(prefs.getString('ai_user_api_key'), isNull);

      await service.setApiKeyForProvider(
          AiProvider.openAi, 'sk-new-openai-1234');
      expect(prefs.getString('ai_user_api_key'), isNull);
      expect(prefs.getString('ai_api_key_openai'), isNull);
    });

    test(
        'supports per-provider keys, active provider switching, and model switching',
        () async {
      final service = AiService(prefs: prefs);

      await service.setApiKeyForProvider(
          AiProvider.gemini, 'AIzaSyGeminiKey1234');
      await service.setApiKeyForProvider(AiProvider.groq, 'gsk_GroqKey5678');

      expect(await service.getActiveProvider(), equals(AiProvider.gemini));
      expect(await service.getApiKey(), equals('AIzaSyGeminiKey1234'));

      await service.setActiveProvider(AiProvider.groq);
      expect(await service.getActiveProvider(), equals(AiProvider.groq));
      expect(await service.getApiKey(), equals('gsk_GroqKey5678'));

      await service.setModelForProvider(
          AiProvider.groq, 'llama-3.1-8b-instant');
      expect(service.getModelForProvider(AiProvider.groq),
          equals('llama-3.1-8b-instant'));

      expect(
        await service.getMaskedKeyForProvider(AiProvider.gemini),
        equals('AIza••••1234'),
      );
      expect(AiService.maskApiKey('short'), equals('•••••'));
    });

    test('tracks daily quota for free tier and allows 3 requests', () async {
      final service = AiService(prefs: prefs);

      expect(service.getRemainingQuotaToday(false), equals(3));
      expect(service.canRequest(false), isTrue);

      await service.recordRequest(false);
      expect(service.getRemainingQuotaToday(false), equals(2));

      await service.recordRequest(false);
      expect(service.getRemainingQuotaToday(false), equals(1));

      await service.recordRequest(false);
      expect(service.getRemainingQuotaToday(false), equals(0));
      expect(service.canRequest(false), isFalse);
    });

    test('pro tier has unlimited quota', () async {
      final service = AiService(prefs: prefs);

      expect(service.getRemainingQuotaToday(true), equals(-1));
      expect(service.canRequest(true), isTrue);

      // Recording requests does not decrement pro tier
      await service.recordRequest(true);
      expect(service.getRemainingQuotaToday(true), equals(-1));
      expect(service.canRequest(true), isTrue);
    });

    test('grantBonusQuota increases today quota and resists clock rollback',
        () async {
      final service = AiService(prefs: prefs);
      await service.recordRequest(false);
      await service.recordRequest(false);
      await service.recordRequest(false);
      expect(service.canRequest(false), isFalse);

      await service.grantBonusQuota(3);
      expect(service.getTotalQuotaToday(), equals(6));
      expect(service.getRemainingQuotaToday(false), equals(3));
      expect(service.canRequest(false), isTrue);

      // Simulate rolling system clock back to yesterday against future stored date.
      final futureDate = DateTime.now()
          .add(const Duration(days: 2))
          .toIso8601String()
          .split('T')[0];
      await prefs.setString('ai_daily_usage_date', futureDate);
      await prefs.setInt('ai_daily_usage_count', 3);
      expect(service.getUsedQuotaToday(), equals(3));
    });
  });

  group('AiService Completion Dispatch', () {
    late SharedPreferences prefs;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
    });

    test('throws AiException when no key configured', () async {
      final service = AiService(prefs: prefs);
      expect(
        () => service.complete(prompt: 'Hello'),
        throwsA(isA<AiException>()),
      );
    });

    test('throws AiException on unrecognized provider key', () async {
      final service = AiService(prefs: prefs);
      await service.setApiKey('random_unknown_key_999');
      expect(
        () => service.complete(prompt: 'Hello'),
        throwsA(isA<AiException>()),
      );
    });

    test('successfully calls Gemini endpoint with header and parses response',
        () async {
      final mockClient = MockClient((request) async {
        expect(request.url.host, equals('generativelanguage.googleapis.com'));
        expect(request.url.queryParameters.containsKey('key'), isFalse);
        expect(request.headers['x-goog-api-key'], equals('AQ.MockKey'));

        if (request.method == 'GET' && request.url.path.endsWith('/models')) {
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-3.8-flash',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ]
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }

        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['contents'], isNotEmpty);
        expect(request.url.path, contains('gemini-3.8-flash'));

        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'Hello from Gemini!'}
                  ]
                }
              }
            ]
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final service = AiService(prefs: prefs, client: mockClient);
      await service.setApiKey('AQ.MockKey');

      final result = await service.complete(prompt: 'Write hello world in C');
      expect(result, equals('Hello from Gemini!'));
      expect(service.getRemainingQuotaToday(false), equals(2));
    });

    test(
        'Gemini falls back dynamically via ListModels when endpoints return 404',
        () async {
      final mockClient = MockClient((request) async {
        if (request.method == 'POST' &&
            request.url.path.contains('gemini-2.0-flash')) {
          return http.Response(
            jsonEncode({
              'error': {'message': 'Not found', 'code': 404}
            }),
            404,
          );
        }
        if (request.method == 'POST' &&
            request.url.path.contains('gemini-1.5-flash')) {
          return http.Response(
            jsonEncode({
              'error': {'message': 'Not found for v1beta', 'code': 404}
            }),
            404,
          );
        }
        if (request.method == 'GET' && request.url.path.endsWith('/models')) {
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-2.5-flash',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ]
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'POST' &&
            request.url.path.contains('gemini-2.5-flash')) {
          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'Dynamic model response!'}
                    ]
                  }
                }
              ]
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });

      final service = AiService(prefs: prefs, client: mockClient);
      await service.setApiKey('AQ.DynamicKey');

      final result = await service.complete(prompt: 'Hello');
      expect(result, equals('Dynamic model response!'));
    });

    test('successfully calls Groq OpenAI-compatible endpoint', () async {
      final mockClient = MockClient((request) async {
        expect(request.url.host, equals('api.groq.com'));
        expect(
            request.headers['authorization'], equals('Bearer gsk_mockgroqkey'));

        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'Hello from Groq!'}
              }
            ]
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final service = AiService(prefs: prefs, client: mockClient);
      await service.setApiKey('gsk_mockgroqkey');

      final result = await service.complete(prompt: 'Explain quicksort');
      expect(result, equals('Hello from Groq!'));
    });
  });

  group('AiService Live Model Sync', () {
    late SharedPreferences prefs;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
    });

    test(
        'syncs live models for all 6 providers with proper endpoints and filters',
        () async {
      final requestedHosts = <String>[];
      final mockClient = MockClient((request) async {
        requestedHosts.add('${request.url.host}${request.url.path}');
        if (request.url.host == 'generativelanguage.googleapis.com') {
          expect(request.url.queryParameters.containsKey('key'), isFalse);
          expect(request.headers['x-goog-api-key'], equals('AIzaSyncKey'));
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-4-hydrogen',
                  'supportedGenerationMethods': ['generateContent'],
                },
                {
                  'name': 'models/text-embedding-004',
                  'supportedGenerationMethods': ['embedContent'],
                },
              ]
            }),
            200,
          );
        }
        if (request.url.host == 'api.groq.com') {
          expect(request.headers['authorization'], equals('Bearer gsk_sync'));
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'llama-3.3-70b-versatile'},
                {'id': 'openai/gpt-oss-120b'},
                {'id': 'whisper-large-v3'},
              ]
            }),
            200,
          );
        }
        if (request.url.host == 'openrouter.ai') {
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'openrouter/free'},
                {'id': 'google/gemma-4-31b-it:free'},
              ]
            }),
            200,
          );
        }
        if (request.url.host == 'models.github.ai') {
          return http.Response(
            jsonEncode([
              {'id': 'gpt-6.2-sol'},
              {'id': 'Phi-4'},
            ]),
            200,
          );
        }
        if (request.url.host == 'api.openai.com') {
          expect(request.headers['authorization'], equals('Bearer sk-sync'));
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'gpt-6.2-sol'},
                {'id': 'o4-mini'},
                {'id': 'chatgpt-4o-latest'},
                {'id': 'text-embedding-3-large'},
                {'id': 'whisper-1'},
                {'id': 'dall-e-3'},
                {'id': 'tts-1'},
                {'id': 'omni-moderation-latest'},
                {'id': 'gpt-4o-realtime-preview'},
                {'id': 'gpt-image-1'},
              ]
            }),
            200,
          );
        }
        if (request.url.host == 'api.anthropic.com') {
          expect(request.headers['x-api-key'], equals('sk-ant-sync'));
          expect(request.headers['anthropic-version'], equals('2023-06-01'));
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'claude-sonnet-5-5'},
                {'id': 'claude-haiku-5-5'},
              ]
            }),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final service = AiService(prefs: prefs, client: mockClient);
      await service.setApiKeyForProvider(AiProvider.gemini, 'AIzaSyncKey');
      await service.setApiKeyForProvider(AiProvider.groq, 'gsk_sync');
      await service.setApiKeyForProvider(AiProvider.openAi, 'sk-sync');
      await service.setApiKeyForProvider(AiProvider.anthropic, 'sk-ant-sync');

      expect(
        await service.syncModelsForProvider(AiProvider.gemini),
        equals(['gemini-4-hydrogen']),
      );
      expect(
        await service.syncModelsForProvider(AiProvider.groq),
        equals(['llama-3.3-70b-versatile', 'openai/gpt-oss-120b']),
      );
      expect(
        await service.syncModelsForProvider(AiProvider.openRouter),
        equals(['openrouter/free', 'google/gemma-4-31b-it:free']),
      );
      expect(
        await service.syncModelsForProvider(AiProvider.github),
        equals(['gpt-6.2-sol', 'Phi-4']),
      );
      expect(
        await service.syncModelsForProvider(AiProvider.openAi),
        equals(['gpt-6.2-sol', 'o4-mini', 'chatgpt-4o-latest']),
      );
      expect(
        await service.syncModelsForProvider(AiProvider.anthropic),
        equals(['claude-sonnet-5-5', 'claude-haiku-5-5']),
      );

      expect(requestedHosts.length, equals(6));
    });

    test(
        'replaces cached list removing decommissioned models and auto-falls back selected model',
        () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 'llama-3.3-70b-versatile'},
              {'id': 'openai/gpt-oss-120b'},
            ]
          }),
          200,
        );
      });

      final service = AiService(prefs: prefs, client: mockClient);
      await service.setApiKeyForProvider(AiProvider.groq, 'gsk_sync');
      await service.setModelForProvider(AiProvider.groq, 'mixtral-8x7b-32768');

      final synced = await service.syncModelsForProvider(AiProvider.groq);
      expect(
          synced, equals(['llama-3.3-70b-versatile', 'openai/gpt-oss-120b']));
      expect(synced, isNot(contains('mixtral-8x7b-32768')));
      expect(service.getModelsForProvider(AiProvider.groq), equals(synced));
      expect(service.getModelForProvider(AiProvider.groq),
          equals('llama-3.3-70b-versatile'));
    });

    test('reuses 24h cache unless force is true and refreshes when expired',
        () async {
      var callCount = 0;
      final mockClient = MockClient((request) async {
        callCount++;
        return http.Response(
          jsonEncode({
            'data': [
              {'id': 'model-v$callCount'},
            ]
          }),
          200,
        );
      });

      final service = AiService(prefs: prefs, client: mockClient);

      final first = await service.syncModelsForProvider(AiProvider.openRouter);
      expect(first, equals(['model-v1']));
      expect(callCount, equals(1));

      final cached = await service.syncModelsForProvider(AiProvider.openRouter);
      expect(cached, equals(['model-v1']));
      expect(callCount, equals(1));

      final forced = await service.syncModelsForProvider(AiProvider.openRouter,
          force: true);
      expect(forced, equals(['model-v2']));
      expect(callCount, equals(2));

      final expiredTs = DateTime.now()
          .subtract(const Duration(hours: 25))
          .millisecondsSinceEpoch;
      await prefs.setInt(
          'ai_synced_models_ts_${AiProvider.openRouter.name}', expiredTs);

      final refreshed =
          await service.syncModelsForProvider(AiProvider.openRouter);
      expect(refreshed, equals(['model-v3']));
      expect(callCount, equals(3));
    });

    test(
        'gracefully keeps cached or default models on network failure or missing key',
        () async {
      final mockClient = MockClient((request) async {
        return http.Response('Server Error', 500);
      });

      final service = AiService(prefs: prefs, client: mockClient);

      // Missing key for Groq should not hit network and should return defaults.
      final groqModels = await service.syncModelsForProvider(AiProvider.groq);
      expect(groqModels,
          equals(AiService.defaultModelsByProvider[AiProvider.groq]));

      // Network failure for OpenRouter should fall back to defaults (or existing cache).
      final orModels =
          await service.syncModelsForProvider(AiProvider.openRouter);
      expect(orModels,
          equals(AiService.defaultModelsByProvider[AiProvider.openRouter]));
    });
  });

  group('KriyaAiContext', () {
    test('builds contextual system prompt with mobile and Kriya Code awareness',
        () {
      final prompt = KriyaAiContext.buildSystemPrompt(
        filePath: 'lib/main.cpp',
        languageId: 'cpp',
      );

      expect(prompt, contains('Kriya Code'));
      expect(prompt, contains('Android'));
      expect(prompt, contains('Mobile Conciseness'));
      expect(prompt, contains('File: lib/main.cpp'));
      expect(prompt, contains('Language: cpp'));
    });

    test('infers language from file extension correctly', () {
      expect(KriyaAiContext.inferLanguage('main.c'), equals('c'));
      expect(KriyaAiContext.inferLanguage('main.cpp'), equals('cpp'));
      expect(KriyaAiContext.inferLanguage('app.py'), equals('python'));
      expect(KriyaAiContext.inferLanguage('Main.java'), equals('java'));
      expect(KriyaAiContext.inferLanguage('index.html'), equals('html'));
      expect(KriyaAiContext.inferLanguage('script.js'), equals('javascript'));
      expect(KriyaAiContext.inferLanguage('unknown.xyz'), equals('text'));
    });
  });
}
