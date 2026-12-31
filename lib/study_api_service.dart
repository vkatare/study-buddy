import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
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

/// Simple pure-Gemini backend client. GEMINI_API_KEY stays strictly on the server.
class StudyApiService {
  static const String _backendUrl = String.fromEnvironment(
    'BACKEND_URL',
    defaultValue: 'http://localhost:3000',
  );

  final http.Client _client = http.Client();

  Uri _uri(String path) {
    final base = _backendUrl.endsWith('/')
        ? _backendUrl.substring(0, _backendUrl.length - 1)
        : _backendUrl;
    return Uri.parse('$base$path');
  }

  /// Resolves a backend-relative path (e.g. /api/voice-stream/abc.wav) to a full URL.
  String resolveUrl(String path) => _uri(path).toString();

  Map<String, String> _headers(String sessionId) => {
        'Content-Type': 'application/json',
        'X-Session-Id': sessionId,
      };

  Future<Map<String, dynamic>> _postJson(
    String path, {
    required Map<String, dynamic> body,
    required String sessionId,
  }) async {
    final response = await _client.post(
      _uri(path),
      headers: _headers(sessionId),
      body: jsonEncode(body),
    );

    Map<String, dynamic> decoded = {};
    try {
      final raw = jsonDecode(response.body);
      if (raw is Map<String, dynamic>) decoded = raw;
    } catch (_) {}

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StudyApiException(
        (decoded['error'] as String?) ??
            'Server request failed (${response.statusCode}).',
        response.statusCode,
      );
    }
    return decoded;
  }

  /// Streams Server-Sent Events (SSE) over a POST request on Web, Android, and desktop.
  Stream<({String event, Map<String, dynamic> data})> _sendSsePost(
    String path, {
    required Map<String, dynamic> body,
    required String sessionId,
  }) async* {
    final request = http.Request('POST', _uri(path))
      ..headers.addAll({
        ..._headers(sessionId),
        'Accept': 'text/event-stream',
        'Cache-Control': 'no-cache',
      })
      ..body = jsonEncode(body);

    final response = await _client.send(request);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final errBody = await response.stream.bytesToString();
      String message = 'Server stream failed (${response.statusCode}).';
      try {
        final raw = jsonDecode(errBody);
        if (raw is Map<String, dynamic> && raw['error'] is String) {
          message = raw['error'] as String;
        }
      } catch (_) {}
      throw StudyApiException(message, response.statusCode);
    }

    String currentEvent = 'message';
    final dataLines = <String>[];

    Map<String, dynamic>? decodePayload() {
      if (dataLines.isEmpty) return null;
      final joined = dataLines.join('\n').trim();
      dataLines.clear();
      if (joined.isEmpty) return null;
      try {
        final decoded = jsonDecode(joined);
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {}
      return null;
    }

    await for (final line
        in response.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) {
        final payload = decodePayload();
        if (payload != null) {
          yield (event: currentEvent, data: payload);
        }
        currentEvent = 'message';
        continue;
      }
      if (line.startsWith(':')) continue;
      if (line.startsWith('event:')) {
        currentEvent = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        dataLines.add(line.substring(5).trimLeft());
      }
    }

    final trailing = decodePayload();
    if (trailing != null) {
      yield (event: currentEvent, data: trailing);
    }
  }

  Future<List<StudyTopic>> scanHomeworkOrSyllabus({
    required Uint8List fileBytes,
    required String mimeType,
    required String filename,
    required String sessionId,
  }) async {
    final data = await _postJson(
      '/api/scan',
      sessionId: sessionId,
      body: {
        'fileBase64': base64Encode(fileBytes),
        'mimeType': mimeType,
        'filename': filename,
      },
    );

    final items = data['items'] as List<dynamic>? ?? const [];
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
    final data = await _postJson(
      '/api/stt',
      sessionId: sessionId,
      body: {
        'audioBase64': base64Encode(audioBytes),
        'mimeType': mimeType,
        'language': language.id,
      },
    );

    return SttResult(
      transcript: (data['transcript'] as String? ?? '').trim(),
      detectedLanguageCode:
          (data['detectedLanguageCode'] as String? ?? 'en-IN').trim(),
    );
  }

  /// Streams tutor reply chunks in real time via SSE (/api/chat-stream).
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
    final trimmedHistory = history.length > 10
        ? history.sublist(history.length - 10)
        : history;

    await for (final evt in _sendSsePost(
      '/api/chat-stream',
      sessionId: sessionId,
      body: {
        'userMessage': userMessage,
        'topic': currentTopic,
        'extractedNotes': extractedNotes,
        'history': trimmedHistory.map((m) => m.toApiJson()).toList(),
        'language': language.id,
        'detectedLanguageCode': detectedLanguageCode,
        'persona': persona,
        'spokenMode': spokenMode,
      },
    )) {
      final d = evt.data;
      switch (evt.event) {
        case 'delta':
          yield ChatStreamEvent(
            type: 'delta',
            text: (d['text'] as String? ?? ''),
          );
          break;
        case 'done':
          yield ChatStreamEvent(
            type: 'done',
            reply: (d['reply'] as String? ?? '').trim(),
            flagged: d['flagged'] as bool? ?? false,
            languageCode:
                (d['languageCode'] as String? ?? language.ttsCode).trim(),
            voice: (d['voice'] as String? ?? '').trim(),
          );
          break;
        case 'error':
          yield ChatStreamEvent(
            type: 'error',
            error: (d['error'] as String? ?? 'Tutor stream failed.').trim(),
          );
          break;
      }
    }
  }

  /// Streams a native Gemini Live speech-to-speech turn over a single SSE connection (/api/voice-turn-stream).
  /// Eliminates all HTTP metadata polling.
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
    final trimmedHistory = history.length > 10
        ? history.sublist(history.length - 10)
        : history;

    await for (final evt in _sendSsePost(
      '/api/voice-turn-stream',
      sessionId: sessionId,
      body: {
        'audioBase64': base64Encode(audioBytes),
        'mimeType': mimeType,
        'topic': currentTopic,
        'extractedNotes': extractedNotes,
        'history': trimmedHistory.map((m) => m.toApiJson()).toList(),
        'language': language.id,
        'detectedLanguageCode': detectedLanguageCode,
        'persona': persona,
      },
    )) {
      final d = evt.data;
      switch (evt.event) {
        case 'audio':
          yield VoiceTurnStreamEvent(
            type: 'audio',
            streamId: (d['streamId'] as String? ?? '').trim(),
            audioUrl: (d['audioUrl'] as String? ?? '').trim(),
            languageCode:
                (d['languageCode'] as String? ?? language.ttsCode).trim(),
            voice: (d['voice'] as String? ?? '').trim(),
          );
          break;
        case 'transcript':
          yield VoiceTurnStreamEvent(
            type: 'transcript',
            text: (d['text'] as String? ?? '').trim(),
          );
          break;
        case 'delta':
          yield VoiceTurnStreamEvent(
            type: 'delta',
            text: (d['text'] as String? ?? ''),
          );
          break;
        case 'done':
          yield VoiceTurnStreamEvent(
            type: 'done',
            streamId: (d['streamId'] as String? ?? '').trim(),
            transcript: (d['transcript'] as String? ?? '').trim(),
            reply: (d['reply'] as String? ?? '').trim(),
            languageCode:
                (d['languageCode'] as String? ?? language.ttsCode).trim(),
            voice: (d['voice'] as String? ?? '').trim(),
            flagged: d['flagged'] as bool? ?? false,
          );
          break;
        case 'error':
          yield VoiceTurnStreamEvent(
            type: 'error',
            error: (d['error'] as String? ?? 'Voice stream failed.').trim(),
          );
          break;
      }
    }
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
    final trimmedHistory = history.length > 10
        ? history.sublist(history.length - 10)
        : history;

    final data = await _postJson(
      '/api/chat',
      sessionId: sessionId,
      body: {
        'userMessage': userMessage,
        'topic': currentTopic,
        'extractedNotes': extractedNotes,
        'history': trimmedHistory.map((m) => m.toApiJson()).toList(),
        'language': language.id,
        'detectedLanguageCode': detectedLanguageCode,
        'persona': persona,
        'spokenMode': spokenMode,
      },
    );

    return TutorReply(
      reply: (data['reply'] as String? ?? '').trim(),
      flagged: data['flagged'] as bool? ?? false,
      languageCode: (data['languageCode'] as String? ?? language.ttsCode).trim(),
    );
  }

  Future<Uint8List?> synthesizeSpeech({
    required String text,
    required StudyLanguage language,
    required String sessionId,
    String? detectedLanguageCode,
  }) async {
    final data = await _postJson(
      '/api/tts',
      sessionId: sessionId,
      body: {
        'text': text,
        'language': language.id,
        'detectedLanguageCode': detectedLanguageCode,
      },
    );

    final audioB64 = data['audioBase64'] as String?;
    if (audioB64 == null || audioB64.isEmpty) return null;
    return base64Decode(audioB64);
  }

  /// Non-blocking call fired when listening starts to pre-warm the Gemini Live socket.
  Future<void> warmupLiveSession({
    required String currentTopic,
    required String extractedNotes,
    required List<ChatMessage> history,
    required StudyLanguage language,
    required String persona,
    required String sessionId,
    String? detectedLanguageCode,
  }) async {
    final trimmedHistory = history.length > 10
        ? history.sublist(history.length - 10)
        : history;
    try {
      await _postJson(
        '/api/live-warmup',
        sessionId: sessionId,
        body: {
          'topic': currentTopic,
          'extractedNotes': extractedNotes,
          'history': trimmedHistory.map((m) => m.toApiJson()).toList(),
          'language': language.id,
          'detectedLanguageCode': detectedLanguageCode,
          'persona': persona,
        },
      );
    } catch (_) {
      // Best-effort warmup only
    }
  }

  /// Fast single-round-trip speech-to-speech turn powered by Gemini Live.
  /// Returns a progressive WAV stream URL + initial transcript/reply as soon as the first audio chunk arrives.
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
    final trimmedHistory = history.length > 10
        ? history.sublist(history.length - 10)
        : history;

    final data = await _postJson(
      '/api/voice-turn',
      sessionId: sessionId,
      body: {
        'audioBase64': base64Encode(audioBytes),
        'mimeType': mimeType,
        'topic': currentTopic,
        'extractedNotes': extractedNotes,
        'history': trimmedHistory.map((m) => m.toApiJson()).toList(),
        'language': language.id,
        'detectedLanguageCode': detectedLanguageCode,
        'persona': persona,
      },
    );

    return VoiceTurnResult(
      streamId: (data['streamId'] as String? ?? '').trim(),
      audioUrl: (data['audioUrl'] as String? ?? '').trim(),
      metaUrl: (data['metaUrl'] as String? ?? '').trim(),
      languageCode: (data['languageCode'] as String? ?? language.ttsCode).trim(),
      voice: (data['voice'] as String? ?? '').trim(),
      transcript: (data['transcript'] as String? ?? '').trim(),
      reply: (data['reply'] as String? ?? '').trim(),
    );
  }

  Future<VoiceTurnMeta?> fetchVoiceMeta({
    required String streamId,
    required String sessionId,
  }) async {
    final response = await _client.get(
      _uri('/api/voice-meta/$streamId'),
      headers: _headers(sessionId),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) return null;
    try {
      final raw = jsonDecode(response.body);
      if (raw is! Map<String, dynamic>) return null;
      return VoiceTurnMeta(
        done: raw['done'] as bool? ?? false,
        error: raw['error'] as String?,
        transcript: (raw['transcript'] as String? ?? '').trim(),
        reply: (raw['reply'] as String? ?? '').trim(),
        languageCode: (raw['languageCode'] as String? ?? 'en-IN').trim(),
        voice: (raw['voice'] as String? ?? '').trim(),
        flagged: raw['flagged'] as bool? ?? false,
      );
    } catch (_) {
      return null;
    }
  }

  void close() => _client.close();
}
