import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/sync/s3_sync_client.dart';

void main() {
  test('S3 insecure connection reads a streamed body completely', () async {
    // Sent in paced chunks, so the body is still in flight once the client
    // has the response headers: a client closed at that point loses the rest.
    final chunks = List.generate(
      40,
      (index) => jsonEncode({'row': index, 'pad': 'x' * 2048}),
    );
    final payload = chunks.join();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final response = request.response
        ..headers.contentType = ContentType.json
        ..headers.set('etag', '"revision-1"');
      for (final chunk in chunks) {
        response.add(utf8.encode(chunk));
        await response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await response.close();
    });

    final client = S3SyncClient(
      client: MockClient((_) async => http.Response('unused', 500)),
    );
    final stored = await client.getVault(
      SyncConnection(
        type: SyncProviderType.s3,
        endpoint: 'http://${server.address.address}:${server.port}',
        accessKeyId: 'access-key',
        secret: 'secret-key',
        region: 'us-east-1',
        bucket: 'vault',
        allowInsecure: true,
      ),
    );

    expect(stored?.body, payload);
    expect(stored?.revision, '"revision-1"');
  });
}
