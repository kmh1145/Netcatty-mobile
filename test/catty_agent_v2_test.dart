import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/application/catty_session_controller.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/domain/models/vault.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_agent.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_diff.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_provider_presets.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_vault_sessions.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_workspace.dart';
import 'package:netcatty_mobile/infrastructure/ai/catty_skills.dart';

class _StreamingFakeRunner implements StreamingAgentCommandRunner {
  _StreamingFakeRunner({this.handler});

  final Future<AgentCommandResult> Function(
    String command, {
    AiCancellation? stepCancellation,
    String? stdinText,
    void Function(String tail)? onOutput,
  })? handler;
  final commands = <String>[];
  final stdinInputs = <String?>[];

  @override
  Future<AgentCommandResult> run(
    String command, {
    required Duration timeout,
    required AiCancellation cancellation,
  }) =>
      runStreaming(command, timeout: timeout, cancellation: cancellation);

  @override
  Future<AgentCommandResult> runStreaming(
    String command, {
    required Duration timeout,
    required AiCancellation cancellation,
    AiCancellation? stepCancellation,
    String? stdinText,
    void Function(String tail)? onOutput,
  }) async {
    commands.add(command);
    stdinInputs.add(stdinText);
    if (handler != null) {
      return handler!(
        command,
        stepCancellation: stepCancellation,
        stdinText: stdinText,
        onOutput: onOutput,
      );
    }
    onOutput?.call('line 1\nline 2');
    return const AgentCommandResult(stdout: 'ok', stderr: '', exitCode: 0);
  }
}

http.Response _json(Map<String, dynamic> body, {int status = 200}) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  group('Anthropic protocol & provider presets', () {
    test('presets include OpenAI, Anthropic, Gemini, DeepSeek and Ollama', () {
      final ids = aiProviderPresets.map((p) => p.id).toSet();
      expect(
        ids,
        containsAll(['openai', 'anthropic', 'gemini', 'deepseek', 'ollama']),
      );
      expect(
        normalizeAiApiFormat(null, endpoint: 'https://api.anthropic.com/v1'),
        'anthropic',
      );
      expect(
        normalizeAiApiFormat(null, endpoint: 'https://api.openai.com/v1'),
        'openai',
      );
    });

    test('AI API preset keeps its own endpoint and the OpenAI format', () {
      final preset =
          aiProviderPresets.singleWhere((p) => p.id == 'aiapi-network');
      expect(preset.endpoint, 'https://api.aiapi.network/v1');
      expect(preset.defaultModels, isNotEmpty);
      expect(
        normalizeAiApiFormat(preset.apiFormat, endpoint: preset.endpoint),
        'openai',
      );
      expect(
        aiProviderPresets.map((p) => p.endpoint).toSet().length,
        aiProviderPresets.length,
      );
    });

    test('anthropicRequest & anthropicReply convert tools cleanly', () {
      final req = AiService.anthropicRequest({
        'model': 'claude-sonnet-4-6',
        'messages': [
          {'role': 'system', 'content': 'sys'},
          {'role': 'user', 'content': 'check nginx'},
          {
            'role': 'assistant',
            'content': 'Checking',
            'tool_calls': [
              {
                'id': 'tu_1',
                'type': 'function',
                'function': {
                  'name': 'run_command',
                  'arguments':
                      jsonEncode({'command': 'systemctl status nginx'}),
                },
              },
            ],
          },
          {
            'role': 'tool',
            'tool_call_id': 'tu_1',
            'content': 'exit_code: 0\nactive',
          },
        ],
        'tools': AiAgent.tools,
        'tool_choice': 'auto',
      });
      expect(req['system'], 'sys');
      expect(req['max_tokens'], 4096);
      expect((req['tools'] as List).first['input_schema'], isA<Map>());
      final msgs = req['messages'] as List;
      expect(msgs, hasLength(3));
      expect(msgs[1]['role'], 'assistant');
      expect((msgs[1]['content'] as List)[1]['type'], 'tool_use');
      expect((msgs[2]['content'] as List)[0]['type'], 'tool_result');

      final parsed = AiService.anthropicReply({
        'content': [
          {'type': 'text', 'text': 'Running'},
          {
            'type': 'tool_use',
            'id': 'tu_2',
            'name': 'read_remote_file',
            'input': {'path': '/etc/hosts'},
          },
        ],
      });
      expect(parsed['content'], 'Running');
      expect((parsed['tool_calls'] as List).single['id'], 'tu_2');
    });

    test('testConnection probes OpenAI and Anthropic endpoints', () async {
      final seenHeaders = <Map<String, String>>[];
      final seenPaths = <String>[];
      final service = AiService(
        client: MockClient((req) async {
          seenHeaders.add(req.headers);
          seenPaths.add(req.url.path);
          return _json({'model': 'reply-model', 'content': []});
        }),
      );
      final openai = await service.testConnection(
        endpoint: 'https://example.com/v1',
        apiKey: 'sk-test',
        model: 'gpt-6-luna',
        apiFormat: 'openai',
      );
      expect(openai.model, 'reply-model');
      expect(seenPaths.last, '/v1/chat/completions');
      expect(seenHeaders.last['authorization'], 'Bearer sk-test');

      final anthropic = await service.testConnection(
        endpoint: 'https://api.anthropic.com/v1',
        apiKey: 'ant-key',
        model: 'claude-sonnet-4-6',
        apiFormat: 'anthropic',
      );
      expect(anthropic.model, 'reply-model');
      expect(seenPaths.last, '/v1/messages');
      expect(seenHeaders.last['x-api-key'], 'ant-key');
      expect(seenHeaders.last['anthropic-version'], isNotEmpty);
    });
  });

  group('Diff & remote file patching', () {
    test('computeUnifiedDiff reports additions and deletions accurately', () {
      final diff = computeUnifiedDiff(
        'line1\nworker_processes 1;\nline3\n',
        'line1\nworker_processes auto;\nworker_connections 1024;\nline3\n',
      );
      expect(diff.identical, isFalse);
      expect(diff.additions, 2);
      expect(diff.deletions, 1);
      final text = diff.toUnifiedText(path: '/etc/nginx/nginx.conf');
      expect(text, contains('--- a//etc/nginx/nginx.conf'));
      expect(text, contains('-worker_processes 1;'));
      expect(text, contains('+worker_processes auto;'));
    });

    test('patch_remote_file previews diff, asks approval and writes via stdin',
        () async {
      var calls = 0;
      AiAgentStep? approvalStep;
      final runner = _StreamingFakeRunner(
        handler: (cmd, {stepCancellation, stdinText, onOutput}) async {
          if (cmd.startsWith('if [ -f ')) {
            return const AgentCommandResult(
              stdout: 'server {\n  listen 80;\n}\n',
              stderr: '',
              exitCode: 0,
            );
          }
          return const AgentCommandResult(stdout: '', stderr: '', exitCode: 0);
        },
      );
      final agent = AiAgent(
        service: AiService(
          client: MockClient((_) async {
            calls++;
            if (calls == 1) {
              return _json({
                'choices': [
                  {
                    'message': {
                      'content': null,
                      'tool_calls': [
                        {
                          'id': 'p1',
                          'type': 'function',
                          'function': {
                            'name': 'patch_remote_file',
                            'arguments': jsonEncode({
                              'path': '/etc/nginx/conf.d/app.conf',
                              'search': 'listen 80;',
                              'replace': 'listen 8080;',
                              'reason': '修改监听端口',
                            }),
                          },
                        },
                      ],
                    },
                  },
                ],
              });
            }
            return _json({
              'choices': [
                {
                  'message': {'content': '已修改完成'},
                },
              ],
            });
          }),
        ),
        runner: runner,
        mode: AiApprovalMode.readOnly,
        approve: (_) async => false,
        decideStep: (step) async {
          approvalStep = step;
          return const AiStepDecision.allow();
        },
        onSteps: (_) {},
        readTerminal: () => '',
        filter: (t) => t,
      );

      final reply = await agent.run(
        request: '把端口改成 8080',
        history: const [],
        settings: const AppSettings(),
        apiKey: 'k',
        model: 'm',
        hostSummary: 'h',
        cancellation: AiCancellation(),
      );
      expect(reply.content, '已修改完成');
      expect(approvalStep, isNotNull);
      expect(approvalStep!.isFilePatch, isTrue);
      expect(approvalStep!.diffPath, '/etc/nginx/conf.d/app.conf');
      expect(runner.stdinInputs.last, contains('listen 8080;'));
    });

    test('sensitive system paths are forced dangerous', () async {
      final runner = _StreamingFakeRunner(
        handler: (cmd, {stepCancellation, stdinText, onOutput}) async =>
            const AgentCommandResult(
          stdout: 'PermitRootLogin yes\n',
          stderr: '',
          exitCode: 0,
        ),
      );
      CommandRisk? seenRisk;
      var calls = 0;
      final agent = AiAgent(
        service: AiService(
          client: MockClient((_) async {
            calls++;
            if (calls == 1) {
              return _json({
                'choices': [
                  {
                    'message': {
                      'tool_calls': [
                        {
                          'id': 'p2',
                          'type': 'function',
                          'function': {
                            'name': 'patch_remote_file',
                            'arguments': jsonEncode({
                              'path': '/etc/ssh/sshd_config',
                              'search': 'PermitRootLogin yes',
                              'replace': 'PermitRootLogin no',
                              'reason': '禁用 root 登录',
                            }),
                          },
                        },
                      ],
                    },
                  },
                ],
              });
            }
            return _json({
              'choices': [
                {
                  'message': {'content': 'cancelled'},
                },
              ],
            });
          }),
        ),
        runner: runner,
        mode: AiApprovalMode.auto,
        approve: (_) async => false,
        decideStep: (step) async {
          seenRisk = step.risk;
          return const AiStepDecision.deny();
        },
        onSteps: (_) {},
        readTerminal: () => '',
        filter: (t) => t,
      );
      await agent.run(
        request: 'harden ssh',
        history: const [],
        settings: const AppSettings(),
        apiKey: 'k',
        model: 'm',
        hostSummary: 'h',
        cancellation: AiCancellation(),
      );
      expect(seenRisk, CommandRisk.dangerous);
    });
  });

  group('Approval prefix, edited command & session allow-list', () {
    test('commandApprovalPrefix blocks dangerous or chained commands', () {
      expect(commandApprovalPrefix('systemctl restart nginx'),
          'systemctl restart');
      expect(commandApprovalPrefix('rm -rf /tmp/a'), isNull);
      expect(commandApprovalPrefix('echo hi | tee /tmp/x'), isNull);
      expect(commandApprovalPrefix('ls && uname -a'), isNull);
    });

    test('edited command executes modified text and allows similar prefix',
        () async {
      final allowedPrefixes = <String>{};
      final runner = _StreamingFakeRunner();
      var calls = 0;
      var asks = 0;
      final agent = AiAgent(
        service: AiService(
          client: MockClient((_) async {
            calls++;
            if (calls == 1) {
              return _json({
                'choices': [
                  {
                    'message': {
                      'tool_calls': [
                        {
                          'id': 'c1',
                          'type': 'function',
                          'function': {
                            'name': 'run_command',
                            'arguments': jsonEncode({
                              'command': 'systemctl restart nginx',
                            }),
                          },
                        },
                        {
                          'id': 'c2',
                          'type': 'function',
                          'function': {
                            'name': 'run_command',
                            'arguments': jsonEncode({
                              'command': 'systemctl reload caddy',
                            }),
                          },
                        },
                      ],
                    },
                  },
                ],
              });
            }
            return _json({
              'choices': [
                {
                  'message': {'content': 'done'},
                },
              ],
            });
          }),
        ),
        runner: runner,
        mode: AiApprovalMode.readOnly,
        sessionAllowedPrefixes: allowedPrefixes,
        approve: (_) async => false,
        decideStep: (step) async {
          asks++;
          return const AiStepDecision.allow(
            editedCommand: 'systemctl reload nginx',
            allowSimilarInSession: true,
          );
        },
        onSteps: (_) {},
        readTerminal: () => '',
        filter: (t) => t,
      );
      await agent.run(
        request: 'reload',
        history: const [],
        settings: const AppSettings(),
        apiKey: 'k',
        model: 'm',
        hostSummary: 'h',
        cancellation: AiCancellation(),
      );
      expect(asks, 1);
      expect(runner.commands, [
        'systemctl reload nginx',
        'systemctl reload caddy',
      ]);
      expect(allowedPrefixes, contains('systemctl reload'));
    });
  });

  group('Multi-thread workspace, aiSessions bridge & background controller',
      () {
    test('threads migrate legacy history and support favorites/rename/delete',
        () async {
      final store = <String, String?>{};
      final ws = AiWorkspace(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
      );
      await ws.saveConversation(
        'h1',
        const AiConversation(
          summary: 'old sum',
          messages: [
            AiChatMessage(role: AiChatRole.user, content: '排查 Nginx 502 错误'),
          ],
        ),
      );
      final migrated = await ws.threads('h1');
      expect(migrated, hasLength(1));
      expect(migrated.first.title, '排查 Nginx 502 错误');

      await ws.renameThread('h1', migrated.first.id, 'Nginx 排障');
      expect((await ws.threads('h1')).first.title, 'Nginx 排障');

      final favs = await ws.toggleFavoriteModel('p1', 'gpt-6-luna');
      expect(favs, ['gpt-6-luna']);
      expect(await ws.favoriteModels('p1'), ['gpt-6-luna']);
      expect(await ws.toggleFavoriteModel('p1', 'gpt-6-luna'), isEmpty);

      await ws.deleteThread('h1', migrated.first.id);
      expect(await ws.threads('h1'), isEmpty);
    });

    test('vaultAiSessionsOf parses desktop aiSessions and round-trips', () {
      final vault = VaultData.fromJson({
        'hosts': const [],
        'keys': const [],
        'snippets': const [],
        'customGroups': const [],
        'aiSessions': [
          {
            'id': 'desk-1',
            'title': 'Desktop Debug',
            'updatedAt': 1000,
            'messages': [
              {'id': 'm1', 'role': 'user', 'content': 'check load'},
              {'id': 'm2', 'role': 'assistant', 'content': 'load is normal'},
            ],
          },
        ],
      });
      final parsed = vaultAiSessionsOf(vault);
      expect(parsed, hasLength(1));
      expect(parsed.single.syncedToVault, isTrue);
      expect(parsed.single.messages, hasLength(2));
      final back = threadToVaultAiSessionJson(parsed.single);
      expect(back['id'], 'desk-1');
      expect((back['messages'] as List).length, 2);
    });

    test('background controller survives sheet close and runs queued prompt',
        () async {
      var calls = 0;
      final firstGate = Completer<void>();
      final controller = CattySessionRunController(
        sessionId: 's1',
        host: HostProfile.create(
          id: 'h1',
          label: 'Prod',
          hostname: 'example.com',
          username: 'root',
        ),
        service: AiService(
          client: MockClient((_) async {
            calls++;
            if (calls == 1) await firstGate.future;
            return _json({
              'choices': [
                {
                  'message': {'content': 'reply-$calls'},
                },
              ],
            });
          }),
        ),
        terminalContext: () => '',
        onBackgroundAlert: (_, __, ___) {},
      );

      controller.setSheetOpen(true);
      final run1 = controller.sendPrompt('first');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      controller.setSheetOpen(false);
      controller.queuePrompt('second');
      firstGate.complete();
      await run1;
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(controller.sending, isFalse);
      expect(controller.messages.map((m) => m.content), contains('reply-1'));
      expect(controller.messages.map((m) => m.content), contains('reply-2'));
      expect(controller.hasUnreadCompletion, isTrue);
      controller.dispose();
    });

    test('resolveCattySkills filters built-ins and snippets', () {
      final skills = resolveCattySkills(
        query: '/docker',
        snippets: [
          CommandSnippet({
            'id': 'sn1',
            'label': '重启容器',
            'command': 'docker restart web',
          }),
        ],
      );
      expect(skills, hasLength(2));
    });
  });
}
