import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/application/catty_session_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_agent.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_workspace.dart';
import 'package:netcatty_mobile/presentation/widgets/ai_chat_sheet.dart';
import 'package:netcatty_mobile/presentation/widgets/ai_diff_card.dart';
import 'package:netcatty_mobile/presentation/widgets/ai_providers_page.dart';
import 'package:netcatty_mobile/presentation/widgets/catty_floating_pill.dart';

void main() {
  testWidgets(
      'compact composer bar & context ring stay strictly aligned at 320dp + 1.3x',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final host = HostProfile.create(
      id: 'h1',
      label: 'Very-Long-Production-Server-Label',
      hostname: 'prod.example.com',
      username: 'root',
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.3),
            viewInsets: const EdgeInsets.only(bottom: 240),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: AiChatSheet(
            host: host,
            settings: const AppSettings(
              aiModel: 'claude-sonnet-4-6-very-long-name',
              aiModels: ['claude-sonnet-4-6-very-long-name', 'gpt-6-luna'],
            ),
            apiKey: '',
            service: AiService(
              client: MockClient((_) async => http.Response('{}', 200)),
            ),
            initialMessages: const [],
            onMessagesChanged: (_) {},
            onCommand: (_, __) async {},
            terminalContext: () => '',
            onModelChanged: (_) async {},
            onReasoningEffortChanged: (_) async {},
            commandRunner: _NoopRunner(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final model = find.byKey(const ValueKey('ai-chat-model-selector'));
    final reasoning = find.byKey(const ValueKey('ai-chat-reasoning-selector'));
    final upload = find.byKey(const ValueKey('ai-chat-upload-selector'));
    final ring = find.byKey(const ValueKey('ai-context-ring'));

    final modelRect = tester.getRect(model);
    final reasonRect = tester.getRect(reasoning);
    final uploadRect = tester.getRect(upload);
    final ringRect = tester.getRect(ring);

    expect((modelRect.center.dy - reasonRect.center.dy).abs(),
        lessThanOrEqualTo(1.0));
    expect((modelRect.center.dy - uploadRect.center.dy).abs(),
        lessThanOrEqualTo(1.0));
    expect((modelRect.center.dy - ringRect.center.dy).abs(),
        lessThanOrEqualTo(1.0));
    expect(ringRect.right, lessThanOrEqualTo(320));

    final approval = find.byKey(const ValueKey('ai-chat-approval-selector'));
    final inputPill = find.byKey(const ValueKey('ai-chat-input-pill'));
    final send = find.byKey(const ValueKey('ai-chat-send'));
    final approvalRect = tester.getRect(approval);
    final pillRect = tester.getRect(inputPill);
    final sendRect = tester.getRect(send);

    expect((approvalRect.height - 42.0).abs(), lessThanOrEqualTo(0.5));
    expect((pillRect.height - 42.0).abs(), lessThanOrEqualTo(0.5));
    expect((sendRect.height - 42.0).abs(), lessThanOrEqualTo(0.5));
    expect((approvalRect.top - pillRect.top).abs(), lessThanOrEqualTo(0.5));
    expect((approvalRect.top - sendRect.top).abs(), lessThanOrEqualTo(0.5));
    expect((approvalRect.center.dy - pillRect.center.dy).abs(),
        lessThanOrEqualTo(0.5));
    expect((approvalRect.center.dy - sendRect.center.dy).abs(),
        lessThanOrEqualTo(0.5));
    expect(
        (approvalRect.bottom - pillRect.bottom).abs(), lessThanOrEqualTo(0.5));
    expect(
        (approvalRect.bottom - sendRect.bottom).abs(), lessThanOrEqualTo(0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'empty, single-line and multiline composer pill stay aligned at 360dp',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AiChatSheet(
            host: HostProfile.create(
              id: 'h1',
              label: 'Prod',
              hostname: 'example.com',
              username: 'root',
            ),
            settings: const AppSettings(),
            apiKey: '',
            service: AiService(
              client: MockClient((_) async => http.Response('{}', 200)),
            ),
            initialMessages: const [],
            onMessagesChanged: (_) {},
            onCommand: (_, __) async {},
            terminalContext: () => '',
            onModelChanged: (_) async {},
            onReasoningEffortChanged: (_) async {},
            commandRunner: _NoopRunner(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final approval = find.byKey(const ValueKey('ai-chat-approval-selector'));
    final inputPill = find.byKey(const ValueKey('ai-chat-input-pill'));
    final input = find.byKey(const ValueKey('ai-chat-input'));
    final send = find.byKey(const ValueKey('ai-chat-send'));

    void expectSingleLineAligned() {
      final a = tester.getRect(approval);
      final p = tester.getRect(inputPill);
      final s = tester.getRect(send);
      expect((a.height - 42.0).abs(), lessThanOrEqualTo(0.5));
      expect((p.height - 42.0).abs(), lessThanOrEqualTo(0.5));
      expect((s.height - 42.0).abs(), lessThanOrEqualTo(0.5));
      expect((a.top - p.top).abs(), lessThanOrEqualTo(0.5));
      expect((a.top - s.top).abs(), lessThanOrEqualTo(0.5));
      expect((a.center.dy - p.center.dy).abs(), lessThanOrEqualTo(0.5));
      expect((a.center.dy - s.center.dy).abs(), lessThanOrEqualTo(0.5));
      expect((a.bottom - p.bottom).abs(), lessThanOrEqualTo(0.5));
      expect((a.bottom - s.bottom).abs(), lessThanOrEqualTo(0.5));
    }

    expectSingleLineAligned();

    await tester.enterText(input, 'hello');
    await tester.pumpAndSettle();
    expectSingleLineAligned();

    await tester.enterText(input, 'line1\nline2\nline3');
    await tester.pumpAndSettle();
    final a = tester.getRect(approval);
    final p = tester.getRect(inputPill);
    final s = tester.getRect(send);
    expect(p.height, greaterThan(50));
    expect((a.bottom - p.bottom).abs(), lessThanOrEqualTo(0.5));
    expect((a.bottom - s.bottom).abs(), lessThanOrEqualTo(0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('skill bar opens on / without overflow at 320dp', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AiChatSheet(
            host: HostProfile.create(
              id: 'h1',
              label: 'Prod',
              hostname: 'example.com',
              username: 'root',
            ),
            settings: const AppSettings(),
            apiKey: '',
            service: AiService(
              client: MockClient((_) async => http.Response('{}', 200)),
            ),
            initialMessages: const [],
            onMessagesChanged: (_) {},
            onCommand: (_, __) async {},
            terminalContext: () => '',
            onModelChanged: (_) async {},
            onReasoningEffortChanged: (_) async {},
          ),
        ),
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('ai-chat-input')), '/');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-skill-bar')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('approval card edit & allow-similar controls wrap cleanly',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var calls = 0;
    final runner = _NoopRunner();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AiChatSheet(
            host: HostProfile.create(
              id: 'h1',
              label: 'Prod',
              hostname: 'example.com',
              username: 'root',
            ),
            settings: const AppSettings(),
            apiKey: '',
            service: AiService(
              client: MockClient((_) async {
                calls++;
                if (calls == 1) {
                  return http.Response(
                    jsonEncode({
                      'choices': [
                        {
                          'message': {
                            'tool_calls': [
                              {
                                'id': 't1',
                                'type': 'function',
                                'function': {
                                  'name': 'run_command',
                                  'arguments': jsonEncode({
                                    'command': 'systemctl restart nginx',
                                    'reason': '重启 nginx 使配置生效',
                                  }),
                                },
                              },
                            ],
                          },
                        },
                      ],
                    }),
                    200,
                    headers: {'content-type': 'application/json'},
                  );
                }
                return http.Response(
                  jsonEncode({
                    'choices': [
                      {
                        'message': {'content': 'done'},
                      },
                    ],
                  }),
                  200,
                  headers: {'content-type': 'application/json'},
                );
              }),
            ),
            initialMessages: const [],
            onMessagesChanged: (_) {},
            onCommand: (_, __) async {},
            terminalContext: () => '',
            onModelChanged: (_) async {},
            onReasoningEffortChanged: (_) async {},
            commandRunner: runner,
          ),
        ),
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('ai-chat-input')),
      'restart nginx',
    );
    await tester.tap(find.byKey(const ValueKey('ai-chat-send')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('ai-agent-edit')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('ai-agent-allow-similar')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-agent-edit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-agent-edit-input')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-agent-deny')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('floating pill and diff card render cleanly on 320dp',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final controller = CattySessionRunController(
      sessionId: 's1',
      host: HostProfile.create(
        id: 'h1',
        label: 'Prod',
        hostname: 'example.com',
        username: 'root',
      ),
      service: AiService(
        client: MockClient((_) async => http.Response('{}', 200)),
      ),
      terminalContext: () => '',
      onBackgroundAlert: (_, __, ___) {},
    )..awaitingStep = AiAgentStep(
        command: 'systemctl restart nginx-very-long-service-name',
        risk: CommandRisk.change,
        status: AiAgentStepStatus.awaitingApproval,
      );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CattyFloatingPill(controller: controller, onTap: () {}),
              const SizedBox(height: 16),
              const Padding(
                padding: EdgeInsets.all(12),
                child: AiDiffPreviewCard(
                  path: '/etc/nginx/conf.d/default.conf',
                  before: 'listen 80;\nserver_name _;\n',
                  after: 'listen 443 ssl;\nserver_name example.com;\n',
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('catty-floating-pill')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-diff-card')), findsOneWidget);
    expect(tester.takeException(), isNull);
    controller.dispose();
  });

  testWidgets('provider presets and dual action buttons align at 320dp',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final store = <String, String?>{};
    final ws = AiWorkspace(
      read: (k) async => store[k],
      write: (k, v) async => store[k] = v,
    );
    await tester.pumpWidget(MaterialApp(home: AiProvidersPage(workspace: ws)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('添加服务商'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider-preset-anthropic')));
    await tester.pumpAndSettle();

    final endpoint = tester
        .widget<TextField>(find.byKey(const ValueKey('provider-endpoint')))
        .controller!
        .text;
    expect(endpoint, 'https://api.anthropic.com/v1');
    final testBtn = tester.getRect(
      find.byKey(const ValueKey('provider-test-connection')),
    );
    final fetchBtn = tester.getRect(find.text('自动拉取模型'));
    expect(
        (testBtn.center.dy - fetchBtn.center.dy).abs(), lessThanOrEqualTo(2.0));
    expect(tester.takeException(), isNull);
  });
}

class _NoopRunner implements AgentCommandRunner {
  @override
  Future<AgentCommandResult> run(
    String command, {
    required Duration timeout,
    required AiCancellation cancellation,
  }) async =>
      const AgentCommandResult(stdout: 'ok', stderr: '', exitCode: 0);
}
