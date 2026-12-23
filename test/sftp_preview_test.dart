import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/infrastructure/ssh/sftp_file_preview.dart';
import 'package:netcatty_mobile/infrastructure/ssh/sftp_service.dart';
import 'package:netcatty_mobile/presentation/widgets/sftp_image_preview.dart';
import 'package:netcatty_mobile/presentation/widgets/sftp_log_viewer.dart';
import 'package:netcatty_mobile/presentation/widgets/sftp_pdf_preview.dart';

void main() {
  group('sftp_file_preview helpers', () {
    test('classifies image, pdf, log, large text, and large binary files', () {
      expect(
        classifySftpFile(
          const RemoteEntry(
            name: 'shot.PNG',
            path: '/shot.PNG',
            isDirectory: false,
            size: 1200,
          ),
        ),
        SftpPreviewKind.image,
      );
      expect(
        classifySftpFile(
          const RemoteEntry(
            name: 'report.pdf',
            path: '/report.pdf',
            isDirectory: false,
            size: 5000,
          ),
        ),
        SftpPreviewKind.pdf,
      );
      expect(
        classifySftpFile(
          const RemoteEntry(
            name: 'nginx.log',
            path: '/var/log/nginx.log',
            isDirectory: false,
            size: 50,
          ),
        ),
        SftpPreviewKind.log,
      );
      expect(
        classifySftpFile(
          const RemoteEntry(
            name: 'huge.txt',
            path: '/tmp/huge.txt',
            isDirectory: false,
            size: largeTextLogThresholdBytes + 1,
          ),
        ),
        SftpPreviewKind.log,
      );
      expect(
        classifySftpFile(
          const RemoteEntry(
            name: 'backup.tar.gz',
            path: '/tmp/backup.tar.gz',
            isDirectory: false,
            size: largeTextLogThresholdBytes + 100,
          ),
        ),
        SftpPreviewKind.shareOnly,
      );
      expect(
        classifySftpFile(
          const RemoteEntry(
            name: 'config.yaml',
            path: '/etc/config.yaml',
            isDirectory: false,
            size: 1024,
          ),
        ),
        SftpPreviewKind.text,
      );
    });

    test('buildLogTailCommand safely POSIX-quotes path and toggles -f', () {
      expect(
        buildLogTailCommand("/var/log/my 'app'.log", lines: 200, follow: false),
        "tail -n 200 -- '/var/log/my '\\''app'\\''.log'",
      );
      expect(
        buildLogTailCommand('/var/log/app.log', lines: 500, follow: true),
        "tail -n 500 -f -- '/var/log/app.log'",
      );
    });
  });

  group('SftpLogViewer', () {
    testWidgets(
        'streams tail lines, filters keyword, toggles follow, and caps buffer',
        (tester) async {
      final commands = <String>[];
      late StreamController<Uint8List> currentStdout;

      await tester.pumpWidget(
        MaterialApp(
          home: SftpLogViewer(
            service: LocalFileTransferService.forDirectory('/var/log'),
            entry: const RemoteEntry(
              name: 'app.log',
              path: '/var/log/app.log',
              isDirectory: false,
              size: 100000,
            ),
            tailRunner: (cmd) async {
              commands.add(cmd);
              currentStdout = StreamController<Uint8List>();
              return _FakeTailProcess(currentStdout.stream);
            },
          ),
        ),
      );
      await tester.pump();
      expect(commands.single, "tail -n 500 -- '/var/log/app.log'");

      // Stream > maxLogViewerLines to verify bounded ring behavior + filter.
      final hugeBatch = List<String>.generate(
        maxLogViewerLines + 50,
        (i) => i == maxLogViewerLines + 49
            ? 'ERROR: disk full at sector 99'
            : 'INFO heartbeat #$i',
      ).join('\n');
      currentStdout.add(Uint8List.fromList(utf8.encode('$hugeBatch\n')));
      await currentStdout.close();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('$maxLogViewerLines 行'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('sftp-log-filter')),
        'ERROR',
      );
      await tester.pump();
      expect(find.text('1 / $maxLogViewerLines 行'), findsOneWidget);
      expect(find.textContaining('ERROR: disk full'), findsOneWidget);

      // Toggle follow mode -> restarts with `tail -n 500 -f`.
      await tester.tap(find.byKey(const ValueKey('sftp-log-follow-toggle')));
      await tester.pump();
      expect(commands.last, "tail -n 500 -f -- '/var/log/app.log'");
      await currentStdout.close();
    });
  });

  group('SftpImagePreview & SftpPdfPreview', () {
    testWidgets('renders local image inside InteractiveViewer', (tester) async {
      final dir = Directory.systemTemp.createTempSync('netcatty_img_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final imgFile = File('${dir.path}/sample.png')
        ..writeAsBytesSync([0, 1, 2, 3]);

      await tester.pumpWidget(
        MaterialApp(
          home: SftpImagePreview(
            service: LocalFileTransferService.forDirectory(dir.path),
            entry: RemoteEntry(
              name: 'sample.png',
              path: imgFile.path,
              isDirectory: false,
              size: 4,
            ),
            imageBuilder: (_, file) => Text('IMG:${file.path}'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('sftp-image-interactive-viewer')),
        findsOneWidget,
      );
      expect(find.text('IMG:${imgFile.path}'), findsOneWidget);
    });

    testWidgets('renders multi-page PDF via client and handles fallback',
        (tester) async {
      final dir = Directory.systemTemp.createTempSync('netcatty_pdf_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final pdfFile = File('${dir.path}/doc.pdf')
        ..writeAsBytesSync([0x25, 0x50, 0x44, 0x46]);

      // 1x1 transparent PNG bytes.
      final png1x1 = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
      );
      final fakeClient = _FakePdfClient(pageCount: 2, pagePng: png1x1);

      await tester.pumpWidget(
        MaterialApp(
          home: SftpPdfPreview(
            service: LocalFileTransferService.forDirectory(dir.path),
            entry: RemoteEntry(
              name: 'doc.pdf',
              path: pdfFile.path,
              isDirectory: false,
              size: 4,
            ),
            client: fakeClient,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('1 / 2'), findsNWidgets(2));

      await tester.tap(find.byTooltip('下一页'));
      await tester.pump();
      await tester.pump();
      expect(find.text('2 / 2'), findsNWidgets(2));

      // Verify MissingPluginException falls back gracefully without crashing.
      await tester.pumpWidget(
        MaterialApp(
          home: SftpPdfPreview(
            key: const ValueKey('pdf-fallback'),
            service: LocalFileTransferService.forDirectory(dir.path),
            entry: RemoteEntry(
              name: 'doc.pdf',
              path: pdfFile.path,
              isDirectory: false,
              size: 4,
            ),
            client: _MissingPdfClient(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.byKey(const ValueKey('sftp-pdf-system-open')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'SftpLogViewer streams from local SAF-like service and polls updates',
        (tester) async {
      final safService = _FakeSafLocalService(
        files: {
          '/logs/app.log': Uint8List.fromList(utf8.encode('line1\nline2\n')),
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SftpLogViewer(
            service: safService,
            entry: const RemoteEntry(
              name: 'app.log',
              path: '/logs/app.log',
              isDirectory: false,
              size: 12,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('line1'), findsOneWidget);
      expect(find.text('line2'), findsOneWidget);
      expect(find.textContaining('不支持流式日志查看'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('sftp-log-follow-toggle')));
      await tester.pump();
      await tester.pump();
      safService.files['/logs/app.log'] =
          Uint8List.fromList(utf8.encode('line1\nline2\nline3\n'));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('line3'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'SAF-like preview copies into temp dir with isTemporary=true and deletes on dispose',
        (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('netcatty_saf_prev');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      const pathProviderChannel =
          MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (call) async {
        if (call.method == 'getTemporaryDirectory') return tempDir.path;
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProviderChannel, null);
      });

      final safService = _FakeSafLocalService(
        files: {
          '/img/pic.png': Uint8List.fromList([1, 2, 3, 4]),
        },
      );
      final entry = const RemoteEntry(
        name: 'pic.png',
        path: '/img/pic.png',
        isDirectory: false,
        size: 4,
      );

      final direct = await tester.runAsync(
        () => materializePreviewFileWithOwnership(
          safService,
          entry,
        ),
      );
      expect(direct, isNotNull);
      expect(direct!.isTemporary, isTrue);
      expect(direct.file.existsSync(), isTrue);
      direct.file.deleteSync();

      File? previewFile;
      await tester.pumpWidget(
        MaterialApp(
          home: SftpImagePreview(
            service: safService,
            entry: entry,
            imageBuilder: (_, file) {
              previewFile = file;
              return Text('IMG:${file.path}');
            },
          ),
        ),
      );
      for (var i = 0; i < 40 && previewFile == null; i++) {
        await tester.runAsync(() => Future<void>.delayed(
              const Duration(milliseconds: 25),
            ));
        await tester.pump();
      }
      expect(previewFile, isNotNull);
      expect(previewFile!.existsSync(), isTrue);

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => Future<void>.delayed(
            const Duration(milliseconds: 50),
          ));
      expect(previewFile!.existsSync(), isFalse);
    });
  });

  group('writeSftpStreamWithLimitedConcurrency', () {
    test('uploads all chunks and reports progress', () async {
      final writes = <(int, int)>[];
      final progress = <int>[];
      final data =
          Uint8List.fromList(List<int>.generate(40000, (i) => i % 251));
      await writeSftpStreamWithLimitedConcurrency(
        (chunk, offset) async {
          writes.add((offset, chunk.length));
        },
        Stream.value(data),
        startOffset: 100,
        onProgress: progress.add,
      );
      final totalWritten = writes.fold<int>(0, (sum, w) => sum + w.$2);
      expect(totalWritten, 40000);
      expect(writes.first.$1, 100);
      expect(progress.last, 40000);
    });

    test('propagates cancellation promptly without hanging', () async {
      final token = TransferCancellationToken();
      final controller = StreamController<Uint8List>();
      var calls = 0;
      final future = writeSftpStreamWithLimitedConcurrency(
        (chunk, offset) async {
          calls++;
          if (calls == 1) token.cancel();
        },
        cancelOnDemand(controller.stream, token),
        maxPendingWrites: 4,
      );
      controller.add(Uint8List(1024));
      controller.add(Uint8List(1024));
      await expectLater(
        future.timeout(const Duration(seconds: 2)),
        throwsA(isA<TransferCancelledException>()),
      );
      await controller.close();
    });

    test('propagates remote write error without hanging or unhandled errors',
        () async {
      final stream = Stream<Uint8List>.fromIterable([
        Uint8List(1024),
        Uint8List(1024),
        Uint8List(1024),
      ]);
      var calls = 0;
      final future = writeSftpStreamWithLimitedConcurrency(
        (chunk, offset) async {
          calls++;
          if (calls == 1) throw StateError('disk full');
          if (calls == 2) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            throw StateError('secondary write error');
          }
        },
        stream,
        maxPendingWrites: 3,
      );
      await expectLater(
        future.timeout(const Duration(seconds: 2)),
        throwsA(isA<StateError>()),
      );
    });
  });
}

class _FakeSafLocalService extends FileTransferService {
  _FakeSafLocalService({required this.files});

  final Map<String, Uint8List> files;

  @override
  String get id => 'saf-test';
  @override
  String get displayName => 'SAF';
  @override
  String get rootPath => '/';
  @override
  bool get isLocal => true;
  @override
  String displayPath(String path) => path;
  @override
  String joinPath(String path, String name) => '$path/$name';
  @override
  String parentPath(String path) => '/';
  @override
  Future<List<RemoteEntry>> list(String path) async => const [];
  @override
  Stream<Uint8List> readStream(
    String path, {
    int startOffset = 0,
    TransferProgressCallback? onProgress,
  }) async* {
    final data = files[path] ?? Uint8List(0);
    if (startOffset >= data.length) return;
    final slice = Uint8List.sublistView(data, startOffset);
    onProgress?.call(slice.length);
    yield slice;
  }

  @override
  Future<void> writeStream(
    String path,
    Stream<Uint8List> stream, {
    int startOffset = 0,
    bool truncate = true,
    TransferProgressCallback? onProgress,
  }) async {}

  @override
  Future<int?> fileSize(String path) async => files[path]?.length;
  @override
  Future<void> mkdir(String path) async {}
  @override
  Future<void> ensureDirectory(String path) async {}
  @override
  Future<void> rename(String from, String to) async {}
  @override
  Future<void> delete(RemoteEntry entry) async {}
}

class _FakeTailProcess implements LogTailProcess {
  _FakeTailProcess(this.stdout);

  @override
  final Stream<Uint8List> stdout;
  @override
  final Stream<Uint8List> stderr = const Stream.empty();

  @override
  Future<int?> get exitCode async => 0;

  @override
  void kill() {}

  @override
  void close() {}
}

class _FakePdfClient implements PdfPreviewClient {
  _FakePdfClient({required this.pageCount, required this.pagePng});

  final int pageCount;
  final Uint8List pagePng;

  @override
  Future<({String docId, int pageCount})> openDocument(String path) async =>
      (docId: 'doc-1', pageCount: pageCount);

  @override
  Future<Uint8List> renderPage(
    String docId,
    int pageIndex, {
    int maxWidth = 1440,
  }) async =>
      pagePng;

  @override
  Future<void> closeDocument(String docId) async {}
}

class _MissingPdfClient implements PdfPreviewClient {
  @override
  Future<({String docId, int pageCount})> openDocument(String path) =>
      Future.error(MissingPluginException('no native pdf renderer'));

  @override
  Future<Uint8List> renderPage(
    String docId,
    int pageIndex, {
    int maxWidth = 1440,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> closeDocument(String docId) async {}
}
