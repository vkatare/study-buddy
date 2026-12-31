import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:record/record.dart';

/// Captures 16kHz mono 16-bit PCM microphone audio (using Web Audio API via
/// `record` on Chrome Web, and native capture on Android/Windows) and wraps it
/// into a valid WAV clip (max 28 seconds per utterance).
///
/// Supports both manual push-to-talk AND always-on Hands-Free Voice Activity
/// Detection (VAD): waits for speech, then auto-stops after ~0.55s of silence.
/// Contains NO API keys — audio bytes are forwarded to your backend.
class VoiceCaptureService {
  static const int _sampleRate = 16000;
  static const int _bytesPerSample = 2; // 16-bit mono PCM
  static const int _maxPreRollBytes = (_sampleRate * _bytesPerSample * 350) ~/ 1000; // ~350ms
  static const double _calibrationWindowMs = 280.0;

  final AudioRecorder _recorder = AudioRecorder();
  StreamSubscription<Uint8List>? _micSub;
  final BytesBuilder _pcmBuffer = BytesBuilder(copy: false);
  final ListQueue<Uint8List> _preRollChunks = ListQueue<Uint8List>();
  int _preRollBytes = 0;

  Timer? _maxDurationTimer;
  bool _isRecording = false;
  bool _vadEnabled = false;
  bool _vadTriggered = false;
  bool _hasDetectedSpeech = false;
  double _elapsedMs = 0;
  double _silenceAccumMs = 0;
  double _noiseFloorSum = 0;
  int _noiseFloorSamples = 0;
  double _calibratedFloor = 0.004;
  int _speechHoldChunks = 0;

  bool get isRecording => _isRecording;
  bool get hasDetectedSpeech => _hasDetectedSpeech;

  Future<bool> startRecording({
    bool enableVad = false,
    Duration silenceDuration = const Duration(milliseconds: 550),
    double minSpeechRms = 0.016,
    void Function()? onAutoStop,
    void Function(bool hasSpeech)? onVadSilence,
    void Function(double level)? onLevelChanged,
  }) async {
    if (_isRecording) return true;
    final hasPerm = await _recorder.hasPermission();
    if (!hasPerm) return false;

    _resetState(enableVad: enableVad);

    final stream = await _recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: _sampleRate,
        numChannels: 1,
        echoCancel: true,
        noiseSuppress: true,
        autoGain: true,
      ),
    );

    _isRecording = true;
    _micSub = stream.listen(
      (Uint8List chunk) {
        if (!_isRecording || chunk.isEmpty) return;

        final rms = _computeRms(chunk);
        final chunkSamples = chunk.length ~/ _bytesPerSample;
        final chunkMs = (chunkSamples * 1000.0) / _sampleRate;
        _elapsedMs += chunkMs;

        // Normalized 0..1 visual meter for the orb
        final level = ((rms - _calibratedFloor) / 0.14).clamp(0.0, 1.0);
        onLevelChanged?.call(level);

        if (!_vadEnabled) {
          _pcmBuffer.add(chunk);
          return;
        }

        // Brief ambient noise calibration so laptop fans / room hum don't trigger VAD
        if (_elapsedMs <= _calibrationWindowMs) {
          _noiseFloorSum += rms;
          _noiseFloorSamples++;
          _calibratedFloor =
              (_noiseFloorSum / _noiseFloorSamples).clamp(0.002, 0.025);
          _pushPreRoll(chunk);
          return;
        }

        final speechThreshold = math.max(minSpeechRms, _calibratedFloor * 2.6);
        final isVoiceFrame = rms >= speechThreshold;

        if (!_hasDetectedSpeech) {
          _pushPreRoll(chunk);
          if (isVoiceFrame) {
            _speechHoldChunks++;
            // Require ~2 voice frames (or strong spike) to avoid single-click triggers
            if (_speechHoldChunks >= 2 || rms >= speechThreshold * 1.8) {
              _hasDetectedSpeech = true;
              _silenceAccumMs = 0;
              _flushPreRollToBuffer();
            }
          } else {
            _speechHoldChunks = 0;
          }
          return;
        }

        // Once speech has started, record every chunk cleanly
        _pcmBuffer.add(chunk);

        if (isVoiceFrame) {
          _silenceAccumMs = 0;
        } else {
          _silenceAccumMs += chunkMs;
          if (!_vadTriggered &&
              _silenceAccumMs >= silenceDuration.inMilliseconds) {
            _vadTriggered = true;
            onVadSilence?.call(true);
          }
        }
      },
      onError: (_) {},
    );

    _maxDurationTimer?.cancel();
    _maxDurationTimer = Timer(const Duration(seconds: 28), () {
      if (_isRecording && !_vadTriggered) {
        _vadTriggered = true;
        if (_vadEnabled) {
          onVadSilence?.call(_hasDetectedSpeech);
        } else {
          onAutoStop?.call();
        }
      }
    });

    return true;
  }

  void _resetState({required bool enableVad}) {
    _pcmBuffer.clear();
    _preRollChunks.clear();
    _preRollBytes = 0;
    _vadEnabled = enableVad;
    _vadTriggered = false;
    _hasDetectedSpeech = false;
    _elapsedMs = 0;
    _silenceAccumMs = 0;
    _noiseFloorSum = 0;
    _noiseFloorSamples = 0;
    _calibratedFloor = 0.004;
    _speechHoldChunks = 0;
  }

  void _pushPreRoll(Uint8List chunk) {
    _preRollChunks.addLast(chunk);
    _preRollBytes += chunk.length;
    while (_preRollBytes > _maxPreRollBytes && _preRollChunks.isNotEmpty) {
      final removed = _preRollChunks.removeFirst();
      _preRollBytes -= removed.length;
    }
  }

  void _flushPreRollToBuffer() {
    while (_preRollChunks.isNotEmpty) {
      _pcmBuffer.add(_preRollChunks.removeFirst());
    }
    _preRollBytes = 0;
  }

  double _computeRms(Uint8List bytes) {
    final safeLen = bytes.length & ~1;
    if (safeLen == 0) return 0;
    final view = ByteData.sublistView(bytes, 0, safeLen);
    double sumSq = 0;
    final sampleCount = safeLen ~/ 2;
    for (int i = 0; i < safeLen; i += 2) {
      final sample = view.getInt16(i, Endian.little) / 32768.0;
      sumSq += sample * sample;
    }
    return math.sqrt(sumSq / sampleCount);
  }

  Future<Uint8List?> stopAndBuildWav() async {
    _maxDurationTimer?.cancel();
    _maxDurationTimer = null;
    if (!_isRecording) return null;
    _isRecording = false;

    await _micSub?.cancel();
    _micSub = null;
    await _recorder.stop();

    final pcmBytes = _pcmBuffer.takeBytes();
    _preRollChunks.clear();
    _preRollBytes = 0;
    if (pcmBytes.isEmpty) return null;
    return _wrapPcmInWav(pcmBytes, sampleRate: _sampleRate);
  }

  Future<void> cancel() async {
    _maxDurationTimer?.cancel();
    _maxDurationTimer = null;
    _isRecording = false;
    _vadEnabled = false;
    _vadTriggered = false;
    await _micSub?.cancel();
    _micSub = null;
    _pcmBuffer.clear();
    _preRollChunks.clear();
    _preRollBytes = 0;
    try {
      await _recorder.stop();
    } catch (_) {}
  }

  Uint8List _wrapPcmInWav(Uint8List pcmBytes, {int sampleRate = _sampleRate}) {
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

  Future<void> dispose() async {
    await cancel();
    await _recorder.dispose();
  }
}
