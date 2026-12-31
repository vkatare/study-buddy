import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'models.dart';

class StudyStorage {
  // Preserve all existing storage keys so saved user data stays intact
  static const _topicsKey = 'study_topics_v1';
  static const _planKey = 'study_plan_v1';
  static const _langKey = 'study_language_v1';
  static const _personaKey = 'study_persona_v1';
  static const _voiceModeKey = 'study_voice_mode_v1';
  static const _activeTopicKey = 'study_active_topic_v1';
  static const _sessionIdKey = 'study_session_id_v1';
  static const _chatHistoryKey = 'study_chat_history_v1';

  static const int maxSavedMessages = 10;

  Future<String> loadOrCreateSessionId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_sessionIdKey);
    if (existing != null && existing.trim().isNotEmpty) {
      return existing;
    }
    final created = 'session_${DateTime.now().microsecondsSinceEpoch}';
    await prefs.setString(_sessionIdKey, created);
    return created;
  }

  Future<List<StudyTopic>> loadTopics() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_topicsKey);
    if (raw == null || raw.isEmpty) {
      return const [
        StudyTopic(
          id: 'default_1',
          subject: 'Physics',
          chapter: 'Reflection & Refraction',
          subtopics: ['Laws of reflection', 'Snell’s law', 'Lenses'],
        ),
        StudyTopic(
          id: 'default_2',
          subject: 'History',
          chapter: 'Indian Independence Movement',
          subtopics: ['1857 Revolt', 'Non-Cooperation', 'Quit India'],
        ),
        StudyTopic(
          id: 'default_3',
          subject: 'Math',
          chapter: 'Quadratic Equations',
          subtopics: ['Factorisation', 'Quadratic formula', 'Discriminant'],
        ),
      ];
    }
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => StudyTopic.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<void> saveTopics(List<StudyTopic> topics) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _topicsKey,
      jsonEncode(topics.map((t) => t.toJson()).toList()),
    );
  }

  Future<List<DayPlan>> loadPlan() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_planKey);
    if (raw == null || raw.isEmpty) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => DayPlan.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<void> savePlan(List<DayPlan> plan) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _planKey,
      jsonEncode(plan.map((d) => d.toJson()).toList()),
    );
  }

  Future<List<ChatMessage>> loadChatHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_chatHistoryKey);
    if (raw == null || raw.isEmpty) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    final messages = list
        .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    if (messages.length > maxSavedMessages) {
      return messages.sublist(messages.length - maxSavedMessages);
    }
    return messages;
  }

  Future<void> saveChatHistory(List<ChatMessage> history) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = history.length > maxSavedMessages
        ? history.sublist(history.length - maxSavedMessages)
        : history;
    await prefs.setString(
      _chatHistoryKey,
      jsonEncode(trimmed.map((m) => m.toJson()).toList()),
    );
  }

  Future<Map<String, String>> loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    return {
      'language': prefs.getString(_langKey) ?? StudyLanguage.hinglish.id,
      'persona': prefs.getString(_personaKey) ?? 'Friendly Classmate',
      'voiceMode': prefs.getString(_voiceModeKey) ?? VoiceMode.geminiHd.name,
      'activeTopic': prefs.getString(_activeTopicKey) ?? '',
    };
  }

  Future<void> savePreference(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    final storageKey = switch (key) {
      'language' => _langKey,
      'persona' => _personaKey,
      'voiceMode' => _voiceModeKey,
      'activeTopic' => _activeTopicKey,
      _ => key,
    };
    await prefs.setString(storageKey, value);
  }
}
