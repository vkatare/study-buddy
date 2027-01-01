import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'models.dart';

class SttResult {
  final String transcript;
  final String detectedLanguageCode;

  const SttResult({
    required this.transcript,
    required this.detectedLanguageCode,
  });
}

class TutorReply {
  final String reply;
  final bool flagged;
  final String languageCode;

  const TutorReply({
    required this.reply,
    required this.flagged,
    required this.languageCode,
  });
}

class ChatStreamEvent {
  /// One of: 'delta', 'done', 'error'
  final String type;
  final String text;
  final String reply;
  final bool flagged;
  final String languageCode;
  final String voice;
  final String? error;

  const ChatStreamEvent({
    required this.type,
    this.text = '',
    this.reply = '',
    this.flagged = false,
    this.languageCode = 'en-IN',
    this.voice = '',
    this.error,
  });
}

class VoiceTurnStreamEvent {
  /// One of: 'audio', 'transcript', 'delta', 'done', 'error'
  final String type;
  final String streamId;
  final String audioUrl;
  final String text;
  final String transcript;
  final String reply;
  final String languageCode;
  final String voice;
  final bool flagged;
  final String? error;

  const VoiceTurnStreamEvent({
    required this.type,
    this.streamId = '',
    this.audioUrl = '',
    this.text = '',
    this.transcript = '',
    this.reply = '',
    this.languageCode = 'en-IN',
    this.voice = '',
    this.flagged = false,
    this.error,
  });
}

class VoiceTurnResult {
  final String streamId;
  final String audioUrl;
  final String metaUrl;
  final String languageCode;
  final String voice;
  final String transcript;
  final String reply;

  const VoiceTurnResult({
    required this.streamId,
    required this.audioUrl,
    required this.metaUrl,
    required this.languageCode,
    required this.voice,
    required this.transcript,
    required this.reply,
  });
}

class VoiceTurnMeta {
  final bool done;
  final String? error;
  final String transcript;
  final String reply;
  final String languageCode;
  final String voice;
  final bool flagged;

  const VoiceTurnMeta({
    required this.done,
    required this.error,
    required this.transcript,
    required this.reply,
    required this.languageCode,
    required this.voice,
    required this.flagged,
  });
}

class StudyApiException implements Exception {
  final String message;
  final int statusCode;

  const StudyApiException(this.message, [this.statusCode = 500]);

  @override
  String toString() => message;
}

/// 100% Standalone Direct-Gemini client using `gemini-3.5-flash-lite`.
/// Supports runtime API key entry & multi-key rotation via SharedPreferences
/// (with optional `--dart-define=GEMINI_API_KEY=...` fallback).
class StudyApiService {
  static const String _envApiKey = String.fromEnvironment('GEMINI_API_KEY');
  static const String _prefsKeysList = 'gemini_api_keys_raw';
  static const String _model = 'gemini-3.5-flash-lite';
  static const String _baseUrl =
      'https://generativelanguage.googleapis.com/v1beta/models';

  static String _cachedRawKeys = '';
  static bool _loadedFromPrefs = false;
  static int _activeKeyIndex = 0;

  final http.Client _client = http.Client();

  /// Loads saved API key(s) from device storage.
  static Future<String> loadSavedKeysRaw() async {
    if (_loadedFromPrefs) return _cachedRawKeys;
    final prefs = await SharedPreferences.getInstance();
    _cachedRawKeys = (prefs.getString(_prefsKeysList) ?? '').trim();
    _loadedFromPrefs = true;
    return _cachedRawKeys;
  }

  /// Saves one or more comma/newline-separated Gemini API keys on the device.
  static Future<void> saveApiKeysRaw(String raw) async {
    final prefs = await SharedPreferences.getInstance();
    _cachedRawKeys = raw.trim();
    _loadedFromPrefs = true;
    _activeKeyIndex = 0;
    await prefs.setString(_prefsKeysList, _cachedRawKeys);
  }

  static Future<List<String>> getAvailableKeys() async {
    final savedRaw = await loadSavedKeysRaw();
    final source = savedRaw.isNotEmpty ? savedRaw : _envApiKey;
    return source
        .split(RegExp(r'[\s,;]+'))
        .map((k) => k.trim())
        .where((k) => k.isNotEmpty)
        .toList();
  }

  static Future<bool> hasAnyApiKey() async {
    final keys = await getAvailableKeys();
    return keys.isNotEmpty;
  }

  Uri _geminiUri(String method, String apiKey, {bool sse = false}) {
    final query = <String, String>{'key': apiKey};
    if (sse) query['alt'] = 'sse';
    return Uri.parse('$_baseUrl/$_model:$method').replace(queryParameters: query);
  }

  String resolveUrl(String path) => path;

  String _languageInstruction(StudyLanguage language, String? detectedCode) {
    switch (language.id) {
      case 'en-IN':
        return 'Respond in clear, natural Indian English.';
      case 'hinglish':
        return 'Respond in natural conversational Hinglish (Hindi + English written in Roman script, like Indian students speak).';
      case 'hi-IN':
        return 'Respond in clear Hindi (Devanagari script).';
      case 'mr-IN':
        return 'Respond in clear Marathi (Devanagari script).';
      case 'ta-IN':
        return 'Respond in clear Tamil (Tamil script).';
      case 'auto':
      default:
        if (detectedCode != null && detectedCode.isNotEmpty) {
          return 'Match the student\'s language (detected locale: $detectedCode). If they speak Hinglish, reply in Roman-script Hinglish.';
        }
        return 'Match the exact language and script the student uses (English, Hinglish in Roman script, Hindi, Marathi, or Tamil).';
    }
  }

  String _personaInstruction(String persona) {
    switch (persona) {
      case 'Strict Senior':
        return 'You are a sharp, no-nonsense senior student who quizzes strictly, points out gaps directly, and pushes for exam-ready precision while staying supportive.';
      case 'Calm Mentor':
        return 'You are a patient, reassuring mentor who breaks complex ideas into calm, bite-sized steps and builds confidence.';
      case 'Friendly Classmate':
      default:
        return 'You are an upbeat, relatable study buddy and classmate who explains concepts intuitively with everyday examples.';
    }
  }

  String _buildSystemPrompt({
    required String currentTopic,
    required String extractedNotes,
    required StudyLanguage language,
    required String persona,
    required bool spokenMode,
    String? detectedLanguageCode,
  }) {
    final buf = StringBuffer()
      ..writeln('You are AI Study Buddy, a fast, focused tutor.')
      ..writeln(_personaInstruction(persona))
      ..writeln(_languageInstruction(language, detectedLanguageCode))
      ..writeln('Current Study Topic: $currentTopic');

    if (extractedNotes.trim().isNotEmpty) {
      buf
        ..writeln('\nReference Material from Student\'s Uploaded Notes/Homework:')
        ..writeln(extractedNotes.trim());
    }

    if (spokenMode) {
      buf.writeln(
        '\nSPOKEN VOICE MODE: Keep replies concise (2 to 4 short sentences), conversational, and easy to listen to out loud. Avoid markdown tables, bullet lists, asterisks, or LaTeX symbols—pronounce math naturally in words.',
      );
    } else {
      buf.writeln(
        '\nKeep explanations clear, structured, and focused on helping the student master the concept.',
      );
    }

    return buf.toString();
  }

  List<Map<String, dynamic>> _buildContents(
    List<ChatMessage> history,
    String userMessage,
  ) {
    final trimmed = history.length > 10
        ? history.sublist(history.length - 10)
        : history;
    final contents = <Map<String, dynamic>>[];

    for (final msg in trimmed) {
      if (msg.content.trim().isEmpty) continue;
      contents.add({
        'role': msg.role == 'assistant' ? 'model' : 'user',
        'parts': [
          {'text': msg.content},
        ],
      });
    }

    contents.add({
      'role': 'user',
      'parts': [
        {'text': userMessage},
      ],
    });
    return contents;
  }

  Future<Map<String, dynamic>> _generateContent(
    Map<String, dynamic> payload,
  ) async {
    final keys = await getAvailableKeys();
    if (keys.isEmpty) {
      throw const StudyApiException(
        'No Gemini API key set. Tap the Key icon in the top bar to paste your API key.',
        401,
      );
    }

    StudyApiException? lastError;
    for (int attempt = 0; attempt < keys.length; attempt++) {
      final idx = (_activeKeyIndex + attempt) % keys.length;
      final apiKey = keys[idx];

      final response = await _client.post(
        _geminiUri('generateContent', apiKey),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      );

      Map<String, dynamic> decoded = {};
      try {
        final raw = jsonDecode(response.body);
        if (raw is Map<String, dynamic>) decoded = raw;
      } catch (_) {}

      if (response.statusCode >= 200 && response.statusCode < 300) {
        _activeKeyIndex = idx;
        return decoded;
      }

      final errObj = decoded['error'];
      final rawMsg = (errObj is Map && errObj['message'] is String)
          ? errObj['message'] as String
          : 'Gemini API request failed (${response.statusCode}).';

      if (response.statusCode == 429) {
        lastError = const StudyApiException(
          'API Quota exceeded (429). Tap the Key icon in the top bar to switch to another Gemini API key.',
          429,
        );
        // Rotate to the next saved key if multiple keys were provided
        continue;
      }

      throw StudyApiException(rawMsg, response.statusCode);
    }

    throw lastError ??
        const StudyApiException('All configured Gemini API keys hit quota limits.', 429);
  }

  String _extractCandidateText(Map<String, dynamic> response) {
    final candidates = response['candidates'] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) return '';
    final content = (candidates.first as Map)['content'] as Map?;
    final parts = content?['parts'] as List<dynamic>?;
    if (parts == null) return '';
    return parts
        .map((p) => (p as Map)['text']?.toString() ?? '')
        .join('');
  }

  Future<List<StudyTopic>> scanHomeworkOrSyllabus({
    required Uint8List fileBytes,
    required String mimeType,
    required String filename,
    required String sessionId,
  }) async {
    final prompt = '''
Analyze this syllabus, textbook page, or homework image/PDF ($filename).
Extract all distinct chapters or study topics into a JSON object with this exact schema:
{
  "items": [
    {
      "subject": "Subject name (e.g. Physics, Math, History)",
      "chapter": "Chapter or main topic title",
      "topics": ["subtopic 1", "subtopic 2"],
      "extractedNotes": "Concise, complete summary of key concepts, definitions, and solutions found in the material",
      "equations": ["formula 1", "formula 2"],
      "diagramDescriptions": ["description of any diagram, graph, or figure"]
    }
  ]
}
Return valid JSON only.
''';

    final data = await _generateContent({
      'contents': [
        {
          'role': 'user',
          'parts': [
            {
              'inlineData': {
                'mimeType': mimeType,
                'data': base64Encode(fileBytes),
              },
            },
            {'text': prompt},
          ],
        },
      ],
      'generationConfig': {
        'responseMimeType': 'application/json',
        'temperature': 0.2,
      },
    });

    final rawText = _extractCandidateText(data).trim();
    Map<String, dynamic> parsed = {};
    try {
      final cleaned = rawText
          .replaceAll(RegExp(r'^```json\s*', multiLine: true), '')
          .replaceAll(RegExp(r'^```\s*', multiLine: true), '')
          .trim();
      final decoded = jsonDecode(cleaned);
      if (decoded is Map<String, dynamic>) {
        parsed = decoded;
      } else if (decoded is List) {
        parsed = {'items': decoded};
      }
    } catch (_) {
      throw const StudyApiException('Could not parse scanned syllabus JSON.');
    }

    final items = parsed['items'] as List<dynamic>? ?? const [];
    final now = DateTime.now().microsecondsSinceEpoch;
    return items.asMap().entries.map((entry) {
      final item = Map<String, dynamic>.from(entry.value as Map);
      return StudyTopic(
        id: 'scan_${now}_${entry.key}',
        subject: (item['subject'] ?? 'General').toString(),
        chapter: (item['chapter'] ?? 'Chapter ${entry.key + 1}').toString(),
        subtopics: (item['topics'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        extractedNotes: (item['extractedNotes'] ?? '').toString(),
        equations: (item['equations'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        diagramDescriptions: (item['diagramDescriptions'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
      );
    }).toList();
  }

  Future<SttResult> transcribeAudio({
    required Uint8List audioBytes,
    required String mimeType,
    required StudyLanguage language,
    required String sessionId,
  }) async {
    final hint = language.id == 'auto'
        ? 'Detect the spoken language automatically (e.g. en-IN, hi-IN, mr-IN, ta-IN).'
        : 'Preferred language hint: ${language.label} (${language.sttCode}).';

    final prompt = '''
Transcribe the user's speech from this audio accurately.
$hint
If the user speaks Hinglish (Hindi mixed with English), write the transcript in natural Roman script.
If there is only silence or background noise with no speech, return an empty transcript string.
Return JSON only with this schema:
{
  "transcript": "exact spoken words",
  "detectedLanguageCode": "BCP-47 code such as en-IN, hi-IN, mr-IN, or ta-IN"
}
''';

    final data = await _generateContent({
      'contents': [
        {
          'role': 'user',
          'parts': [
            {
              'inlineData': {
                'mimeType': mimeType,
                'data': base64Encode(audioBytes),
              },
            },
            {'text': prompt},
          ],
        },
      ],
      'generationConfig': {
        'responseMimeType': 'application/json',
        'temperature': 0.0,
      },
    });

    final rawText = _extractCandidateText(data).trim();
    try {
      final cleaned = rawText
          .replaceAll(RegExp(r'^```json\s*', multiLine: true), '')
          .replaceAll(RegExp(r'^```\s*', multiLine: true), '')
          .trim();
      final decoded = jsonDecode(cleaned) as Map<String, dynamic>;
      return SttResult(
        transcript: (decoded['transcript'] as String? ?? '').trim(),
        detectedLanguageCode:
            (decoded['detectedLanguageCode'] as String? ?? language.ttsCode)
                .trim(),
      );
    } catch (_) {
      return SttResult(
        transcript: rawText,
        detectedLanguageCode: language.ttsCode,
      );
    }
  }

  /// Streams tutor reply chunks in real time directly from Gemini 3.5 Flash-Lite SSE,
  /// automatically rotating keys if a 429 quota limit is hit.
  Stream<ChatStreamEvent> streamTutorReply({
    required String userMessage,
    required String currentTopic,
    required String extractedNotes,
    required List<ChatMessage> history,
    required StudyLanguage language,
    required String persona,
    required bool spokenMode,
    required String sessionId,
    String? detectedLanguageCode,
  }) async* {
    final keys = await getAvailableKeys();
    if (keys.isEmpty) {
      yield const ChatStreamEvent(
        type: 'error',
        error: 'No Gemini API key set. Tap the Key icon in the top bar to add your API key.',
      );
      return;
    }

    final systemPrompt = _buildSystemPrompt(
      currentTopic: currentTopic,
      extractedNotes: extractedNotes,
      language: language,
      persona: persona,
      spokenMode: spokenMode,
      detectedLanguageCode: detectedLanguageCode,
    );

    final bodyJson = jsonEncode({
      'systemInstruction': {
        'parts': [
          {'text': systemPrompt},
        ],
      },
      'contents': _buildContents(history, userMessage),
      'generationConfig': {
        'temperature': 0.65,
        'maxOutputTokens': spokenMode ? 240 : 1024,
      },
    });

    http.StreamedResponse? response;
    String lastErrorMessage = 'Gemini stream failed.';

    for (int attempt = 0; attempt < keys.length; attempt++) {
      final idx = (_activeKeyIndex + attempt) % keys.length;
      final apiKey = keys[idx];

      final request = http.Request(
        'POST',
        _geminiUri('streamGenerateContent', apiKey, sse: true),
      )
        ..headers.addAll({
          'Content-Type': 'application/json',
          'Accept': 'text/event-stream',
        })
        ..body = bodyJson;

      final candidateResponse = await _client.send(request);
      if (candidateResponse.statusCode >= 200 && candidateResponse.statusCode < 300) {
        _activeKeyIndex = idx;
        response = candidateResponse;
        break;
      }

      final errBody = await candidateResponse.stream.bytesToString();
      if (candidateResponse.statusCode == 429) {
        lastErrorMessage =
            'API Quota exceeded (429). Tap the Key icon in the top bar to switch to another Gemini API key.';
        continue;
      }

      lastErrorMessage = 'Gemini stream failed (${candidateResponse.statusCode}).';
      try {
        final raw = jsonDecode(errBody);
        if (raw is Map && raw['error'] is Map && raw['error']['message'] is String) {
          lastErrorMessage = raw['error']['message'] as String;
        }
      } catch (_) {}
      break;
    }

    if (response == null) {
      yield ChatStreamEvent(type: 'error', error: lastErrorMessage);
      return;
    }

    final fullReply = StringBuffer();
    final resolvedLocale = detectedLanguageCode ?? language.ttsCode;

    await for (final line
        in response.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      final jsonStr = line.substring(5).trim();
      if (jsonStr.isEmpty || jsonStr == '[DONE]') continue;

      try {
        final chunk = jsonDecode(jsonStr) as Map<String, dynamic>;
        final delta = _extractCandidateText(chunk);
        if (delta.isNotEmpty) {
          fullReply.write(delta);
          yield ChatStreamEvent(type: 'delta', text: delta);
        }
      } catch (_) {}
    }

    yield ChatStreamEvent(
      type: 'done',
      reply: fullReply.toString().trim(),
      flagged: false,
      languageCode: resolvedLocale,
    );
  }

  Stream<VoiceTurnStreamEvent> streamVoiceTurn({
    required Uint8List audioBytes,
    required String mimeType,
    required String currentTopic,
    required String extractedNotes,
    required List<ChatMessage> history,
    required StudyLanguage language,
    required String persona,
    required String sessionId,
    String? detectedLanguageCode,
  }) async* {
    throw const StudyApiException('Standalone mode uses direct Gemini STT + TTS.');
  }

  Future<TutorReply> askTutor({
    required String userMessage,
    required String currentTopic,
    required String extractedNotes,
    required List<ChatMessage> history,
    required StudyLanguage language,
    required String persona,
    required bool spokenMode,
    required String sessionId,
    String? detectedLanguageCode,
  }) async {
    final buf = StringBuffer();
    String locale = detectedLanguageCode ?? language.ttsCode;
    await for (final evt in streamTutorReply(
      userMessage: userMessage,
      currentTopic: currentTopic,
      extractedNotes: extractedNotes,
      history: history,
      language: language,
      persona: persona,
      spokenMode: spokenMode,
      sessionId: sessionId,
      detectedLanguageCode: detectedLanguageCode,
    )) {
      if (evt.type == 'error') {
        throw StudyApiException(evt.error ?? 'Gemini request failed.');
      } else if (evt.type == 'delta') {
        buf.write(evt.text);
      } else if (evt.type == 'done') {
        locale = evt.languageCode;
      }
    }
    return TutorReply(
      reply: buf.toString().trim(),
      flagged: false,
      languageCode: locale,
    );
  }

  Future<Uint8List?> synthesizeSpeech({
    required String text,
    required StudyLanguage language,
    required String sessionId,
    String? detectedLanguageCode,
  }) async =>
      null;

  Future<void> warmupLiveSession({
    required String currentTopic,
    required String extractedNotes,
    required List<ChatMessage> history,
    required StudyLanguage language,
    required String persona,
    required String sessionId,
    String? detectedLanguageCode,
  }) async {}

  Future<VoiceTurnResult> voiceTurn({
    required Uint8List audioBytes,
    required String mimeType,
    required String currentTopic,
    required String extractedNotes,
    required List<ChatMessage> history,
    required StudyLanguage language,
    required String persona,
    required String sessionId,
    String? detectedLanguageCode,
  }) async {
    throw const StudyApiException('Standalone mode uses direct Gemini STT + TTS.');
  }

  Future<VoiceTurnMeta?> fetchVoiceMeta({
    required String streamId,
    required String sessionId,
  }) async =>
      null;

  void close() => _client.close();
}
