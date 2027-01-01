import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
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

/// Standalone Direct-Gemini client using the v1beta Interactions API:
/// - Tutoring & PDF/image scanning: `gemini-helium`
/// - Speech-to-Text transcription: `gemini-3.5-transcribe`
/// - Natural Text-to-Speech: `gemini-3.8-flash-lite-tts`
///
/// Supports runtime API key entry & multi-key rotation via SharedPreferences
/// (with optional `--dart-define=GEMINI_API_KEY=...` fallback).
class StudyApiService {
  static const String _envApiKey = String.fromEnvironment('GEMINI_API_KEY');
  static const String _prefsKeysList = 'gemini_api_keys_raw';

  static const String _textModel = 'gemini-helium';
  static const String _fastTextModel = 'gemini-3.5-flash-lite';
  static const String _sttModel = 'gemini-3.5-transcribe';
  static const String _ttsModel = 'gemini-3.8-flash-lite-tts';
  static const String _interactionsUrl =
      'https://generativelanguage.googleapis.com/v1beta/interactions';

  static String _cachedRawKeys = '';
  static bool _loadedFromPrefs = false;
  static int _activeKeyIndex = 0;

  final http.Client _client = http.Client();

  /// Populated when the latest Gemini TTS call fails so the UI can surface the
  /// real cause instead of silently sounding robotic on device fallback.
  String? lastTtsError;

  /// Latest measured round-trip timings in milliseconds for debugging latency.
  int lastTtftMs = 0;
  int lastLlmMs = 0;
  int lastTtsMs = 0;

  static Future<String> loadSavedKeysRaw() async {
    if (_loadedFromPrefs) return _cachedRawKeys;
    final prefs = await SharedPreferences.getInstance();
    _cachedRawKeys = (prefs.getString(_prefsKeysList) ?? '').trim();
    _loadedFromPrefs = true;
    return _cachedRawKeys;
  }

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

  Uri _interactionsUri(String apiKey) =>
      Uri.parse(_interactionsUrl).replace(queryParameters: {'key': apiKey});

  String resolveUrl(String path) => path;

  String _resolveTtsLocale(StudyLanguage language, String? detectedCode) {
    if (language.id == 'hinglish') return 'en-IN';
    final raw = (detectedCode != null && detectedCode.trim().isNotEmpty)
        ? detectedCode.trim()
        : language.ttsCode;
    if (raw == 'unknown' || raw.isEmpty) return 'en-IN';
    return raw;
  }

  String _detectScriptLocale(String text, StudyLanguage fallback) {
    if (fallback.id == 'hinglish') return 'en-IN';
    if (fallback.id != 'auto') return fallback.ttsCode;

    if (RegExp(r'[\u0B80-\u0BFF]').hasMatch(text)) return 'ta-IN';
    if (RegExp(r'[\u0900-\u097F]').hasMatch(text)) return 'hi-IN';
    return 'en-IN';
  }

  String _voiceNameForPersona(String persona) {
    switch (persona) {
      case 'Strict Senior':
        return 'Charon';
      case 'Calm Mentor':
        return 'Zephyr';
      case 'Friendly Classmate':
      default:
        return 'Kore';
    }
  }

  String _voiceStyleForPersona(String persona) {
    switch (persona) {
      case 'Strict Senior':
        return 'Clear, sharp, confident senior tutor with crisp articulation and steady pacing.';
      case 'Calm Mentor':
        return 'Gentle, patient, reassuring mentor speaking calmly with warm natural pauses.';
      case 'Friendly Classmate':
      default:
        return 'Warm, natural, upbeat study buddy speaking conversationally with clear pronunciation and brief pauses.';
    }
  }

  String _languageInstruction(StudyLanguage language, String? detectedCode) {
    switch (language.id) {
      case 'en-IN':
        return 'Respond in crisp, grammatically correct, natural Indian English. Always write complete sentences with proper articles, prepositions, and punctuation.';
      case 'hinglish':
        return 'Respond in clean, natural conversational Hinglish (Hindi + English written in Roman script). Keep English words spelled accurately, maintain correct Hindi verb and gender agreement, and write complete sentences with proper punctuation and no awkward typos or fragments.';
      case 'hi-IN':
        return 'Respond in grammatically correct, natural Hindi using Devanagari script with accurate matras, gender agreement, and proper punctuation (।).';
      case 'mr-IN':
        return 'Respond in grammatically correct, natural Marathi using Devanagari script with proper verb agreement and punctuation.';
      case 'ta-IN':
        return 'Respond in grammatically correct, natural Tamil using Tamil script with accurate spelling and punctuation.';
      case 'auto':
      default:
        if (detectedCode != null && detectedCode.isNotEmpty) {
          return 'Match the student\'s exact language and script (detected locale: $detectedCode) with strict grammar, correct spelling, and complete sentences. If they speak Hinglish, reply in clean Roman-script Hinglish.';
        }
        return 'Match the exact language and script the student uses (English, clean Roman-script Hinglish, Hindi, Marathi, or Tamil) with strict grammar, accurate spelling, and complete sentences.';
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
      ..writeln('You are AI Study Buddy, a clear, accurate, encouraging tutor.')
      ..writeln(_personaInstruction(persona))
      ..writeln(_languageInstruction(language, detectedLanguageCode))
      ..writeln(
        'Proofread your response internally before replying so there are zero spelling errors, grammatical mistakes, or cut-off sentences.',
      )
      ..writeln('Current Study Topic: $currentTopic');

    if (extractedNotes.trim().isNotEmpty) {
      buf
        ..writeln('\nReference Material from Student\'s Uploaded Notes/Homework:')
        ..writeln(extractedNotes.trim());
    }

    if (spokenMode) {
      buf.writeln(
        '\nSPOKEN VOICE MODE: Reply in 1 to 2 very short, complete, grammatically correct sentences (maximum 25 words total, around 120 characters) written to be read aloud naturally. Do not use Markdown, bullet points, asterisks, URLs, citation brackets, or raw LaTeX. Spell out formulas and symbols in plain spoken words (for example, say "x squared" instead of "x^2").',
      );
    } else {
      buf.writeln(
        '\nKeep explanations clear, well-structured, grammatically accurate, and focused on helping the student master the concept.',
      );
    }

    return buf.toString();
  }

  List<Map<String, dynamic>> _buildInteractionInput(
    List<ChatMessage> history,
    String userMessage, {
    int maxHistory = 10,
  }) {
    final trimmed = history.length > maxHistory
        ? history.sublist(history.length - maxHistory)
        : history;
    final input = <Map<String, dynamic>>[];

    for (final msg in trimmed) {
      if (msg.content.trim().isEmpty) continue;
      input.add({
        'type': msg.role == 'assistant' ? 'model_output' : 'user_input',
        'content': [
          {'type': 'text', 'text': msg.content},
        ],
      });
    }

    input.add({
      'type': 'user_input',
      'content': [
        {'type': 'text', 'text': userMessage},
      ],
    });
    return input;
  }

  Future<Map<String, dynamic>> _createInteraction(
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
        _interactionsUri(apiKey),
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
        continue;
      }

      throw StudyApiException(rawMsg, response.statusCode);
    }

    throw lastError ??
        const StudyApiException(
          'All configured Gemini API keys hit quota limits.',
          429,
        );
  }

  String _extractInteractionText(Map<String, dynamic> response) {
    final direct = response['output_text'];
    if (direct is String && direct.trim().isNotEmpty) {
      return direct;
    }

    final buf = StringBuffer();
    final steps = response['steps'] as List<dynamic>? ?? const [];
    for (final step in steps) {
      if (step is! Map || step['type'] != 'model_output') continue;
      final content = step['content'] as List<dynamic>? ?? const [];
      for (final part in content) {
        if (part is Map && part['type'] == 'text' && part['text'] is String) {
          buf.write(part['text'] as String);
        }
      }
    }
    return buf.toString();
  }

  String? _extractInteractionAudioBase64(Map<String, dynamic> response) {
    final direct = response['output_audio'];
    if (direct is Map && direct['data'] is String) {
      final b64 = direct['data'] as String;
      if (b64.isNotEmpty) return b64;
    }

    String? latest;
    final steps = response['steps'] as List<dynamic>? ?? const [];
    for (final step in steps) {
      if (step is! Map || step['type'] != 'model_output') continue;
      final content = step['content'] as List<dynamic>? ?? const [];
      for (final part in content) {
        if (part is Map && part['type'] == 'audio' && part['data'] is String) {
          final b64 = part['data'] as String;
          if (b64.isNotEmpty) latest = b64;
        }
      }
    }
    return latest;
  }

  String _cleanTextForTts(String raw) {
    return raw
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
        .replaceAll(RegExp(r'\[(\d+)\]'), '')
        .replaceAll(RegExp(r'[*#`]'), '')
        .replaceAllMapped(
          RegExp(r'([.!?।])\s*\r?\n+'),
          (m) => '${m.group(1)} ',
        )
        .replaceAll(RegExp(r'\r?\n+'), '. ')
        .replaceAll(RegExp(r'\.{2,}|…+'), '.')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
  }

  bool _isWavBytes(Uint8List bytes) =>
      bytes.length >= 12 &&
      bytes[0] == 0x52 && // R
      bytes[1] == 0x49 && // I
      bytes[2] == 0x46 && // F
      bytes[3] == 0x46; // F

  Future<List<StudyTopic>> scanHomeworkOrSyllabus({
    required Uint8List fileBytes,
    required String mimeType,
    required String filename,
    required String sessionId,
  }) async {
    final isPdf = mimeType.toLowerCase() == 'application/pdf';
    final prompt = '''
Analyze this syllabus, textbook page, or homework file ($filename).
Fix all OCR errors, broken hyphenated line wraps, multi-column ordering mistakes, and grammar errors before writing the notes.
Extract all distinct chapters or study topics into the required JSON schema.
''';

    final data = await _createInteraction({
      'model': _textModel,
      'system_instruction':
          'You are a careful academic editor and OCR specialist. Extract accurate, grammatically clean study notes, equations, and diagram descriptions with zero spelling mistakes or broken sentences.',
      'input': [
        {
          'type': isPdf ? 'document' : 'image',
          'mime_type': mimeType,
          'data': base64Encode(fileBytes),
        },
        {
          'type': 'text',
          'text': prompt,
        },
      ],
      'response_format': {
        'type': 'text',
        'mime_type': 'application/json',
        'schema': {
          'type': 'object',
          'properties': {
            'items': {
              'type': 'array',
              'items': {
                'type': 'object',
                'properties': {
                  'subject': {'type': 'string'},
                  'chapter': {'type': 'string'},
                  'topics': {
                    'type': 'array',
                    'items': {'type': 'string'},
                  },
                  'extractedNotes': {'type': 'string'},
                  'equations': {
                    'type': 'array',
                    'items': {'type': 'string'},
                  },
                  'diagramDescriptions': {
                    'type': 'array',
                    'items': {'type': 'string'},
                  },
                },
                'required': [
                  'subject',
                  'chapter',
                  'topics',
                  'extractedNotes',
                  'equations',
                  'diagramDescriptions',
                ],
              },
            },
          },
          'required': ['items'],
        },
      },
      'generation_config': {
        'thinking_level': 'low',
      },
      'store': false,
    });

    final rawText = _extractInteractionText(data).trim();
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

  /// Uses dedicated `gemini-3.5-transcribe` for accurate punctuation,
  /// spelling, and language fidelity without brittle JSON parsing.
  Future<SttResult> transcribeAudio({
    required Uint8List audioBytes,
    required String mimeType,
    required StudyLanguage language,
    required String sessionId,
  }) async {
    final hint = switch (language.id) {
      'hinglish' =>
        'The speaker may mix Hindi and English (Hinglish). Transcribe clearly in natural Roman script with accurate spelling and punctuation.',
      'auto' =>
        'Detect the spoken language automatically and transcribe accurately with proper punctuation.',
      _ =>
        'Preferred language: ${language.label} (${language.sttCode}). Transcribe accurately with proper spelling and punctuation.',
    };

    final data = await _createInteraction({
      'model': _sttModel,
      'input': [
        {
          'type': 'audio',
          'data': base64Encode(audioBytes),
          'mime_type': mimeType,
        },
        {
          'type': 'text',
          'text':
              'Transcribe the user\'s speech verbatim with proper punctuation and capitalization. $hint If there is only silence or background noise with no speech, return an empty string.',
        },
      ],
      'store': false,
    });

    var transcript = _extractInteractionText(data).trim();
    // Guard against stray markdown fences or silence placeholders
    transcript = transcript
        .replaceAll(RegExp(r'^```\w*\s*', multiLine: true), '')
        .replaceAll(RegExp(r'^```\s*', multiLine: true), '')
        .trim();

    final lower = transcript.toLowerCase();
    if (lower == '""' ||
        lower == "''" ||
        lower == '[silence]' ||
        lower == '(silence)' ||
        lower == '[no speech]') {
      transcript = '';
    }

    final locale = _detectScriptLocale(transcript, language);
    return SttResult(
      transcript: transcript,
      detectedLanguageCode: locale,
    );
  }

  /// Streams tutor reply chunks in real time directly from Gemini Helium SSE,
  /// rotating keys automatically if a 429 quota limit is hit.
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
    bool fastMode = false,
  }) async* {
    final keys = await getAvailableKeys();
    if (keys.isEmpty) {
      yield const ChatStreamEvent(
        type: 'error',
        error:
            'No Gemini API key set. Tap the Key icon in the top bar to add your API key.',
      );
      return;
    }

    final resolvedLocale = _resolveTtsLocale(language, detectedLanguageCode);
    final selectedModel = (fastMode && spokenMode) ? _fastTextModel : _textModel;
    final systemPrompt = _buildSystemPrompt(
      currentTopic: currentTopic,
      extractedNotes: extractedNotes,
      language: language,
      persona: persona,
      spokenMode: spokenMode,
      detectedLanguageCode: resolvedLocale,
    );

    final bodyJson = jsonEncode({
      'model': selectedModel,
      'system_instruction': systemPrompt,
      'input': _buildInteractionInput(
        history,
        userMessage,
        maxHistory: spokenMode ? 6 : 10,
      ),
      'generation_config': {
        'thinking_level': spokenMode ? 'minimal' : 'low',
      },
      'stream': true,
      'store': false,
    });

    http.StreamedResponse? response;
    String lastErrorMessage = 'Gemini stream failed.';

    for (int attempt = 0; attempt < keys.length; attempt++) {
      final idx = (_activeKeyIndex + attempt) % keys.length;
      final apiKey = keys[idx];

      final request = http.Request('POST', _interactionsUri(apiKey))
        ..headers.addAll({
          'Content-Type': 'application/json',
          'Accept': 'text/event-stream',
        })
        ..body = bodyJson;

      final candidateResponse = await _client.send(request);
      if (candidateResponse.statusCode >= 200 &&
          candidateResponse.statusCode < 300) {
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
        if (raw is Map &&
            raw['error'] is Map &&
            raw['error']['message'] is String) {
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
    String? streamError;
    final sw = Stopwatch()..start();
    lastTtftMs = 0;
    lastLlmMs = 0;

    await for (final line in response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      final jsonStr = line.substring(5).trim();
      if (jsonStr.isEmpty || jsonStr == '[DONE]') continue;

      try {
        final event = jsonDecode(jsonStr) as Map<String, dynamic>;
        final eventType = event['event_type'] as String?;
        if (eventType == 'step.delta') {
          final delta = event['delta'];
          if (delta is Map && delta['type'] == 'text' && delta['text'] is String) {
            final text = delta['text'] as String;
            if (text.isNotEmpty) {
              if (lastTtftMs == 0) lastTtftMs = sw.elapsedMilliseconds;
              fullReply.write(text);
              yield ChatStreamEvent(type: 'delta', text: text);
            }
          }
        } else if (eventType == 'error' || eventType == 'interaction.failed') {
          final err = event['error'];
          if (err is Map && err['message'] is String) {
            streamError = err['message'] as String;
          } else {
            streamError = 'Gemini stream encountered an error.';
          }
        }
      } catch (_) {}
    }
    sw.stop();
    lastLlmMs = sw.elapsedMilliseconds;
    debugPrint(
      '[StudyBuddy Timing] LLM TTFT=${lastTtftMs}ms total=${lastLlmMs}ms (model=$selectedModel, thinking=${spokenMode ? "minimal" : "low"})',
    );

    if (streamError != null && fullReply.isEmpty) {
      yield ChatStreamEvent(type: 'error', error: streamError);
      return;
    }

    yield ChatStreamEvent(
      type: 'done',
      reply: fullReply.toString().trim(),
      flagged: false,
      languageCode: resolvedLocale,
    );
  }

  /// Direct single-call audio-to-text tutor turn on `gemini-helium` using
  /// `thinking_level: "minimal"`. Eliminates the separate STT HTTP round-trip
  /// (saving ~1.5-2.5s per voice turn) while keeping exact transcripts via
  /// the HEARD/REPLY format.
  Stream<ChatStreamEvent> streamAudioTutorReply({
    required Uint8List audioBytes,
    required String mimeType,
    required String currentTopic,
    required String extractedNotes,
    required List<ChatMessage> history,
    required StudyLanguage language,
    required String persona,
    required String sessionId,
    String? detectedLanguageCode,
    bool fastMode = false,
  }) async* {
    final keys = await getAvailableKeys();
    if (keys.isEmpty) {
      yield const ChatStreamEvent(
        type: 'error',
        error:
            'No Gemini API key set. Tap the Key icon in the top bar to add your API key.',
      );
      return;
    }

    final resolvedLocale = _resolveTtsLocale(language, detectedLanguageCode);
    final selectedModel = fastMode ? _fastTextModel : _textModel;
    final baseSystem = _buildSystemPrompt(
      currentTopic: currentTopic,
      extractedNotes: extractedNotes,
      language: language,
      persona: persona,
      spokenMode: true,
      detectedLanguageCode: resolvedLocale,
    );
    final systemPrompt = '''
$baseSystem

AUDIO TURN FORMAT (STRICT):
Listen to the student's audio clip carefully.
- If there is only silence or background noise with no intelligible speech, output exactly: SILENCE
- Otherwise output exactly two lines:
HEARD: <exact words the student said, clean Roman script for Hinglish>
REPLY: <1 to 2 very short, complete, grammatically correct sentences under 25 words>
''';

    final trimmed = history.length > 6
        ? history.sublist(history.length - 6)
        : history;
    final input = <Map<String, dynamic>>[];
    for (final msg in trimmed) {
      if (msg.content.trim().isEmpty) continue;
      input.add({
        'type': msg.role == 'assistant' ? 'model_output' : 'user_input',
        'content': [
          {'type': 'text', 'text': msg.content},
        ],
      });
    }
    input.add({
      'type': 'user_input',
      'content': [
        {
          'type': 'audio',
          'mime_type': mimeType,
          'data': base64Encode(audioBytes),
        },
        {
          'type': 'text',
          'text': 'Transcribe briefly as HEARD: and answer in under 25 words as REPLY:.',
        },
      ],
    });

    final bodyJson = jsonEncode({
      'model': selectedModel,
      'system_instruction': systemPrompt,
      'input': input,
      'generation_config': {
        'thinking_level': 'minimal',
      },
      'stream': true,
      'store': false,
    });

    http.StreamedResponse? response;
    String lastErrorMessage = 'Gemini audio stream failed.';

    for (int attempt = 0; attempt < keys.length; attempt++) {
      final idx = (_activeKeyIndex + attempt) % keys.length;
      final apiKey = keys[idx];

      final request = http.Request('POST', _interactionsUri(apiKey))
        ..headers.addAll({
          'Content-Type': 'application/json',
          'Accept': 'text/event-stream',
        })
        ..body = bodyJson;

      final candidateResponse = await _client.send(request);
      if (candidateResponse.statusCode >= 200 &&
          candidateResponse.statusCode < 300) {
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

      lastErrorMessage =
          'Gemini audio stream failed (${candidateResponse.statusCode}).';
      try {
        final raw = jsonDecode(errBody);
        if (raw is Map &&
            raw['error'] is Map &&
            raw['error']['message'] is String) {
          lastErrorMessage = raw['error']['message'] as String;
        }
      } catch (_) {}
      break;
    }

    if (response == null) {
      yield ChatStreamEvent(type: 'error', error: lastErrorMessage);
      return;
    }

    final fullRaw = StringBuffer();
    String? streamError;
    final sw = Stopwatch()..start();
    lastTtftMs = 0;
    lastLlmMs = 0;

    await for (final line in response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      final jsonStr = line.substring(5).trim();
      if (jsonStr.isEmpty || jsonStr == '[DONE]') continue;

      try {
        final event = jsonDecode(jsonStr) as Map<String, dynamic>;
        final eventType = event['event_type'] as String?;
        if (eventType == 'step.delta') {
          final delta = event['delta'];
          if (delta is Map && delta['type'] == 'text' && delta['text'] is String) {
            final text = delta['text'] as String;
            if (text.isNotEmpty) {
              if (lastTtftMs == 0) lastTtftMs = sw.elapsedMilliseconds;
              fullRaw.write(text);
              yield ChatStreamEvent(type: 'delta', text: text);
            }
          }
        } else if (eventType == 'error' || eventType == 'interaction.failed') {
          final err = event['error'];
          if (err is Map && err['message'] is String) {
            streamError = err['message'] as String;
          } else {
            streamError = 'Gemini audio stream encountered an error.';
          }
        }
      } catch (_) {}
    }
    sw.stop();
    lastLlmMs = sw.elapsedMilliseconds;
    debugPrint(
      '[StudyBuddy Timing] Audio+LLM TTFT=${lastTtftMs}ms total=${lastLlmMs}ms (model=$selectedModel, thinking=minimal)',
    );

    if (streamError != null && fullRaw.isEmpty) {
      yield ChatStreamEvent(type: 'error', error: streamError);
      return;
    }

    yield ChatStreamEvent(
      type: 'done',
      reply: fullRaw.toString().trim(),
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
    throw const StudyApiException(
      'Standalone mode uses direct Gemini STT + TTS.',
    );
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
    String locale = _resolveTtsLocale(language, detectedLanguageCode);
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

  /// Synthesizes natural speech with `gemini-3.8-flash-lite-tts` using
  /// `speech_metadata` and `speech_config` so style cues never leak into
  /// spoken text. Returns a complete playable WAV buffer (never double-wrapped).
  Future<Uint8List?> synthesizeSpeech({
    required String text,
    required StudyLanguage language,
    required String sessionId,
    String? detectedLanguageCode,
    String persona = 'Friendly Classmate',
  }) async {
    lastTtsError = null;
    final cleanText = _cleanTextForTts(text);
    if (cleanText.isEmpty) return null;

    final keys = await getAvailableKeys();
    if (keys.isEmpty) {
      lastTtsError = 'No Gemini API key configured.';
      return null;
    }

    final localeHint = _resolveTtsLocale(language, detectedLanguageCode);
    final voiceName = _voiceNameForPersona(persona);
    final stylePrompt = _voiceStyleForPersona(persona);

    for (int attempt = 0; attempt < keys.length; attempt++) {
      final idx = (_activeKeyIndex + attempt) % keys.length;
      final apiKey = keys[idx];
      final ttsSw = Stopwatch()..start();

      try {
        final response = await _client.post(
          _interactionsUri(apiKey),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'model': _ttsModel,
            'input': [
              {
                'type': 'text',
                'text': cleanText,
                'annotations': [
                  {
                    'type': 'speech_metadata',
                    'style': stylePrompt,
                  },
                ],
              },
            ],
            'response_format': {'type': 'audio'},
            'generation_config': {
              'speech_config': [
                {
                  'language': localeHint,
                  'voice': voiceName,
                },
              ],
            },
            'store': false,
          }),
        );
        ttsSw.stop();
        lastTtsMs = ttsSw.elapsedMilliseconds;

        if (response.statusCode == 429) {
          lastTtsError = 'Gemini TTS quota reached (429).';
          continue;
        }

        if (response.statusCode < 200 || response.statusCode >= 300) {
          lastTtsError =
              'Gemini TTS failed (${response.statusCode}): ${response.body}';
          debugPrint(lastTtsError);
          return null;
        }

        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final b64 = _extractInteractionAudioBase64(decoded);
        if (b64 != null && b64.isNotEmpty) {
          _activeKeyIndex = idx;
          debugPrint(
            '[StudyBuddy Timing] TTS=${lastTtsMs}ms (model=$_ttsModel, chars=${cleanText.length})',
          );
          final audioBytes = base64Decode(b64);
          return _isWavBytes(audioBytes)
              ? audioBytes
              : _wrapPcm24kToWav(audioBytes);
        }

        lastTtsError = 'Gemini TTS returned no audio data.';
        debugPrint(lastTtsError);
        return null;
      } catch (e) {
        lastTtsError = 'Gemini TTS error: $e';
        debugPrint(lastTtsError);
        return null;
      }
    }

    debugPrint(lastTtsError ?? 'All Gemini API keys hit TTS quota.');
    return null;
  }

  Uint8List _wrapPcm24kToWav(Uint8List pcmBytes, {int sampleRate = 24000}) {
    final byteRate = sampleRate * 2;
    final dataSize = pcmBytes.length;
    final header = ByteData(44);
    header.setUint8(0, 0x52); // R
    header.setUint8(1, 0x49); // I
    header.setUint8(2, 0x46); // F
    header.setUint8(3, 0x46); // F
    header.setUint32(4, 36 + dataSize, Endian.little);
    header.setUint8(8, 0x57); // W
    header.setUint8(9, 0x41); // A
    header.setUint8(10, 0x56); // V
    header.setUint8(11, 0x45); // E
    header.setUint8(12, 0x66); // f
    header.setUint8(13, 0x6D); // m
    header.setUint8(14, 0x74); // t
    header.setUint8(15, 0x20); // ' '
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, 1, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, 2, Endian.little);
    header.setUint16(34, 16, Endian.little);
    header.setUint8(36, 0x64); // d
    header.setUint8(37, 0x61); // a
    header.setUint8(38, 0x74); // t
    header.setUint8(39, 0x61); // a
    header.setUint32(40, dataSize, Endian.little);

    final wavBytes = Uint8List(44 + dataSize);
    wavBytes.setRange(0, 44, header.buffer.asUint8List());
    wavBytes.setRange(44, 44 + dataSize, pcmBytes);
    return wavBytes;
  }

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
    throw const StudyApiException(
      'Standalone mode uses direct Gemini STT + TTS.',
    );
  }

  Future<VoiceTurnMeta?> fetchVoiceMeta({
    required String streamId,
    required String sessionId,
  }) async =>
      null;

  void close() => _client.close();
}
