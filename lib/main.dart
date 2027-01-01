import 'dart:async';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:material_ui/material_ui.dart';
import 'gemini_service.dart';
import 'live_voice_service.dart';
import 'models.dart';
import 'storage_service.dart';
import 'study_api_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const StudyBuddyApp());
}

class StudyBuddyApp extends StatelessWidget {
  const StudyBuddyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AI Study Buddy',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF4F46E5),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: const Color(0xFF6366F1),
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      themeMode: ThemeMode.system,
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final GeminiStudyService _geminiScanner = GeminiStudyService();
  final StudyApiService _api = StudyApiService();
  final StudyStorage _storage = StudyStorage();
  final GlobalKey<_FocusBuddyTabState> _buddyKey = GlobalKey();

  // AI Study Buddy remains Tab 0 (primary home screen)
  int _selectedIndex = 0;
  bool _loaded = false;

  String _sessionId = 'default';
  List<StudyTopic> _topics = [];
  List<DayPlan> _timetable = [];
  List<ChatMessage> _chatHistory = [];
  String _activeTopic = 'Physics: Reflection & Refraction';
  StudyLanguage _language = StudyLanguage.hinglish;
  String _persona = 'Friendly Classmate';
  VoiceMode _voiceMode = VoiceMode.geminiHd;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    final sessionId = await _storage.loadOrCreateSessionId();
    final topics = await _storage.loadTopics();
    final plan = await _storage.loadPlan();
    final history = await _storage.loadChatHistory();
    final prefs = await _storage.loadPreferences();
    final savedTopic = prefs['activeTopic'] ?? '';

    if (!mounted) return;
    setState(() {
      _sessionId = sessionId;
      _topics = topics;
      _timetable = plan;
      _chatHistory = history;
      _language = StudyLanguage.fromIdOrLabel(prefs['language'] ?? 'hinglish');
      _persona = prefs['persona'] ?? 'Friendly Classmate';
      _voiceMode = prefs['voiceMode'] == VoiceMode.instant.name
          ? VoiceMode.instant
          : VoiceMode.geminiHd;
      _activeTopic = savedTopic.isNotEmpty
          ? savedTopic
          : (topics.isNotEmpty ? topics.first.focusContext : 'General Revision');
      _loaded = true;
    });
  }

  StudyTopic? get _activeTopicModel {
    for (final t in _topics) {
      if (t.focusContext == _activeTopic ||
          t.displayTitle == _activeTopic ||
          _activeTopic.contains(t.chapter)) {
        return t;
      }
    }
    return null;
  }

  void _addTopics(List<StudyTopic> newTopics) {
    setState(() {
      _topics = [..._topics, ...newTopics];
      if (_topics.length == newTopics.length && newTopics.isNotEmpty) {
        _activeTopic = newTopics.first.focusContext;
      }
    });
    _storage.saveTopics(_topics);
    _storage.savePreference('activeTopic', _activeTopic);
  }

  void _toggleTopic(String id) {
    setState(() {
      _topics = _topics
          .map((t) => t.id == id ? t.copyWith(isCompleted: !t.isCompleted) : t)
          .toList();
    });
    _storage.saveTopics(_topics);
  }

  void _deleteTopic(String id) {
    setState(() {
      _topics = _topics.where((t) => t.id != id).toList();
    });
    _storage.saveTopics(_topics);
  }

  void _updateTimetable(List<DayPlan> schedule) {
    setState(() {
      _timetable = schedule;
      _selectedIndex = 2;
    });
    _storage.savePlan(_timetable);
  }

  void _appendChatMessages(List<ChatMessage> newMessages) {
    setState(() {
      final combined = [..._chatHistory, ...newMessages];
      _chatHistory = combined.length > StudyStorage.maxSavedMessages
          ? combined.sublist(combined.length - StudyStorage.maxSavedMessages)
          : combined;
    });
    _storage.saveChatHistory(_chatHistory);
  }

  void _clearChatHistory() {
    setState(() => _chatHistory = []);
    _storage.saveChatHistory(const []);
  }

  void _focusOnTopic(String topicContext, {bool autoStart = true}) {
    final changed = topicContext != _activeTopic;
    setState(() {
      _activeTopic = topicContext;
      _selectedIndex = 0;
    });
    _storage.savePreference('activeTopic', topicContext);
    if (changed) _clearChatHistory();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _buddyKey.currentState?.handleTopicChanged(
        topicContext,
        autoStart: autoStart,
      );
    });
  }

  void _updateLanguage(StudyLanguage lang) {
    setState(() => _language = lang);
    _storage.savePreference('language', lang.id);
  }

  void _updatePersona(String persona) {
    setState(() => _persona = persona);
    _storage.savePreference('persona', persona);
  }

  void _updateVoiceMode(VoiceMode mode) {
    setState(() => _voiceMode = mode);
    _storage.savePreference('voiceMode', mode.name);
    _buddyKey.currentState?.handleVoiceModeChanged(mode);
  }

  @override
  void dispose() {
    _geminiScanner.close();
    _api.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    final activeModel = _activeTopicModel;
    final extractedNotes = activeModel?.buildNotesContext() ?? '';

    return Scaffold(
      body: SafeArea(
        child: IndexedStack(
          index: _selectedIndex,
          children: [
            FocusBuddyTab(
              key: _buddyKey,
              api: _api,
              sessionId: _sessionId,
              topics: _topics,
              currentTopic: _activeTopic,
              activeTopicModel: activeModel,
              extractedNotes: extractedNotes,
              chatHistory: _chatHistory,
              language: _language,
              persona: _persona,
              voiceMode: _voiceMode,
              onSelectTopic: (t) => _focusOnTopic(t, autoStart: false),
              onLanguageChanged: _updateLanguage,
              onPersonaChanged: _updatePersona,
              onVoiceModeChanged: _updateVoiceMode,
              onMessagesAdded: _appendChatMessages,
            ),
            SyllabusTab(
              geminiScanner: _geminiScanner,
              sessionId: _sessionId,
              topics: _topics,
              onTopicsAdded: _addTopics,
              onToggleTopic: _toggleTopic,
              onDeleteTopic: _deleteTopic,
              onFocusTopic: (t) => _focusOnTopic(t.focusContext),
              onScheduleGenerated: _updateTimetable,
            ),
            TimetableTab(
              timetable: _timetable,
              onStartDay: (day) => _focusOnTopic(day.primaryTopic),
              onGoToSyllabus: () => setState(() => _selectedIndex = 1),
            ),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (idx) => setState(() => _selectedIndex = idx),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.graphic_eq_outlined),
            selectedIcon: Icon(Icons.graphic_eq),
            label: 'Buddy',
          ),
          NavigationDestination(
            icon: Icon(Icons.menu_book_outlined),
            selectedIcon: Icon(Icons.menu_book),
            label: 'Syllabus',
          ),
          NavigationDestination(
            icon: Icon(Icons.calendar_month_outlined),
            selectedIcon: Icon(Icons.calendar_month),
            label: 'Plan',
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// TAB 1 (PRIMARY): STUDY BUDDY (GEMINI LIVE VOICE + CHAT + TTS)
// ============================================================================
class FocusBuddyTab extends StatefulWidget {
  final StudyApiService api;
  final String sessionId;
  final List<StudyTopic> topics;
  final String currentTopic;
  final StudyTopic? activeTopicModel;
  final String extractedNotes;
  final List<ChatMessage> chatHistory;
  final StudyLanguage language;
  final String persona;
  final VoiceMode voiceMode;
  final ValueChanged<String> onSelectTopic;
  final ValueChanged<StudyLanguage> onLanguageChanged;
  final ValueChanged<String> onPersonaChanged;
  final ValueChanged<VoiceMode> onVoiceModeChanged;
  final ValueChanged<List<ChatMessage>> onMessagesAdded;

  const FocusBuddyTab({
    super.key,
    required this.api,
    required this.sessionId,
    required this.topics,
    required this.currentTopic,
    required this.activeTopicModel,
    required this.extractedNotes,
    required this.chatHistory,
    required this.language,
    required this.persona,
    required this.voiceMode,
    required this.onSelectTopic,
    required this.onLanguageChanged,
    required this.onPersonaChanged,
    required this.onVoiceModeChanged,
    required this.onMessagesAdded,
  });

  @override
  State<FocusBuddyTab> createState() => _FocusBuddyTabState();
}

class _FocusBuddyTabState extends State<FocusBuddyTab>
    with WidgetsBindingObserver {
  final VoiceCaptureService _recorder = VoiceCaptureService();
  final AudioPlayer _audioPlayer = AudioPlayer();
  final FlutterTts _tts = FlutterTts();
  final TextEditingController _chatController = TextEditingController();

  StreamSubscription<PlayerState>? _playerStateSub;
  StreamSubscription<void>? _playerCompleteSub;
  Timer? _sessionTimer;
  Timer? _autoListenTimer;
  int _sessionSeconds = 0;

  Uint8List? _lastAudioBytes;
  String? _lastVoiceStreamUrl;
  String? _lastSpokenText;
  String? _lastDetectedLanguageCode;
  String _latestReply =
      'Tap the orb to start Live voice with your Study Buddy.';
  String _recognizedWords = '';

  bool _sessionActive = false;
  bool _handsFreeMode = false;
  bool _isRecording = false;
  bool _isTranscribing = false;
  bool _isThinking = false;
  bool _isSpeaking = false;
  bool _isMuted = false;
  bool _showTranscript = false;
  double _micLevel = 0.0;

  String _activeTtsLocale = '';
  final List<String> _speechQueue = [];
  String _sentenceBuffer = '';
  bool _isPumpingSpeech = false;
  bool _streamSpeechComplete = false;
  Completer<void>? _activePlayerCompleter;
  final Map<String, Future<Uint8List?>> _ttsPrefetch = {};

  int _turnToken = 0;
  int _handsFreeToken = 0;
  bool _handlingPlaybackEnd = false;

  static const _personas = [
    'Friendly Classmate',
    'Strict Senior',
    'Calm Mentor',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initAudio();
    _checkApiKeyOnStart();
  }

  Future<void> _checkApiKeyOnStart() async {
    final hasKey = await StudyApiService.hasAnyApiKey();
    if (!hasKey && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openApiKeyDialog(isFirstSetup: true);
      });
    }
  }

  Future<void> _openApiKeyDialog({bool isFirstSetup = false}) async {
    final existing = await StudyApiService.loadSavedKeysRaw();
    if (!mounted) return;
    final controller = TextEditingController(text: existing);
    await showDialog<void>(
      context: context,
      barrierDismissible: !isFirstSetup,
      builder: (ctx) => AlertDialog(
        title: Text(isFirstSetup ? 'Enter Gemini API Key' : 'Manage Gemini API Keys'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Paste your Gemini API key below. You can also paste multiple keys separated by commas so the app auto-switches if one runs out of quota.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Gemini API Key(s)',
                hintText: 'AIzaSy...',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          if (!isFirstSetup)
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
          FilledButton(
            onPressed: () async {
              final raw = controller.text.trim();
              if (raw.isEmpty) return;
              await StudyApiService.saveApiKeysRaw(raw);
              if (ctx.mounted) Navigator.pop(ctx);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Gemini API key saved on device!')),
                );
              }
            },
            child: const Text('Save Key'),
          ),
        ],
      ),
    );
    controller.dispose();
  }

  /// Real app-exit / background detection on Android
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      if (_handsFreeMode) {
        unawaited(_stopHandsFreeMode());
      }
      if (_sessionActive && !_isMuted) {
        _sendToBuddy(
          'I just minimized the app during my focus session. Give me a warm 1-sentence nudge to come back and finish ${widget.currentTopic}.',
          spokenMode: true,
        );
      }
    }
  }

  Future<void> _initAudio() async {
    await _tts.awaitSpeakCompletion(true);
    await _tts.setSpeechRate(0.54);
    await _tts.setPitch(1.0);

    _tts.setStartHandler(() {
      if (mounted) setState(() => _isSpeaking = true);
    });
    _tts.setCompletionHandler(() {
      if (!mounted) return;
      _onTtsPlaybackFinished();
    });
    _tts.setCancelHandler(() {
      if (mounted) setState(() => _isSpeaking = false);
    });
    _tts.setErrorHandler((msg) {
      if (mounted) setState(() => _isSpeaking = false);
      debugPrint('Fallback TTS error: $msg');
    });

    _playerStateSub = _audioPlayer.onPlayerStateChanged.listen((state) {
      if (!mounted) return;
      if (state == PlayerState.playing) {
        setState(() => _isSpeaking = true);
      } else if (state == PlayerState.stopped || state == PlayerState.paused) {
        setState(() => _isSpeaking = false);
      }
    });

    // Maps to HTML5 <audio>.onended on Chrome Web and native completion on mobile.
    // Automatically restarts mic listening when Hands-Free Mode is active.
    _playerCompleteSub = _audioPlayer.onPlayerComplete.listen((_) {
      if (!mounted) return;
      _onTtsPlaybackFinished();
    });
  }

  void _onTtsPlaybackFinished() {
    if (_activePlayerCompleter != null && !_activePlayerCompleter!.isCompleted) {
      _activePlayerCompleter!.complete();
    }
    if (_isPumpingSpeech || _speechQueue.isNotEmpty || (!_streamSpeechComplete && _isThinking)) {
      return;
    }
    if (_handlingPlaybackEnd) return;
    _handlingPlaybackEnd = true;
    if (mounted) {
      setState(() => _isSpeaking = false);
    }
    if (_handsFreeMode && !_isMuted && !_isThinking && !_isTranscribing) {
      _scheduleNextHandsFreeListen(delayMs: 120);
    }
    Future<void>.microtask(() => _handlingPlaybackEnd = false);
  }

  void _scheduleNextHandsFreeListen({int delayMs = 280}) {
    _autoListenTimer?.cancel();
    final loopToken = _handsFreeToken;
    _autoListenTimer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted ||
          !_handsFreeMode ||
          _isMuted ||
          loopToken != _handsFreeToken ||
          _isThinking ||
          _isTranscribing ||
          _isSpeaking ||
          _isRecording) {
        return;
      }
      unawaited(_startHandsFreeListening(loopToken));
    });
  }

  String _cleanForDeviceTts(String raw) {
    return raw
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
        .replaceAll(RegExp(r'[*#`_]'), '')
        .replaceAll(RegExp(r'\.{2,}|…+'), ',')
        .replaceAll(RegExp(r'\r?\n+'), '. ')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
  }

  void _ensureTimerRunning() {
    if (_sessionActive) return;
    _sessionActive = true;
    _sessionTimer?.cancel();
    _sessionTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _sessionSeconds++);
    });
  }

  String get _formattedTimer {
    final m = (_sessionSeconds ~/ 60).toString().padLeft(2, '0');
    final s = (_sessionSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> handleTopicChanged(String topic, {bool autoStart = true}) async {
    await _stopHandsFreeMode();
    await _stopAllAudio();
    if (!mounted) return;
    setState(() {
      _isRecording = false;
      _micLevel = 0.0;
      _recognizedWords = '';
      if (!autoStart) {
        _latestReply =
            'Switched to $topic. Tap the orb to start Live voice.';
      }
    });
    if (autoStart) {
      await startSessionWithTopic(topic);
    }
  }

  Future<void> handleVoiceModeChanged(VoiceMode mode) async {
    await _stopAllAudio();
  }

  Future<void> startSessionWithTopic(String topic) async {
    _ensureTimerRunning();
    _handsFreeToken++;
    if (mounted) {
      setState(() {
        _handsFreeMode = true;
        _isMuted = false;
      });
    }
    await _sendToBuddy(
      "Hi! I'm starting my focus session on $topic. Greet me casually in 2 short upbeat sentences and ask one quick starter question.",
      spokenMode: true,
    );
  }

  Future<void> _stopAllAudio() async {
    _turnToken++;
    _autoListenTimer?.cancel();
    _speechQueue.clear();
    _sentenceBuffer = '';
    _ttsPrefetch.clear();
    _isPumpingSpeech = false;
    _streamSpeechComplete = true;
    if (_activePlayerCompleter != null && !_activePlayerCompleter!.isCompleted) {
      _activePlayerCompleter!.complete();
    }
    _activePlayerCompleter = null;
    if (_isSpeaking) {
      unawaited(_audioPlayer.stop());
      unawaited(_tts.stop());
      if (mounted) setState(() => _isSpeaking = false);
    }
  }

  Future<void> _toggleHandsFreeMode() async {
    if (_handsFreeMode) {
      await _stopHandsFreeMode();
      return;
    }

    _ensureTimerRunning();
    await _stopAllAudio();
    _handsFreeToken++;
    final loopToken = _handsFreeToken;

    if (mounted) {
      setState(() {
        _handsFreeMode = true;
        _isMuted = false;
      });
    }

    if (!_isThinking && !_isTranscribing) {
      await _startHandsFreeListening(loopToken);
    }
  }

  Future<void> _stopHandsFreeMode() async {
    _handsFreeToken++;
    _autoListenTimer?.cancel();
    _autoListenTimer = null;
    await _recorder.cancel();
    await _stopAllAudio();
    if (mounted) {
      setState(() {
        _handsFreeMode = false;
        _isRecording = false;
        _micLevel = 0.0;
      });
    }
  }

  Future<void> _startHandsFreeListening(int loopToken) async {
    if (!mounted ||
        !_handsFreeMode ||
        _isMuted ||
        loopToken != _handsFreeToken ||
        _isRecording ||
        _isThinking ||
        _isTranscribing ||
        _isSpeaking) {
      return;
    }

    // Pre-warm the Gemini Live WebSocket in the background while the student speaks
    if (widget.voiceMode == VoiceMode.geminiHd) {
      unawaited(
        widget.api.warmupLiveSession(
          currentTopic: widget.currentTopic,
          extractedNotes: widget.extractedNotes,
          history: widget.chatHistory,
          language: widget.language,
          persona: widget.persona,
          sessionId: widget.sessionId,
          detectedLanguageCode: _lastDetectedLanguageCode,
        ),
      );
    }

    final started = await _recorder.startRecording(
      enableVad: true,
      silenceDuration: const Duration(milliseconds: 550),
      minSpeechRms: 0.016,
      onLevelChanged: (level) {
        if (!mounted || !_isRecording) return;
        // Throttle tiny visual jitter
        if ((level - _micLevel).abs() > 0.04) {
          setState(() => _micLevel = level);
        }
      },
      onVadSilence: (hasSpeech) {
        if (!mounted ||
            !_handsFreeMode ||
            loopToken != _handsFreeToken ||
            !_isRecording) {
          return;
        }
        if (!hasSpeech) {
          unawaited(_restartSilentHandsFreeClip(loopToken));
          return;
        }
        unawaited(_finishRecordingAndSend(fromHandsFree: true));
      },
    );

    if (!started) {
      if (mounted) {
        setState(() {
          _handsFreeMode = false;
          _isRecording = false;
          _micLevel = 0.0;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Microphone permission denied or unavailable.'),
          ),
        );
      }
      return;
    }

    if (mounted && _handsFreeMode && loopToken == _handsFreeToken) {
      setState(() {
        _isRecording = true;
        _micLevel = 0.0;
      });
    } else {
      await _recorder.cancel();
    }
  }

  Future<void> _restartSilentHandsFreeClip(int loopToken) async {
    await _recorder.cancel();
    if (!mounted) return;
    setState(() {
      _isRecording = false;
      _micLevel = 0.0;
    });
    if (_handsFreeMode && !_isMuted && loopToken == _handsFreeToken) {
      _scheduleNextHandsFreeListen(delayMs: 120);
    }
  }

  Future<void> _toggleRecording() async {
    if (_isThinking || _isTranscribing) return;

    // Always hands-free Live voice: tapping the orb starts continuous listening,
    // or stops the current session cleanly.
    if (_handsFreeMode) {
      if (_isRecording) {
        await _finishRecordingAndSend(fromHandsFree: true);
      } else {
        await _stopHandsFreeMode();
      }
      return;
    }

    await _toggleHandsFreeMode();
  }

  void _persistMessagesInBackground(List<ChatMessage> messages) {
    unawaited(Future<void>.microtask(() => widget.onMessagesAdded(messages)));
  }

  Future<void> _finishRecordingAndSend({bool fromHandsFree = false}) async {
    if (!_isRecording) return;
    setState(() {
      _isRecording = false;
      _micLevel = 0.0;
      _isTranscribing = true;
    });

    try {
      final wavBytes = await _recorder.stopAndBuildWav();
      if (wavBytes == null || wavBytes.length < 400) {
        if (mounted) setState(() => _isTranscribing = false);
        if (fromHandsFree && _handsFreeMode && !_isMuted) {
          _scheduleNextHandsFreeListen(delayMs: 220);
        }
        return;
      }

      // Fast path (default): single SSE stream for Gemini Live speech-to-speech.
      // Pushes progressive WAV URL, transcript, reply deltas, and done without polling.
      if (widget.voiceMode == VoiceMode.geminiHd && !_isMuted) {
        unawaited(_stopAllAudio());
        final token = _turnToken;
        bool receivedAudio = false;
        final replyBuf = StringBuffer();
        String finalTranscript = '';
        String finalLocale = _lastDetectedLanguageCode ?? widget.language.ttsCode;

        try {
          await for (final evt in widget.api.streamVoiceTurn(
            audioBytes: wavBytes,
            mimeType: 'audio/wav',
            currentTopic: widget.currentTopic,
            extractedNotes: widget.extractedNotes,
            history: widget.chatHistory,
            language: widget.language,
            persona: widget.persona,
            sessionId: widget.sessionId,
            detectedLanguageCode: _lastDetectedLanguageCode,
          )) {
            if (!mounted || token != _turnToken) return;

            switch (evt.type) {
              case 'audio':
                if (evt.audioUrl.isNotEmpty) {
                  receivedAudio = true;
                  final fullUrl = widget.api.resolveUrl(evt.audioUrl);
                  _lastAudioBytes = null;
                  _lastVoiceStreamUrl = fullUrl;
                  _lastDetectedLanguageCode = evt.languageCode;
                  finalLocale = evt.languageCode;
                  setState(() {
                    _isTranscribing = false;
                    _isThinking = false;
                    _isSpeaking = true;
                  });
                  // Non-blocking: start audio playback immediately without holding the SSE loop
                  unawaited(_audioPlayer.play(UrlSource(fullUrl)));
                }
                break;
              case 'transcript':
                if (evt.text.isNotEmpty) {
                  finalTranscript = evt.text;
                  _recognizedWords = evt.text;
                  if (_showTranscript) setState(() {});
                }
                break;
              case 'delta':
                if (evt.text.isNotEmpty) {
                  replyBuf.write(evt.text);
                  _latestReply = replyBuf.toString().trim();
                  _lastSpokenText = _latestReply;
                  if (_showTranscript) setState(() {});
                }
                break;
              case 'done':
                if (evt.transcript.isNotEmpty) {
                  finalTranscript = evt.transcript;
                  _recognizedWords = evt.transcript;
                }
                final completedReply = evt.reply.isNotEmpty
                    ? evt.reply
                    : replyBuf.toString().trim();
                if (completedReply.isNotEmpty) {
                  _latestReply = completedReply;
                  _lastSpokenText = completedReply;
                }
                finalLocale = evt.languageCode;
                _lastDetectedLanguageCode = evt.languageCode;
                if (_showTranscript) setState(() {});

                if (!evt.flagged && completedReply.isNotEmpty) {
                  final now = DateTime.now().toIso8601String();
                  final userLine = finalTranscript.isNotEmpty
                      ? finalTranscript
                      : '(voice message)';
                  _persistMessagesInBackground([
                    ChatMessage(
                      role: 'user',
                      content: userLine,
                      languageCode: finalLocale,
                      timestampIso: now,
                    ),
                    ChatMessage(
                      role: 'assistant',
                      content: completedReply,
                      languageCode: finalLocale,
                      timestampIso: now,
                    ),
                  ]);
                }
                break;
              case 'error':
                if (!receivedAudio) {
                  throw StudyApiException(
                    evt.error ?? 'Live voice stream failed.',
                  );
                }
                break;
            }
          }

          if (receivedAudio) return;
        } catch (liveErr) {
          debugPrint('Live voiceTurnStream fallback to fast transcribe+chat: $liveErr');
          if (receivedAudio) return;
        }
      }

      // Fast fallback / Instant mode: gemini-3.5-transcribe + SSE streaming chat + sentence-queue TTS
      final sttResult = await widget.api.transcribeAudio(
        audioBytes: wavBytes,
        mimeType: 'audio/wav',
        language: widget.language,
        sessionId: widget.sessionId,
      );

      if (!mounted) return;
      _lastDetectedLanguageCode = sttResult.detectedLanguageCode;
      _recognizedWords = sttResult.transcript;
      setState(() {
        _isTranscribing = false;
      });

      if (sttResult.transcript.isEmpty) {
        if (fromHandsFree && _handsFreeMode && !_isMuted) {
          _scheduleNextHandsFreeListen(delayMs: 220);
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not catch that—please try again.')),
        );
        return;
      }

      await _sendToBuddy(
        sttResult.transcript,
        spokenMode: true,
        detectedLanguageCode: sttResult.detectedLanguageCode,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _isTranscribing = false;
          if (fromHandsFree) _handsFreeMode = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Voice error: $e')),
        );
      }
    }
  }

  /// Extracts complete sentences from _sentenceBuffer so the very first sentence
  /// starts speaking immediately while the rest of the SSE response keeps generating.
  List<String> _drainCompleteSentences({bool flush = false}) {
    final ready = <String>[];
    final boundary = RegExp(r'(.*?[.!?।]+)(?:\s+|$)', dotAll: true);

    while (true) {
      final match = boundary.firstMatch(_sentenceBuffer);
      if (match != null && match.start == 0) {
        final sentence = match.group(1)?.trim() ?? '';
        _sentenceBuffer = _sentenceBuffer.substring(match.end);
        if (sentence.isNotEmpty) ready.add(sentence);
        continue;
      }

      final newlineIdx = _sentenceBuffer.indexOf('\n');
      if (newlineIdx >= 0) {
        final line = _sentenceBuffer.substring(0, newlineIdx).trim();
        _sentenceBuffer = _sentenceBuffer.substring(newlineIdx + 1);
        if (line.isNotEmpty) ready.add(line);
        continue;
      }

      // If a single long sentence is still streaming, flush at a comma/clause past 120 chars
      if (_sentenceBuffer.length >= 120) {
        final clauseIdx = _sentenceBuffer.lastIndexOf(RegExp(r'[,;:]\s'));
        if (clauseIdx > 30) {
          final clause = _sentenceBuffer.substring(0, clauseIdx + 1).trim();
          _sentenceBuffer = _sentenceBuffer.substring(clauseIdx + 1).trimLeft();
          if (clause.isNotEmpty) ready.add(clause);
          continue;
        }
      }
      break;
    }

    if (flush) {
      final tail = _sentenceBuffer.trim();
      _sentenceBuffer = '';
      if (tail.isNotEmpty) ready.add(tail);
    }

    return ready;
  }

  Future<void> _setDeviceTtsLanguageIfNeeded(String locale) async {
    if (_activeTtsLocale == locale) return;
    _activeTtsLocale = locale;
    await _tts.setLanguage(locale);
  }

  Future<Uint8List?> _prefetchSentenceAudio(String sentence, String locale) {
    final key = '$locale|$sentence';
    return _ttsPrefetch.putIfAbsent(
      key,
      () => widget.api
          .synthesizeSpeech(
            text: sentence,
            language: widget.language,
            detectedLanguageCode: locale,
            sessionId: widget.sessionId,
          )
          .catchError((Object e) {
        debugPrint('Sentence TTS prefetch fallback: $e');
        return null;
      }),
    );
  }

  void _enqueueSentences(List<String> sentences, int token, String locale) {
    if (_isMuted || token != _turnToken || sentences.isEmpty) return;
    for (final s in sentences) {
      final cleaned = _cleanForDeviceTts(s);
      if (cleaned.isEmpty) continue;
      _speechQueue.add(cleaned);
      if (widget.voiceMode == VoiceMode.geminiHd) {
        unawaited(_prefetchSentenceAudio(cleaned, locale));
      }
    }
    if (!_isPumpingSpeech && _speechQueue.isNotEmpty) {
      unawaited(_pumpSpeechQueue(token, locale));
    }
  }

  Future<void> _pumpSpeechQueue(int token, String locale) async {
    if (_isPumpingSpeech) return;
    _isPumpingSpeech = true;

    try {
      while (_speechQueue.isNotEmpty && mounted && token == _turnToken && !_isMuted) {
        final sentence = _speechQueue.removeAt(0);
        if (mounted && !_isSpeaking) {
          setState(() {
            _isThinking = false;
            _isSpeaking = true;
          });
        }

        if (widget.voiceMode == VoiceMode.geminiHd) {
          // Warm the next sentence in parallel while current sentence plays
          if (_speechQueue.isNotEmpty) {
            unawaited(_prefetchSentenceAudio(_speechQueue.first, locale));
          }
          final wavBytes = await _prefetchSentenceAudio(sentence, locale);
          _ttsPrefetch.remove('$locale|$sentence');
          if (!mounted || token != _turnToken || _isMuted) break;

          if (wavBytes != null) {
            final completer = Completer<void>();
            _activePlayerCompleter = completer;
            unawaited(_audioPlayer.play(BytesSource(wavBytes)));
            await completer.future;
            if (_activePlayerCompleter == completer) {
              _activePlayerCompleter = null;
            }
            continue;
          }
        }

        await _setDeviceTtsLanguageIfNeeded(locale);
        if (!mounted || token != _turnToken || _isMuted) break;
        await _tts.speak(sentence);
      }
    } catch (e) {
      debugPrint('Speech queue error: $e');
    } finally {
      _isPumpingSpeech = false;
      if (mounted && token == _turnToken && _speechQueue.isEmpty && _streamSpeechComplete) {
        setState(() => _isSpeaking = false);
        if (_handsFreeMode && !_isMuted && !_isThinking && !_isTranscribing) {
          _scheduleNextHandsFreeListen(delayMs: 120);
        }
      }
    }
  }

  Future<void> _speakText(
    String text,
    int token, {
    String? languageCode,
    bool isReplay = false,
  }) async {
    if (_isMuted || text.trim().isEmpty || token != _turnToken) return;

    final ttsLocale = languageCode ?? _lastDetectedLanguageCode ?? widget.language.ttsCode;

    if (widget.voiceMode == VoiceMode.instant) {
      await _setDeviceTtsLanguageIfNeeded(ttsLocale);
      if (token != _turnToken) return;
      _streamSpeechComplete = true;
      await _tts.speak(_cleanForDeviceTts(text));
      return;
    }

    // Instant replay of cached Gemini HD voice audio (bytes or finalized live stream URL)
    if (isReplay && _lastSpokenText == text) {
      if (_lastAudioBytes != null) {
        if (mounted) setState(() => _isSpeaking = true);
        unawaited(_audioPlayer.play(BytesSource(_lastAudioBytes!)));
        return;
      }
      if (_lastVoiceStreamUrl != null) {
        if (mounted) setState(() => _isSpeaking = true);
        unawaited(_audioPlayer.play(UrlSource(_lastVoiceStreamUrl!)));
        return;
      }
    }

    _streamSpeechComplete = true;
    _sentenceBuffer = text;
    _enqueueSentences(_drainCompleteSentences(flush: true), token, ttsLocale);
  }

  Future<void> _replayLatest() async {
    if (_isMuted || _latestReply.trim().isEmpty) return;
    await _stopAllAudio();
    await _speakText(_latestReply, _turnToken, isReplay: true);
  }

  Future<void> _sendToBuddy(
    String text, {
    bool spokenMode = false,
    String? detectedLanguageCode,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _isThinking) return;

    _ensureTimerRunning();
    unawaited(_stopAllAudio());
    final token = _turnToken;
    _streamSpeechComplete = false;
    _sentenceBuffer = '';
    _speechQueue.clear();
    _ttsPrefetch.clear();

    final ttsLocale =
        detectedLanguageCode ?? _lastDetectedLanguageCode ?? widget.language.ttsCode;

    setState(() {
      _isThinking = true;
      if (!spokenMode) _recognizedWords = '';
    });

    final replyBuf = StringBuffer();
    String finalLocale = ttsLocale;
    bool flagged = false;
    bool gotAnyDelta = false;

    try {
      await for (final evt in widget.api.streamTutorReply(
        userMessage: trimmed,
        currentTopic: widget.currentTopic,
        extractedNotes: widget.extractedNotes,
        history: widget.chatHistory,
        language: widget.language,
        persona: widget.persona,
        spokenMode: spokenMode,
        sessionId: widget.sessionId,
        detectedLanguageCode: ttsLocale,
      )) {
        if (!mounted || token != _turnToken) return;

        switch (evt.type) {
          case 'delta':
            if (evt.text.isEmpty) break;
            gotAnyDelta = true;
            replyBuf.write(evt.text);
            _sentenceBuffer += evt.text;
            _latestReply = replyBuf.toString().trim();
            _lastSpokenText = _latestReply;
            if (_showTranscript) setState(() {});

            // Queue and speak the very first complete sentence immediately while streaming continues
            final ready = _drainCompleteSentences(flush: false);
            if (ready.isNotEmpty) {
              if (mounted && _isThinking) setState(() => _isThinking = false);
              _enqueueSentences(ready, token, finalLocale);
            }
            break;

          case 'done':
            finalLocale = evt.languageCode;
            flagged = evt.flagged;
            _lastDetectedLanguageCode = finalLocale;
            final completedReply =
                evt.reply.isNotEmpty ? evt.reply : replyBuf.toString().trim();
            _latestReply = completedReply;
            _lastSpokenText = completedReply;
            _streamSpeechComplete = true;

            if (mounted) {
              setState(() => _isThinking = false);
            }

            // Flush any remaining trailing sentence fragments to TTS immediately
            final tail = _drainCompleteSentences(flush: true);
            if (tail.isNotEmpty) {
              _enqueueSentences(tail, token, finalLocale);
            } else if (!_isPumpingSpeech && _speechQueue.isEmpty && _handsFreeMode && !_isMuted) {
              _scheduleNextHandsFreeListen(delayMs: 120);
            }

            // Persist chat history asynchronously in the background (never blocks stream/speech)
            if (!flagged && completedReply.isNotEmpty) {
              final now = DateTime.now().toIso8601String();
              _persistMessagesInBackground([
                ChatMessage(
                  role: 'user',
                  content: trimmed,
                  languageCode: finalLocale,
                  timestampIso: now,
                ),
                ChatMessage(
                  role: 'assistant',
                  content: completedReply,
                  languageCode: finalLocale,
                  timestampIso: now,
                ),
              ]);
            }
            break;

          case 'error':
            throw StudyApiException(evt.error ?? 'Tutor stream failed.');
        }
      }

      if (!gotAnyDelta && mounted && token == _turnToken && _isThinking) {
        setState(() => _isThinking = false);
      }
    } catch (e) {
      if (mounted && token == _turnToken) {
        _streamSpeechComplete = true;
        setState(() {
          _isThinking = false;
          _handsFreeMode = false;
          _latestReply = 'Connection error: $e';
        });
      }
    }
  }

  void _openTopicPicker() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        if (widget.topics.isEmpty) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: Text('Add topics or scan notes in the Syllabus tab first!'),
          );
        }
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            Text(
              'Switch Focus Topic',
              style: Theme.of(ctx).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            ...widget.topics.map(
              (topic) => ListTile(
                leading: Icon(
                  topic.isCompleted
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                ),
                title: Text(topic.displayTitle),
                subtitle: Text(
                  topic.hasExtractedContent
                      ? 'Extracted notes saved (${topic.equations.length} eq, ${topic.diagramDescriptions.length} diagrams)'
                      : topic.subtopics.join(', '),
                ),
                selected: topic.focusContext == widget.currentTopic,
                onTap: () {
                  Navigator.pop(ctx);
                  widget.onSelectTopic(topic.focusContext);
                },
              ),
            ),
          ],
        );
      },
    );
  }

  void _openSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Buddy Voice & Style',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: 16),
                Text(
                  'Voice Output',
                  style: Theme.of(ctx).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                SegmentedButton<VoiceMode>(
                  segments: const [
                    ButtonSegment(
                      value: VoiceMode.geminiHd,
                      icon: Icon(Icons.graphic_eq),
                      label: Text('Gemini HD'),
                    ),
                    ButtonSegment(
                      value: VoiceMode.instant,
                      icon: Icon(Icons.bolt),
                      label: Text('Instant Voice'),
                    ),
                  ],
                  selected: {widget.voiceMode},
                  onSelectionChanged: (s) {
                    widget.onVoiceModeChanged(s.first);
                    setSheetState(() {});
                  },
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: widget.language.id,
                  decoration: const InputDecoration(
                    labelText: 'Language',
                    border: OutlineInputBorder(),
                  ),
                  items: StudyLanguage.all
                      .map(
                        (l) => DropdownMenuItem(
                          value: l.id,
                          child: Text(l.label),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val == null) return;
                    widget.onLanguageChanged(StudyLanguage.fromIdOrLabel(val));
                    setSheetState(() {});
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: widget.persona,
                  decoration: const InputDecoration(
                    labelText: 'Persona',
                    border: OutlineInputBorder(),
                  ),
                  items: _personas
                      .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                      .toList(),
                  onChanged: (val) {
                    if (val == null) return;
                    widget.onPersonaChanged(val);
                    setSheetState(() {});
                  },
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _sendToBuddy(
                      'I am feeling bored and trying to close the app right now.',
                      spokenMode: true,
                    );
                  },
                  icon: const Icon(Icons.exit_to_app, color: Colors.orange),
                  label: const Text('Test "Closing App" Motivation Nudge'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sessionTimer?.cancel();
    _autoListenTimer?.cancel();
    _playerStateSub?.cancel();
    _playerCompleteSub?.cancel();
    unawaited(_recorder.dispose());
    _audioPlayer.dispose();
    _tts.stop();
    _chatController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final activeColor = _isRecording
        ? Colors.redAccent
        : _isSpeaking
            ? cs.primary
            : (_isThinking || _isTranscribing)
                ? cs.tertiary
                : _handsFreeMode
                    ? Colors.teal
                    : cs.primary;

    final statusLabel = _isRecording
        ? 'Listening…'
        : (_isTranscribing || _isThinking)
            ? 'Thinking…'
            : _isSpeaking
                ? 'Speaking…'
                : _handsFreeMode
                    ? (_isMuted ? 'Muted' : 'Listening…')
                    : 'Tap orb to start Live voice';

    final outerOrbSize = _isRecording
        ? 162.0 + (_micLevel * 28.0)
        : _isSpeaking
            ? 176.0
            : 148.0;

    final hasNotes = widget.activeTopicModel?.hasExtractedContent ?? false;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: ActionChip(
                  avatar: Icon(Icons.auto_stories, size: 16, color: cs.primary),
                  label: Text(
                    widget.currentTopic,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: _openTopicPicker,
                ),
              ),
              const SizedBox(width: 8),
              if (_sessionActive)
                Text(
                  _formattedTimer,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: cs.onSurfaceVariant,
                      ),
                ),
              IconButton(
                tooltip: _isMuted ? 'Unmute' : 'Mute',
                onPressed: () {
                  setState(() => _isMuted = !_isMuted);
                  if (_isMuted) {
                    _autoListenTimer?.cancel();
                    unawaited(_recorder.cancel());
                    if (mounted) {
                      setState(() {
                        _isRecording = false;
                        _micLevel = 0.0;
                      });
                    }
                    _stopAllAudio();
                  } else if (_handsFreeMode && !_isThinking && !_isTranscribing) {
                    _scheduleNextHandsFreeListen(delayMs: 180);
                  }
                },
                icon: Icon(_isMuted ? Icons.volume_off : Icons.volume_up),
              ),
              IconButton(
                tooltip: 'Gemini API Key',
                onPressed: () => _openApiKeyDialog(),
                icon: const Icon(Icons.vpn_key_outlined),
              ),
              IconButton(
                tooltip: 'Buddy Settings',
                onPressed: _openSettingsSheet,
                icon: const Icon(Icons.tune),
              ),
            ],
          ),
        ),
        // Compact Language Selector Row
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${widget.persona} • ${widget.voiceMode == VoiceMode.geminiHd ? 'Gemini HD' : 'Instant Voice'}'
                  '${hasNotes ? ' • Notes loaded' : ''}',
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
              ),
              const SizedBox(width: 8),
              DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: widget.language.id,
                  isDense: true,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: cs.primary,
                        fontWeight: FontWeight.w600,
                      ),
                  items: StudyLanguage.all
                      .map(
                        (lang) => DropdownMenuItem<String>(
                          value: lang.id,
                          child: Text(lang.label),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val == null) return;
                    widget.onLanguageChanged(StudyLanguage.fromIdOrLabel(val));
                  },
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  GestureDetector(
                    onTap: (_isThinking || _isTranscribing)
                        ? null
                        : _toggleRecording,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      width: outerOrbSize,
                      height: outerOrbSize,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            activeColor.withValues(alpha: 0.28),
                            activeColor.withValues(alpha: 0.06),
                          ],
                        ),
                        border: Border.all(
                          color: activeColor.withValues(alpha: 0.75),
                          width: _isSpeaking || _isRecording ? 3.5 : 2,
                        ),
                      ),
                      child: Center(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          width: 96,
                          height: 96,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: activeColor,
                            boxShadow: [
                              BoxShadow(
                                color: activeColor.withValues(alpha: 0.35),
                                blurRadius:
                                    _isSpeaking || _isRecording ? 28 : 12,
                              ),
                            ],
                          ),
                          child: (_isThinking || _isTranscribing)
                              ? const Padding(
                                  padding: EdgeInsets.all(28),
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                    strokeWidth: 3,
                                  ),
                                )
                              : Icon(
                                  _isRecording
                                      ? (_handsFreeMode ? Icons.hearing : Icons.stop)
                                      : _isSpeaking
                                          ? Icons.graphic_eq
                                          : Icons.mic_none,
                                  size: 44,
                                  color: Colors.white,
                                ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    statusLabel,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: activeColor,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  if (_handsFreeMode || _isRecording || _isSpeaking) ...[
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: () => unawaited(_stopHandsFreeMode()),
                      icon: const Icon(Icons.stop_circle_outlined, size: 18),
                      label: const Text('Stop Live voice'),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () {
                          setState(() => _showTranscript = !_showTranscript);
                        },
                        icon: Icon(
                          _showTranscript
                              ? Icons.visibility_off_outlined
                              : Icons.subtitles_outlined,
                          size: 18,
                        ),
                        label: Text(
                          _showTranscript ? 'Hide transcript' : 'Transcript',
                        ),
                      ),
                      if (_sessionActive && !_isThinking && !_isTranscribing)
                        TextButton.icon(
                          onPressed: _replayLatest,
                          icon: const Icon(Icons.replay, size: 18),
                          label: const Text('Replay'),
                        ),
                    ],
                  ),
                  if (_showTranscript) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Column(
                        children: [
                          if (_recognizedWords.isNotEmpty) ...[
                            Text(
                              'You: "$_recognizedWords"',
                              textAlign: TextAlign.center,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: cs.onSurfaceVariant),
                            ),
                            const SizedBox(height: 8),
                          ],
                          Text(
                            _latestReply.isEmpty ? '…' : _latestReply,
                            textAlign: TextAlign.center,
                            style: Theme.of(context)
                                .textTheme
                                .bodyLarge
                                ?.copyWith(height: 1.45),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      if (!_sessionActive && !_isRecording)
                        FilledButton.icon(
                          onPressed: () =>
                              startSessionWithTopic(widget.currentTopic),
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('Start Session'),
                        ),
                      ActionChip(
                        label: const Text('Quiz me'),
                        onPressed: (_isThinking || _isTranscribing)
                            ? null
                            : () => _sendToBuddy(
                                  'Ask me 1 quick active-recall question on ${widget.currentTopic}.',
                                  spokenMode: true,
                                ),
                      ),
                      ActionChip(
                        label: const Text('Explain simply'),
                        onPressed: (_isThinking || _isTranscribing)
                            ? null
                            : () => _sendToBuddy(
                                  'Explain ${widget.currentTopic} in 2–3 simple lines with one example and key formula.',
                                  spokenMode: true,
                                ),
                      ),
                      ActionChip(
                        label: const Text('Keep me going'),
                        onPressed: (_isThinking || _isTranscribing)
                            ? null
                            : () => _sendToBuddy(
                                  'I am losing focus. Motivate me for the next 5 minutes.',
                                  spokenMode: true,
                                ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _chatController,
                  enabled: !_isThinking && !_isTranscribing,
                  textInputAction: TextInputAction.send,
                  decoration: InputDecoration(
                    hintText: 'Or type quietly…',
                    isDense: true,
                    filled: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onSubmitted: (val) {
                    if (_isThinking || _isTranscribing || val.trim().isEmpty) {
                      return;
                    }
                    _sendToBuddy(val, spokenMode: false);
                    _chatController.clear();
                  },
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: (_isThinking || _isTranscribing)
                    ? null
                    : () {
                        final text = _chatController.text;
                        if (text.trim().isEmpty) return;
                        _sendToBuddy(text, spokenMode: false);
                        _chatController.clear();
                      },
                icon: const Icon(Icons.send),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// TAB 2: HOMEWORK / SYLLABUS SCANNER (GEMINI 3.5 FLASH LITE) & TOPIC TRACKER
// ============================================================================
class SyllabusTab extends StatefulWidget {
  final GeminiStudyService geminiScanner;
  final String sessionId;
  final List<StudyTopic> topics;
  final ValueChanged<List<StudyTopic>> onTopicsAdded;
  final ValueChanged<String> onToggleTopic;
  final ValueChanged<String> onDeleteTopic;
  final ValueChanged<StudyTopic> onFocusTopic;
  final ValueChanged<List<DayPlan>> onScheduleGenerated;

  const SyllabusTab({
    super.key,
    required this.geminiScanner,
    required this.sessionId,
    required this.topics,
    required this.onTopicsAdded,
    required this.onToggleTopic,
    required this.onDeleteTopic,
    required this.onFocusTopic,
    required this.onScheduleGenerated,
  });

  @override
  State<SyllabusTab> createState() => _SyllabusTabState();
}

class _SyllabusTabState extends State<SyllabusTab> {
  final TextEditingController _manualController = TextEditingController();
  final TextEditingController _hoursController = TextEditingController(text: '2');
  final TextEditingController _daysController = TextEditingController(text: '7');
  bool _isScanning = false;

  Future<void> _pickAndScanFile() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png', 'webp'],
    );
    if (result.isEmpty) return;

    final picked = result.first;
    final bytes = await picked.readAsBytes();

    if (bytes.length > 15 * 1024 * 1024) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('File is too large (max 15 MB). Try a smaller PDF or photo.'),
          ),
        );
      }
      return;
    }

    final ext = (picked.extension ?? 'jpg').toLowerCase();
    final mimeType = switch (ext) {
      'pdf' => 'application/pdf',
      'png' => 'image/png',
      'webp' => 'image/webp',
      _ => 'image/jpeg',
    };

    setState(() => _isScanning = true);
    try {
      final extracted = await widget.geminiScanner.extractSyllabusFromFile(
        bytes,
        mimeType,
        filename: picked.name,
        sessionId: widget.sessionId,
      );
      widget.onTopicsAdded(extracted);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Saved ${extracted.length} chapters & notes from ${picked.name}!',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Scan error: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isScanning = false);
    }
  }

  void _generateTimetable() {
    final rawHours = double.tryParse(_hoursController.text) ?? 2.0;
    final hoursPerDay = rawHours <= 0 ? 1.0 : rawHours.clamp(0.5, 16.0);
    final totalDays = (int.tryParse(_daysController.text) ?? 7).clamp(1, 365);

    final pending = widget.topics.where((t) => !t.isCompleted).toList();
    if (pending.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least one incomplete topic first!')),
      );
      return;
    }

    final schedule = <DayPlan>[];
    final perDay = (pending.length / totalDays).ceil().clamp(1, pending.length);
    var idx = 0;

    for (var day = 1; day <= totalDays; day++) {
      if (idx < pending.length) {
        final end = (idx + perDay).clamp(0, pending.length);
        final slice = pending.sublist(idx, end);
        schedule.add(
          DayPlan(
            dayNumber: day,
            hours: hoursPerDay,
            label:
                'Day $day • ${hoursPerDay.toStringAsFixed(hoursPerDay % 1 == 0 ? 0 : 1)} hrs',
            topicTitles: slice.map((t) => t.focusContext).toList(),
          ),
        );
        idx = end;
      } else {
        schedule.add(
          DayPlan(
            dayNumber: day,
            hours: hoursPerDay,
            label: 'Day $day • Revision',
            topicTitles: const ['Active recall & mock test with Buddy'],
            isRevision: true,
          ),
        );
      }
    }

    widget.onScheduleGenerated(schedule);
  }

  @override
  void dispose() {
    _manualController.dispose();
    _hoursController.dispose();
    _daysController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final doneCount = widget.topics.where((t) => t.isCompleted).length;
    final progress =
        widget.topics.isEmpty ? 0.0 : doneCount / widget.topics.length;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Syllabus', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: progress, minHeight: 8),
        const SizedBox(height: 6),
        Text(
          '$doneCount of ${widget.topics.length} chapters completed',
          style: Theme.of(context).textTheme.labelMedium,
        ),
        const SizedBox(height: 16),
        FilledButton.tonalIcon(
          onPressed: _isScanning ? null : _pickAndScanFile,
          icon: _isScanning
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.upload_file),
          label: Text(
            _isScanning
                ? 'Extracting notes, equations & diagrams…'
                : 'Scan Homework or Syllabus (Photo or PDF)',
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _manualController,
                decoration: const InputDecoration(
                  labelText: 'Add a topic manually',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () {
                final text = _manualController.text.trim();
                if (text.isEmpty) return;
                widget.onTopicsAdded([
                  StudyTopic(
                    id: 'manual_${DateTime.now().microsecondsSinceEpoch}',
                    subject: '',
                    chapter: text,
                  ),
                ]);
                _manualController.clear();
              },
              child: const Text('Add'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        ...widget.topics.map(
          (t) => Card(
            child: ListTile(
              leading: Checkbox(
                value: t.isCompleted,
                onChanged: (_) => widget.onToggleTopic(t.id),
              ),
              title: Text(
                t.displayTitle,
                style: TextStyle(
                  decoration: t.isCompleted ? TextDecoration.lineThrough : null,
                ),
              ),
              subtitle: t.hasExtractedContent
                  ? Text(
                      'Notes saved • ${t.equations.length} equations • ${t.diagramDescriptions.length} diagrams',
                    )
                  : (t.subtopics.isNotEmpty
                      ? Text(t.subtopics.join(', '))
                      : null),
              onTap: () => widget.onFocusTopic(t),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Study with Buddy',
                    icon: const Icon(Icons.graphic_eq),
                    onPressed: () => widget.onFocusTopic(t),
                  ),
                  IconButton(
                    tooltip: 'Delete',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => widget.onDeleteTopic(t.id),
                  ),
                ],
              ),
            ),
          ),
        ),
        const Divider(height: 32),
        Text(
          'Generate Study Plan',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _hoursController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Hours / Day',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _daysController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Days Left',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _generateTimetable,
          icon: const Icon(Icons.auto_awesome),
          label: const Text('Create Smart Plan'),
        ),
      ],
    );
  }
}

// ============================================================================
// TAB 3: SMART STUDY PLAN
// ============================================================================
class TimetableTab extends StatelessWidget {
  final List<DayPlan> timetable;
  final ValueChanged<DayPlan> onStartDay;
  final VoidCallback onGoToSyllabus;

  const TimetableTab({
    super.key,
    required this.timetable,
    required this.onStartDay,
    required this.onGoToSyllabus,
  });

  @override
  Widget build(BuildContext context) {
    if (timetable.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.calendar_month_outlined, size: 48),
              const SizedBox(height: 12),
              const Text(
                'No study plan yet. Create one from your Syllabus tab.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: onGoToSyllabus,
                child: const Text('Go to Syllabus'),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: timetable.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              'Study Plan',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          );
        }
        final day = timetable[index - 1];
        return Card(
          child: ListTile(
            leading: CircleAvatar(
              child: day.isRevision
                  ? const Icon(Icons.psychology, size: 20)
                  : Text('${day.dayNumber}'),
            ),
            title: Text(day.label),
            subtitle: Text(day.summary),
            trailing: FilledButton.tonalIcon(
              onPressed: () => onStartDay(day),
              icon: const Icon(Icons.play_arrow, size: 18),
              label: const Text('Start'),
            ),
          ),
        );
      },
    );
  }
}
