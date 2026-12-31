import 'dart:typed_data';
import 'models.dart';
import 'study_api_service.dart';

/// Compatibility wrapper forwarding homework scans to the Gemini backend.
class GeminiStudyService {
  final StudyApiService api = StudyApiService();

  Future<List<StudyTopic>> extractSyllabusFromFile(
    Uint8List fileBytes,
    String mimeType, {
    String filename = 'syllabus',
    String sessionId = 'default',
  }) {
    return api.scanHomeworkOrSyllabus(
      fileBytes: fileBytes,
      mimeType: mimeType,
      filename: filename,
      sessionId: sessionId,
    );
  }

  void close() => api.close();
}
