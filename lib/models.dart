enum VoiceMode { geminiHd, instant }

enum ReplySpeed { fast, smart }

class StudyLanguage {
  final String id; // auto, en-IN, hinglish, hi-IN, mr-IN, ta-IN
  final String label;
  final String sttCode;
  final String sttMode;
  final String ttsCode;

  const StudyLanguage({
    required this.id,
    required this.label,
    required this.sttCode,
    required this.sttMode,
    required this.ttsCode,
  });

  static const auto = StudyLanguage(
    id: 'auto',
    label: 'Auto-Detect',
    sttCode: 'unknown',
    sttMode: 'transcribe',
    ttsCode: 'en-IN',
  );

  static const english = StudyLanguage(
    id: 'en-IN',
    label: 'English',
    sttCode: 'en-IN',
    sttMode: 'transcribe',
    ttsCode: 'en-IN',
  );

  // Roman-script Hinglish is pronounced cleanly with en-IN TTS instead of hi-IN.
  static const hinglish = StudyLanguage(
    id: 'hinglish',
    label: 'Hinglish',
    sttCode: 'hi-IN',
    sttMode: 'codemix',
    ttsCode: 'en-IN',
  );

  static const hindi = StudyLanguage(
    id: 'hi-IN',
    label: 'Hindi',
    sttCode: 'hi-IN',
    sttMode: 'transcribe',
    ttsCode: 'hi-IN',
  );

  static const marathi = StudyLanguage(
    id: 'mr-IN',
    label: 'Marathi',
    sttCode: 'mr-IN',
    sttMode: 'transcribe',
    ttsCode: 'mr-IN',
  );

  static const tamil = StudyLanguage(
    id: 'ta-IN',
    label: 'Tamil',
    sttCode: 'ta-IN',
    sttMode: 'transcribe',
    ttsCode: 'ta-IN',
  );

  static const List<StudyLanguage> all = [
    auto,
    english,
    hinglish,
    hindi,
    marathi,
    tamil,
  ];

  static StudyLanguage fromIdOrLabel(String value) {
    final normalized = value.trim().toLowerCase();
    for (final lang in all) {
      if (lang.id.toLowerCase() == normalized ||
          lang.label.toLowerCase() == normalized) {
        return lang;
      }
    }
    return hinglish;
  }
}

class ChatMessage {
  final String role; // 'user' | 'assistant'
  final String content;
  final String? languageCode;
  final String timestampIso;

  const ChatMessage({
    required this.role,
    required this.content,
    this.languageCode,
    required this.timestampIso,
  });

  Map<String, dynamic> toJson() => {
        'role': role,
        'content': content,
        'languageCode': languageCode,
        'timestampIso': timestampIso,
      };

  Map<String, String> toApiJson() => {
        'role': role,
        'content': content,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        role: (json['role'] as String?) == 'assistant' ? 'assistant' : 'user',
        content: json['content'] as String? ?? '',
        languageCode: json['languageCode'] as String?,
        timestampIso: json['timestampIso'] as String? ??
            DateTime.now().toIso8601String(),
      );
}

class StudyTopic {
  final String id;
  final String subject;
  final String chapter;
  final List<String> subtopics;
  final bool isCompleted;
  // Saved once from Gemini Helium photo/PDF scan so files are never re-sent
  final String extractedNotes;
  final List<String> equations;
  final List<String> diagramDescriptions;

  const StudyTopic({
    required this.id,
    required this.subject,
    required this.chapter,
    this.subtopics = const [],
    this.isCompleted = false,
    this.extractedNotes = '',
    this.equations = const [],
    this.diagramDescriptions = const [],
  });

  String get displayTitle =>
      subject.trim().isEmpty ? chapter : '$subject: $chapter';

  String get focusContext => subtopics.isEmpty
      ? displayTitle
      : '$displayTitle (${subtopics.join(', ')})';

  bool get hasExtractedContent =>
      extractedNotes.trim().isNotEmpty ||
      equations.isNotEmpty ||
      diagramDescriptions.isNotEmpty;

  /// Formats saved Gemini-extracted notes, math equations, and diagram descriptions
  /// for injection into the Gemini tutor system prompt.
  String buildNotesContext() {
    final buf = StringBuffer();
    if (extractedNotes.trim().isNotEmpty) {
      buf.writeln('Notes: ${extractedNotes.trim()}');
    }
    if (equations.isNotEmpty) {
      buf.writeln('Math Equations:');
      for (final eq in equations) {
        buf.writeln('- $eq');
      }
    }
    if (diagramDescriptions.isNotEmpty) {
      buf.writeln('Diagrams & Figures:');
      for (final d in diagramDescriptions) {
        buf.writeln('- $d');
      }
    }
    return buf.toString().trim();
  }

  StudyTopic copyWith({
    bool? isCompleted,
    String? extractedNotes,
    List<String>? equations,
    List<String>? diagramDescriptions,
  }) =>
      StudyTopic(
        id: id,
        subject: subject,
        chapter: chapter,
        subtopics: subtopics,
        isCompleted: isCompleted ?? this.isCompleted,
        extractedNotes: extractedNotes ?? this.extractedNotes,
        equations: equations ?? this.equations,
        diagramDescriptions: diagramDescriptions ?? this.diagramDescriptions,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'subject': subject,
        'chapter': chapter,
        'subtopics': subtopics,
        'isCompleted': isCompleted,
        'extractedNotes': extractedNotes,
        'equations': equations,
        'diagramDescriptions': diagramDescriptions,
      };

  factory StudyTopic.fromJson(Map<String, dynamic> json) => StudyTopic(
        id: json['id'] as String,
        subject: json['subject'] as String? ?? 'General',
        chapter: json['chapter'] as String? ?? 'Topic',
        subtopics: (json['subtopics'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        isCompleted: json['isCompleted'] as bool? ?? false,
        extractedNotes: json['extractedNotes'] as String? ?? '',
        equations: (json['equations'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        diagramDescriptions: (json['diagramDescriptions'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
      );
}

class DayPlan {
  final int dayNumber;
  final double hours;
  final String label;
  final List<String> topicTitles;
  final bool isRevision;

  const DayPlan({
    required this.dayNumber,
    required this.hours,
    required this.label,
    required this.topicTitles,
    this.isRevision = false,
  });

  String get primaryTopic =>
      topicTitles.isNotEmpty ? topicTitles.first : 'General Revision';

  String get summary => topicTitles.join(' • ');

  Map<String, dynamic> toJson() => {
        'dayNumber': dayNumber,
        'hours': hours,
        'label': label,
        'topicTitles': topicTitles,
        'isRevision': isRevision,
      };

  factory DayPlan.fromJson(Map<String, dynamic> json) => DayPlan(
        dayNumber: json['dayNumber'] as int? ?? 1,
        hours: (json['hours'] as num?)?.toDouble() ?? 2.0,
        label: json['label'] as String? ?? 'Day 1',
        topicTitles: (json['topicTitles'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        isRevision: json['isRevision'] as bool? ?? false,
      );
}
