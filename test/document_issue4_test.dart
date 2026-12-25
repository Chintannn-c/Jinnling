import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jinnling/models/app_file.dart';
import 'package:jinnling/models/message.dart';
import 'package:jinnling/providers/chat_provider.dart';
import 'package:jinnling/services/mock_stream_service.dart';
import 'package:jinnling/services/stream_service.dart';

class _StubHttpClient extends http.BaseClient {
  final int statusCode;
  final String body;
  _StubHttpClient(this.statusCode, this.body);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      statusCode,
    );
  }
}

void main() {
  test('AppFile.fromJson parses real status, quarantine_reason, and warnings', () {
    final scanning = AppFile.fromJson({
      'file_id': 'f1',
      'file_name': 'a.pdf',
      'language': 'pdf',
      'size': 123,
      'status': 'scanning',
    });
    expect(scanning.status, FileUploadStatus.scanning);
    expect(scanning.progress, lessThan(1.0));

    final quarantined = AppFile.fromJson({
      'file_id': 'f2',
      'file_name': 'bad.txt',
      'language': 'text',
      'size': 50,
      'status': 'quarantined',
      'quarantine_reason': 'EICAR signature detected',
      'warnings': ['note'],
    });
    expect(quarantined.status, FileUploadStatus.quarantined);
    expect(quarantined.errorMessage, 'EICAR signature detected');
    expect(quarantined.warnings, ['note']);
  });

  test('Message keeps all fileIds', () {
    final msg = Message.userMessage(
      content: 'hi',
      type: 'generate',
      language: 'python',
      fileIds: ['f1', 'f2', 'f3'],
    );
    expect(msg.fileId, 'f1');
    expect(msg.fileIds, ['f1', 'f2', 'f3']);
    final roundTrip = Message.fromJson(msg.toJson());
    expect(roundTrip.fileIds, ['f1', 'f2', 'f3']);
  });

  test('StreamService surfaces backend JSON detail on 409', () async {
    final service = StreamService(
      baseUrl: 'http://localhost:8000',
      clientFactory: () => _StubHttpClient(
        409,
        jsonEncode({'detail': "Document 'a.pdf' is still scanning."}),
      ),
    );
    final chunks = await service
        .streamResponse(userId: 'u1', type: 'generate', language: 'python', prompt: 'hi')
        .toList();
    expect(chunks.last.error, "Document 'a.pdf' is still scanning.");
  });

  test('ChatProvider blocks send on unready attachments and restores files on failure', () async {
    final cp = ChatProvider(
      streamService: MockStreamService(
        chunkDelay: Duration.zero,
        failWithError: 'Upload check failed',
      ),
    );
    cp.selectedFiles.add(
      AppFile(
        fileId: 'temp_1',
        fileName: 'doc.pdf',
        language: 'pdf',
        size: 100,
        status: FileUploadStatus.scanning,
      ),
    );
    await cp.sendMessage(prompt: 'read this');
    expect(cp.messages, isEmpty);
    expect(cp.selectedFiles.length, 1);

    // Once ready, a failed stream restores the attachment.
    cp.selectedFiles[0] = cp.selectedFiles[0].copyWith(
      fileId: 'f1',
      status: FileUploadStatus.ready,
    );
    await cp.sendMessage(prompt: 'read this');
    await Future.delayed(const Duration(milliseconds: 120));
    expect(cp.selectedFiles.map((f) => f.fileId).toList(), ['f1']);
  });
}
