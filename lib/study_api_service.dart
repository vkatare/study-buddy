import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'models.dart';
import 'net_error_stub.dart' if (dart.library.io) 'net_error_io.dart';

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
  final bool isNetworkError;
  final bool isRetryable;

  const StudyApiException(
    this.message, [
    this.statusCode = 500,
    this.isNetworkError = false,
    this.isRetryable = false,
  ]);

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
  static final Uri _interactionsUri = Uri.parse(_interactionsUrl);

  static const Duration _requestTimeout = Duration(seconds: 25);
  static const Duration _scanTimeout = Duration(seconds: 40);
  static const Duration _streamConnectTimeout = Duration(seconds: 25);
  static const Duration _streamIdleTimeout = Duration(seconds: 30);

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

  Map<String, String> _authHeaders(
    String apiKey, {
    bool streaming = false,
  }) =>
      {
        'Content-Type': 'application/json',
        'x-goog-api-key': apiKey,
        if (streaming) 'Accept': 'text/event-stream',
      };

  static String _redactSensitive(String input) {
    return input
        .replaceAll(RegExp(r'AIza[0-9A-Za-z_\-]{8,}'), '[REDACTED]')
        .replaceAllMapped(
          RegExp(r'([?&]key=)[^&\s\x27")]+', caseSensitive: false),
          (m) => '${m.group(1)}[REDACTED]',
        )
        .replaceAll(
          RegExp(r'x-goog-api-key[:=]\s*[^\s,;]+', caseSensitive: false),
          'x-goog-api-key: [REDACTED]',
        )
        .replaceAll(RegExp(r'https?://\S+'), '[URL]');
  }

  static bool _isConnectivityMessage(String raw) {
    final lower = raw.toLowerCase();
    return lower.contains('failed host lookup') ||
        lower.contains('no address associated with hostname') ||
        lower.contains('socketexception') ||
        lower.contains('errno = 7') ||
        lower.contains('network is unreachable') ||
        lower.contains('software caused connection abort') ||
        lower.contains('connection refused') ||
        lower.contains('connection reset') ||
        lower.contains('connection closed') ||
        lower.contains('handshake') ||
        lower.contains('failed to fetch') ||
        lower.contains('xmlhttprequest error');
  }

  StudyApiException _mapNetworkException(Object error) {
    if (error is StudyApiException) return error;

    if (error is TimeoutException) {
      return const StudyApiException(
        'Gemini took too long to respond. Check your connection and try again.',
        408,
        true,
        true,
      );
    }

    if (isPlatformSocketException(error)) {
      return const StudyApiException(
        "Can't reach Gemini right now. Check your internet connection or Private DNS and try again.",
        0,
        true,
        true,
      );
    }

    if (error is http.ClientException) {
      // Inspect only the message text; never expose error.uri or raw toString().
      if (_isConnectivityMessage(error.message)) {
        return const StudyApiException(
          "Can't reach Gemini right now. Check your internet connection or Private DNS and try again.",
          0,
          true,
          true,
        );
      }
      return const StudyApiException(
        'Network connection to Gemini was interrupted. Please try again.',
        0,
        true,
        true,
      );
    }

    if (_isConnectivityMessage(error.runtimeType.toString())) {
      return const StudyApiException(
        "Can't reach Gemini right now. Check your internet connection or Private DNS and try again.",
        0,
        true,
        true,
      );
    }

    return const StudyApiException(
      'Unable to reach Gemini right now. Please try again.',
      500,
      false,
      true,
    );
  }

  StudyApiException _mapHttpError(
    int statusCode,
    String responseBody, {
    String context = 'Gemini',
  }) {
    String serverStatus = '';
    String serverMsgLower = '';
    try {
      final raw = jsonDecode(responseBody);
      if (raw is Map && raw['error'] is Map) {
        final err = raw['error'] as Map;
        if (err['status'] is String) {
          serverStatus = (err['status'] as String).toUpperCase();
        }
        if (err['message'] is String) {
          serverMsgLower = _redactSensitive(err['message'] as String).toLowerCase();
        }
      }
    } catch (_) {}

    if (statusCode == 429 || serverStatus == 'RESOURCE_EXHAUSTED') {
      return const StudyApiException(
        'Gemini quota limit reached (429). Wait a minute or switch keys using the Key icon.',
        429,
        false,
        true,
      );
    }

    final isKeyIssue = statusCode == 401 ||
        statusCode == 403 ||
        serverStatus == 'PERMISSION_DENIED' ||
        serverStatus == 'UNAUTHENTICATED' ||
        serverMsgLower.contains('api key not valid') ||
        serverMsgLower.contains('api_key_invalid') ||
        serverMsgLower.contains('api key expired');
    if (isKeyIssue) {
      return StudyApiException(
        'API key is invalid or restricted ($statusCode). Tap the Key icon to update it.',
        statusCode,
      );
    }

    if (statusCode == 404 || serverStatus == 'NOT_FOUND') {
      return StudyApiException(
        '$context model or endpoint is unavailable (404). Please update the app.',
        404,
      );
    }

    if (statusCode == 400) {
      return StudyApiException(
        "$context couldn't process that request (400). Please try again.",
        400,
      );
    }

    if (statusCode >= 500 && statusCode < 600) {
      return StudyApiException(
        'Gemini is temporarily busy ($statusCode). Please try again in a moment.',
        statusCode,
        false,
        true,
      );
    }

    return StudyApiException(
      '$context request failed ($statusCode). Please try again.',
      statusCode,
    );
  }

  String _sanitizeStreamEventError(dynamic errObj, String fallback) {
    if (errObj is Map) {
      final status = (errObj['status'] is String)
          ? (errObj['status'] as String).toUpperCase()
          : '';
      final msg = (errObj['message'] is String)
          ? _redactSensitive(errObj['message'] as String).toLowerCase()
          : '';
      if (status == 'RESOURCE_EXHAUSTED' || msg.contains('quota')) {
        return 'Gemini quota limit reached (429). Wait a minute or switch keys using the Key icon.';
      }
      if (status == 'PERMISSION_DENIED' ||
          msg.contains('api key') ||
          msg.contains('api_key')) {
        return 'API key is invalid or restricted. Tap the Key icon to update it.';
      }
    }
    return fallback;
  }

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
        'Use accurate spelling, clean grammar, and complete sentences.',
      )
      ..writeln('Current Study Topic: $currentTopic');

    final notes = extractedNotes.trim();
    if (notes.isNotEmpty) {
      final scopedNotes = (spokenMode && notes.length > 1200)
          ? '${notes.substring(0, 1200)}…'
          : notes;
      buf
        ..writeln('\nReference Notes:')
        ..writeln(scopedNotes);
    }

    if (spokenMode) {
      buf.writeln(
        '\nSPOKEN VOICE MODE: Reply in 1 to 2 very short, complete sentences (max 22 words total). Start with a brief, natural opening clause (2 to 5 words) followed by the main point so speech starts immediately. No Markdown, bullets, asterisks, URLs, or LaTeX. Speak symbols in plain words (e.g., "x squared").',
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
    Map<String, dynamic> payload, {
    Duration timeout = _requestTimeout,
  }) async {
    final keys = await getAvailableKeys();
    if (keys.isEmpty) {
      throw const StudyApiException(
        'No Gemini API key set. Tap the Key icon in the top bar to add your API key.',
        401,
      );
    }

    StudyApiException? lastError;
    for (int attempt = 0; attempt < keys.length; attempt++) {
      final idx = (_activeKeyIndex + attempt) % keys.length;
      final apiKey = keys[idx];

      final http.Response response;
      try {
        response = await _client
            .post(
              _interactionsUri,
              headers: _authHeaders(apiKey),
              body: jsonEncode(payload),
            )
            .timeout(timeout);
      } catch (e) {
        final mapped = _mapNetworkException(e);
        debugPrint(
          '[StudyBuddy Net] Interaction error (status=${mapped.statusCode}, network=${mapped.isNetworkError})',
        );
        throw mapped;
      }

      if (response.statusCode >= 200 && response.statusCode < 300) {
        _activeKeyIndex = idx;
        try {
          final raw = jsonDecode(response.body);
          if (raw is Map<String, dynamic>) return raw;
        } on FormatException {
          throw const StudyApiException(
            'Gemini returned an unreadable response. Please try again.',
            502,
            false,
            true,
          );
        }
        return {};
      }

      final mappedHttp = _mapHttpError(response.statusCode, response.body);
      debugPrint('[StudyBuddy Net] Interaction HTTP ${response.statusCode}');
      if (response.statusCode == 429) {
        lastError = mappedHttp;
        continue;
      }

      throw mappedHttp;
    }

    throw lastError ??
        const StudyApiException(
          'All configured Gemini API keys hit quota limits. Wait a minute or update your key.',
          429,
          false,
          true,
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
    }, timeout: _scanTimeout);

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
        maxHistory: spokenMode ? 4 : 10,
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

      final request = http.Request('POST', _interactionsUri)
        ..headers.addAll(_authHeaders(apiKey, streaming: true))
        ..body = bodyJson;

      final http.StreamedResponse candidateResponse;
      try {
        candidateResponse = await _client.send(request).timeout(
              _streamConnectTimeout,
            );
      } catch (e) {
        final mapped = _mapNetworkException(e);
        debugPrint(
          '[StudyBuddy Net] Text stream connect error (status=${mapped.statusCode}, network=${mapped.isNetworkError})',
        );
        yield ChatStreamEvent(type: 'error', error: mapped.message);
        return;
      }

      if (candidateResponse.statusCode >= 200 &&
          candidateResponse.statusCode < 300) {
        _activeKeyIndex = idx;
        response = candidateResponse;
        break;
      }

      String errBody = '';
      try {
        errBody = await candidateResponse.stream
            .bytesToString()
            .timeout(_requestTimeout);
      } catch (_) {}
      debugPrint(
        '[StudyBuddy Net] Text stream HTTP ${candidateResponse.statusCode}',
      );
      final mappedHttp = _mapHttpError(candidateResponse.statusCode, errBody);
      lastErrorMessage = mappedHttp.message;
      if (candidateResponse.statusCode == 429) {
        continue;
      }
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

    try {
      await for (final line in response.stream
          .timeout(_streamIdleTimeout)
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
            if (delta is Map &&
                delta['type'] == 'text' &&
                delta['text'] is String) {
              final text = delta['text'] as String;
              if (text.isNotEmpty) {
                if (lastTtftMs == 0) lastTtftMs = sw.elapsedMilliseconds;
                fullReply.write(text);
                yield ChatStreamEvent(type: 'delta', text: text);
              }
            }
          } else if (eventType == 'error' || eventType == 'interaction.failed') {
            streamError = _sanitizeStreamEventError(
              event['error'],
              'Gemini stream encountered an error. Please try again.',
            );
          }
        } catch (_) {}
      }
    } catch (e) {
      final mapped = _mapNetworkException(e);
      debugPrint(
        '[StudyBuddy Net] Text stream read error (status=${mapped.statusCode}, network=${mapped.isNetworkError})',
      );
      if (fullReply.isEmpty) {
        yield ChatStreamEvent(type: 'error', error: mapped.message);
        return;
      }
      streamError = mapped.message;
    } finally {
      sw.stop();
    }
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

  /// Direct single-call audio-to-text tutor turn using `thinking_level: "minimal"`.
  /// Emits `REPLY:` BEFORE `HEARD:` so TTS can start speaking immediately while
  /// the transcript finishes generating.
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
- Otherwise output REPLY FIRST so voice playback starts instantly, then HEARD on the second line:
REPLY: <1 to 2 very short, grammatically correct sentences under 22 words>
HEARD: <exact words the student said, clean Roman script for Hinglish>
''';

    final trimmed = history.length > 4
        ? history.sublist(history.length - 4)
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
          'text': 'Reply first in under 22 words as REPLY:, then put the transcript on line 2 as HEARD:.',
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

      final request = http.Request('POST', _interactionsUri)
        ..headers.addAll(_authHeaders(apiKey, streaming: true))
        ..body = bodyJson;

      final http.StreamedResponse candidateResponse;
      try {
        candidateResponse = await _client.send(request).timeout(
              _streamConnectTimeout,
            );
      } catch (e) {
        final mapped = _mapNetworkException(e);
        debugPrint(
          '[StudyBuddy Net] Audio stream connect error (status=${mapped.statusCode}, network=${mapped.isNetworkError})',
        );
        yield ChatStreamEvent(type: 'error', error: mapped.message);
        return;
      }

      if (candidateResponse.statusCode >= 200 &&
          candidateResponse.statusCode < 300) {
        _activeKeyIndex = idx;
        response = candidateResponse;
        break;
      }

      String errBody = '';
      try {
        errBody = await candidateResponse.stream
            .bytesToString()
            .timeout(_requestTimeout);
      } catch (_) {}
      debugPrint(
        '[StudyBuddy Net] Audio stream HTTP ${candidateResponse.statusCode}',
      );
      final mappedHttp = _mapHttpError(
        candidateResponse.statusCode,
        errBody,
        context: 'Gemini voice',
      );
      lastErrorMessage = mappedHttp.message;
      if (candidateResponse.statusCode == 429) {
        continue;
      }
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

    try {
      await for (final line in response.stream
          .timeout(_streamIdleTimeout)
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
            if (delta is Map &&
                delta['type'] == 'text' &&
                delta['text'] is String) {
              final text = delta['text'] as String;
              if (text.isNotEmpty) {
                if (lastTtftMs == 0) lastTtftMs = sw.elapsedMilliseconds;
                fullRaw.write(text);
                yield ChatStreamEvent(type: 'delta', text: text);
              }
            }
          } else if (eventType == 'error' || eventType == 'interaction.failed') {
            streamError = _sanitizeStreamEventError(
              event['error'],
              'Gemini voice stream encountered an error. Please try again.',
            );
          }
        } catch (_) {}
      }
    } catch (e) {
      final mapped = _mapNetworkException(e);
      debugPrint(
        '[StudyBuddy Net] Audio stream read error (status=${mapped.statusCode}, network=${mapped.isNetworkError})',
      );
      if (fullRaw.isEmpty) {
        yield ChatStreamEvent(type: 'error', error: mapped.message);
        return;
      }
      streamError = mapped.message;
    } finally {
      sw.stop();
    }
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
        final response = await _client
            .post(
              _interactionsUri,
              headers: _authHeaders(apiKey),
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
            )
            .timeout(_requestTimeout);
        ttsSw.stop();
        lastTtsMs = ttsSw.elapsedMilliseconds;

        if (response.statusCode == 429) {
          lastTtsError = 'quota limit reached (429).';
          debugPrint('[StudyBuddy Net] TTS HTTP 429');
          continue;
        }

        if (response.statusCode < 200 || response.statusCode >= 300) {
          final mappedHttp = _mapHttpError(
            response.statusCode,
            response.body,
            context: 'Gemini TTS',
          );
          lastTtsError = mappedHttp.message;
          debugPrint('[StudyBuddy Net] TTS HTTP ${response.statusCode}');
          return null;
        }

        final decodedRaw = jsonDecode(response.body);
        if (decodedRaw is! Map<String, dynamic>) {
          lastTtsError = 'Gemini TTS returned an unexpected response.';
          return null;
        }
        final b64 = _extractInteractionAudioBase64(decodedRaw);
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

        lastTtsError = 'Gemini TTS returned no audio.';
        debugPrint('[StudyBuddy Net] TTS empty audio payload');
        return null;
      } on FormatException {
        lastTtsError = 'Gemini TTS returned unreadable audio data.';
        debugPrint('[StudyBuddy Net] TTS audio decode error');
        return null;
      } catch (e) {
        final mapped = _mapNetworkException(e);
        lastTtsError = mapped.message;
        debugPrint(
          '[StudyBuddy Net] TTS error (status=${mapped.statusCode}, network=${mapped.isNetworkError})',
        );
        return null;
      } finally {
        if (ttsSw.isRunning) ttsSw.stop();
      }
    }

    debugPrint('[StudyBuddy Net] TTS quota reached on all keys');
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
