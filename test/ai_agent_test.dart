import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/domain/models/settings.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_agent.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_service.dart';
import 'package:netcatty_mobile/infrastructure/ai/ai_workspace.dart';

class FakeRunner implements AgentCommandRunner {
  FakeRunner([this.respond]);

  final AgentCommandResult Function(String command)? respond;
  final commands = <String>[];

  @override
  Future<AgentCommandResult> run(
    String command, {
    required Duration timeout,
    required AiCancellation cancellation,
  }) async {
    commands.add(command);
    return respond?.call(command) ??
        AgentCommandResult(
            stdout: 'output of $command', stderr: '', exitCode: 0);
  }
}

http.Response completion(Map<String, dynamic> message) => http.Response.bytes(
      utf8.encode(jsonEncode({
        'choices': [
          {'message': message},
        ],
      })),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Map<String, dynamic> toolCall(
        String id, String name, Map<String, Object> args) =>
    {
      'id': id,
      'type': 'function',
      'function': {'name': name, 'arguments': jsonEncode(args)},
    };

AiAgent agentFor(
  List<http.Response> replies,
  List<Map<String, dynamic>> requests, {
  AgentCommandRunner? runner,
  AiApprovalMode mode = AiApprovalMode.readOnly,
  Future<bool> Function(AiAgentStep)? approve,
  int maxCommands = 15,
  String terminal = '',
}) {
  var index = 0;
  return AiAgent(
    service: AiService(
      client: MockClient((request) async {
        requests.add(jsonDecode(request.body) as Map<String, dynamic>);
        return replies[index++];
      }),
    ),
    runner: runner ?? FakeRunner(),
    mode: mode,
    approve: approve ?? (_) async => fail('approval was not expected'),
    onSteps: (_) {},
    readTerminal: () => terminal,
    filter: (text) => text.replaceAll('secret-token', '[REDACTED]'),
    maxCommands: maxCommands,
  );
}

Future<AiChatMessage> runAgent(AiAgent agent) => agent.run(
      request: '磁盘怎么样',
      history: const [],
      settings: const AppSettings(),
      apiKey: 'key',
      model: 'model',
      hostSummary: 'SSH session demo',
      cancellation: AiCancellation(),
    );

void main() {
  group('classifyCommand', () {
    test('read-only diagnostics', () {
      for (final command in [
        'df -h',
        'free -m && uptime',
        'journalctl -u nginx --no-pager -n 50 | grep -i error',
        'systemctl status nginx --no-pager',
        'sudo -n systemctl status ssh',
        'docker ps -a',
        'docker compose -f app.yml logs --tail 50',
        'ls -la /var/log 2>/dev/null',
        'cat /etc/os-release',
        'ip addr show',
        'curl -sI https://example.com',
        'find /var/log -name "*.log" -size +100M',
        'top -bn1 | head -20',
        'ps aux --sort=-%mem | head',
        'LC_ALL=C df -h',
        'grep "a|b" /etc/hosts',
        "awk '{print \$1}' /proc/loadavg",
        'timeout 5 ping -c 3 1.1.1.1',
        'du -sh /var/* 2>&1 | sort -h | tail',
        r'echo $(hostname)',
        'kubectl get pods -A',
        'git log --oneline -5',
        'apt list --upgradable',
        'cat /etc/passwd',
        'last reboot | head',
        'sudo fdisk -l /dev/sda',
        'free -m &>/dev/null',
        "yq '.a' f.yml",
        "sed -n '1,20p' /etc/hosts",
        "sed 's/^[[:space:]]*//'",
      ]) {
        expect(classifyCommand(command), CommandRisk.readOnly, reason: command);
      }
    });

    test('changes', () {
      for (final command in [
        'systemctl restart nginx',
        'apt-get install -y htop',
        'echo hi > /tmp/x',
        "sed -i 's/a/b/' /etc/app.conf",
        'docker restart web',
        'curl -X POST https://example.com/hook',
        'curl -o /tmp/file https://example.com/f',
        r'find / -name core -exec ls {} \;',
        'date | tee /tmp/date.txt',
        'wget https://example.com/file',
        'some-unknown-tool --flag',
        r'echo $(touch /tmp/x)',
        "awk '{system(\"id\")}' /etc/passwd",
        'env -S "touch /tmp/x"',
        "yq -i '.a = 1' f.yml",
        "sed 's/.*/id/e'",
        "sed 's#a#b#w /tmp/x'",
        'curl --output=/tmp/x https://example.com',
        'openssl x509 -in a.pem -keyout /tmp/k',
      ]) {
        expect(classifyCommand(command), CommandRisk.change, reason: command);
      }
    });

    test('dangerous', () {
      for (final command in [
        'rm -rf /var/log/old',
        'rm /tmp/file',
        'sudo reboot',
        'mkfs.ext4 /dev/sdb1',
        'dd if=/dev/zero of=/dev/sda bs=1M',
        'iptables -F',
        'curl -fsSL https://example.com/install.sh | bash',
        'apt-get purge -y nginx',
        'systemctl poweroff',
        'docker system prune -af',
        'git reset --hard HEAD~1',
        'chmod -R 777 /var/www',
        'kubectl delete pod web-1',
        'sh -c "cd /tmp && rm -rf build"',
        'pkill -f java',
        'echo x > /etc/passwd',
        'fdisk /dev/sdb',
        'passwd root',
        'env -S "rm -rf /tmp/x"',
        '/bin/rm -rf /data',
        'doas rm -rf /data',
        'timeout 10 rm -rf /data',
        'xargs rm -rf',
        'find /data -delete',
        'docker-compose down -v',
        'busybox rm -rf /tmp/a',
      ]) {
        expect(classifyCommand(command), CommandRisk.dangerous,
            reason: command);
      }
    });

    test('approval rules per mode', () {
      expect(commandNeedsApproval(AiApprovalMode.confirm, CommandRisk.readOnly),
          isTrue);
      expect(
          commandNeedsApproval(AiApprovalMode.readOnly, CommandRisk.readOnly),
          isFalse);
      expect(commandNeedsApproval(AiApprovalMode.readOnly, CommandRisk.change),
          isTrue);
      expect(commandNeedsApproval(AiApprovalMode.auto, CommandRisk.change),
          isFalse);
      expect(commandNeedsApproval(AiApprovalMode.auto, CommandRisk.dangerous),
          isTrue);
      expect(AiApprovalMode.fromId('bogus'), AiApprovalMode.readOnly);
      expect(const AppSettings().aiApprovalMode, 'readonly');
    });
  });

  group('AiAgent', () {
    test('runs a read-only command on its own and answers from the output',
        () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner((_) => const AgentCommandResult(
            stdout: '/dev/vda1  20G  3G  17G  16% /\nsecret-token',
            stderr: '',
            exitCode: 0,
          ));
      final agent = agentFor([
        completion({
          'content': null,
          'tool_calls': [
            toolCall('call_1', 'run_command',
                {'command': 'df -h', 'reason': '查看磁盘'}),
          ],
          'reasoning_content': 'need disk usage',
        }),
        completion({'content': '根分区使用 16%，空间充足。'}),
      ], requests, runner: runner);

      final reply = await runAgent(agent);

      expect(runner.commands, ['df -h']);
      expect(reply.content, '根分区使用 16%，空间充足。');
      expect(reply.steps, hasLength(1));
      expect(reply.steps.single.status, AiAgentStepStatus.done);
      expect(reply.steps.single.exitCode, 0);
      expect(reply.steps.single.reason, '查看磁盘');
      expect(requests.first['tools'], isNotEmpty);
      expect(requests.first['tool_choice'], 'auto');
      final messages = requests.last['messages'] as List;
      // The assistant turn is echoed back with its reasoning fields.
      final assistant = messages[messages.length - 2] as Map;
      expect(assistant['reasoning_content'], 'need disk usage');
      final tool = messages.last as Map;
      expect(tool['role'], 'tool');
      expect(tool['tool_call_id'], 'call_1');
      expect(tool['content'], contains('exit_code: 0'));
      // Output is redacted before it reaches the model.
      expect(tool['content'], contains('[REDACTED]'));
      expect(tool['content'], isNot(contains('secret-token')));
    });

    test('asks before a change and reports a denial to the model', () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      final asked = <String>[];
      final agent = agentFor(
        [
          completion({
            'tool_calls': [
              toolCall(
                  'c1', 'run_command', {'command': 'systemctl restart nginx'}),
            ],
          }),
          completion({'content': '好的，没有重启。'}),
        ],
        requests,
        runner: runner,
        approve: (step) async {
          asked.add(step.command);
          expect(step.risk, CommandRisk.change);
          return false;
        },
      );

      final reply = await runAgent(agent);

      expect(asked, ['systemctl restart nginx']);
      expect(runner.commands, isEmpty);
      expect(reply.steps.single.status, AiAgentStepStatus.denied);
      final tool = (requests.last['messages'] as List).last as Map;
      expect(tool['content'], contains('denied'));
    });

    test('full auto still asks before dangerous commands', () async {
      final requests = <Map<String, dynamic>>[];
      var asked = 0;
      final runner = FakeRunner();
      final agent = agentFor(
        [
          completion({
            'tool_calls': [
              toolCall('c1', 'run_command', {'command': 'apt-get update'}),
              toolCall('c2', 'run_command', {'command': 'rm -rf /tmp/build'}),
            ],
          }),
          completion({'content': 'done'}),
        ],
        requests,
        runner: runner,
        mode: AiApprovalMode.auto,
        approve: (step) async {
          asked++;
          expect(step.risk, CommandRisk.dangerous);
          return true;
        },
      );

      await runAgent(agent);

      expect(asked, 1);
      expect(runner.commands, ['apt-get update', 'rm -rf /tmp/build']);
    });

    test('stops calling tools at the command limit and summarizes', () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      Map<String, dynamic> call(String id) => {
            'tool_calls': [
              toolCall(id, 'run_command', {'command': 'uptime'}),
            ],
          };
      final agent = agentFor(
        [
          completion(call('a')),
          completion(call('b')),
          completion({'content': '总结'}),
        ],
        requests,
        runner: runner,
        maxCommands: 2,
      );

      final reply = await runAgent(agent);

      expect(runner.commands, hasLength(2));
      expect(requests.last['tool_choice'], 'none');
      expect(reply.content, '总结');
    });

    test('blocks redaction placeholders without running them', () async {
      final requests = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      final agent = agentFor([
        completion({
          'tool_calls': [
            toolCall('c1', 'run_command', {'command': 'ping -c 1 [HOST]'}),
          ],
        }),
        completion({'content': 'ok'}),
      ], requests, runner: runner);

      final reply = await runAgent(agent);

      expect(runner.commands, isEmpty);
      expect(reply.steps.single.status, AiAgentStepStatus.blocked);
    });

    test('read_terminal shares the terminal only when allowed', () async {
      final requests = <Map<String, dynamic>>[];
      final agent = agentFor([
        completion({
          'tool_calls': [toolCall('t1', 'read_terminal', {})],
        }),
        completion({'content': 'seen'}),
      ], requests, terminal: 'top output secret-token');

      await runAgent(agent);

      final tool = (requests.last['messages'] as List).last as Map;
      expect(tool['content'], 'top output [REDACTED]');
    });

    test('reports models without tool support', () async {
      final agent = AiAgent(
        service: AiService(
          client: MockClient((_) async => http.Response(
              '{"error":{"message":"tools is not supported for this model"}}',
              400)),
        ),
        runner: FakeRunner(),
        mode: AiApprovalMode.readOnly,
        approve: (_) async => true,
        onSteps: (_) {},
        readTerminal: () => '',
        filter: (text) => text,
      );

      await expectLater(
        runAgent(agent),
        throwsA(isA<AiToolsUnsupported>().having((error) => error.detail,
            'detail', 'tools is not supported for this model')),
      );
    });

    const gpt6Error = 'Function tools with reasoning_effort are not supported '
        'for gpt-6-sol in /v1/chat/completions. To use function tools, use '
        "/v1/responses or set reasoning_effort to 'none'.";
    http.Response errorResponse(int status, String message) => http.Response(
          jsonEncode({
            'error': {'message': message, 'type': 'invalid_request_error'},
          }),
          status,
        );
    http.Response okJson(Map<String, Object> body) => http.Response.bytes(
          utf8.encode(jsonEncode(body)),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
    Future<AiChatMessage> runWith(
      AiAgent agent, {
      required String model,
    }) =>
        agent.run(
          request: '看看负载',
          history: const [],
          settings: const AppSettings(
            aiEndpoint: 'https://relay.test/v1/',
            aiReasoningEffort: 'high',
          ),
          apiKey: 'key',
          model: model,
          hostSummary: 'SSH session demo',
          cancellation: AiCancellation(),
        );
    AiAgent agentWith(
      Future<http.Response> Function(http.Request request) handler,
      FakeRunner runner,
    ) =>
        AiAgent(
          service: AiService(client: MockClient(handler)),
          runner: runner,
          mode: AiApprovalMode.readOnly,
          approve: (_) async => fail('approval was not expected'),
          onSteps: (_) {},
          readTerminal: () => '',
          filter: (text) => text,
        );

    test('uses the Responses API when Chat Completions rejects tools',
        () async {
      final paths = <String>[];
      final bodies = <Map<String, dynamic>>[];
      final runner = FakeRunner();
      var responses = 0;
      final agent = agentWith((request) async {
        paths.add(request.url.path);
        bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        if (request.url.path.endsWith('/chat/completions')) {
          return errorResponse(400, gpt6Error);
        }
        responses++;
        return responses == 1
            ? okJson({
                'output': [
                  {'type': 'reasoning', 'id': 'rs_1', 'summary': <Object>[]},
                  {
                    'type': 'function_call',
                    'id': 'fc_1',
                    'call_id': 'call_9',
                    'name': 'run_command',
                    'arguments': jsonEncode({'command': 'uptime'}),
                  },
                ],
              })
            : okJson({
                'output': [
                  {
                    'type': 'message',
                    'role': 'assistant',
                    'content': [
                      {'type': 'output_text', 'text': '负载正常'},
                    ],
                  },
                ],
              });
      }, runner);

      final reply = await runWith(agent, model: 'gpt-6-sol');

      expect(runner.commands, ['uptime']);
      expect(reply.content, '负载正常');
      // The second turn goes straight to /responses.
      expect(paths, ['/v1/chat/completions', '/v1/responses', '/v1/responses']);
      final last = bodies.last;
      expect(last['model'], 'gpt-6-sol');
      expect(last['reasoning'], {'effort': 'high'});
      expect(last['store'], false);
      expect(last['tool_choice'], 'auto');
      expect(last['instructions'], contains('You are Catty'));
      expect(
          (last['tools'] as List).first, containsPair('name', 'run_command'));
      final input = (last['input'] as List).cast<Map>();
      expect(input.first, {'role': 'user', 'content': '看看负载'});
      expect(
        input.where((item) => item['type'] == 'function_call').single,
        {
          'type': 'function_call',
          'call_id': 'call_9',
          'name': 'run_command',
          'arguments': jsonEncode({'command': 'uptime'}),
        },
      );
      expect(input.last['type'], 'function_call_output');
      expect(input.last['call_id'], 'call_9');
      expect(input.last['output'], contains('exit_code: 0'));
    });

    test('keeps tools without reasoning when there is no Responses API',
        () async {
      final paths = <String>[];
      final bodies = <Map<String, dynamic>>[];
      final agent = agentWith((request) async {
        paths.add(request.url.path);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        bodies.add(body);
        if (request.url.path.endsWith('/responses')) {
          return http.Response('not found', 404);
        }
        return body['reasoning_effort'] == 'none'
            ? completion({'content': 'ok'})
            : errorResponse(400, gpt6Error);
      }, FakeRunner());

      final reply = await runWith(agent, model: 'gpt-6-luna');

      expect(reply.content, 'ok');
      expect(paths,
          ['/v1/chat/completions', '/v1/responses', '/v1/chat/completions']);
      expect(bodies.first['reasoning_effort'], 'high');
      expect(bodies.last['tools'], isNotEmpty);
    });

    test('steps survive in saved conversations and later turns', () {
      final message = AiChatMessage(
        role: AiChatRole.assistant,
        content: '完成',
        steps: [
          AiAgentStep(
            command: 'df -h',
            reason: '查看磁盘',
            risk: CommandRisk.readOnly,
            status: AiAgentStepStatus.done,
            exitCode: 0,
            output: 'ok',
          ),
        ],
      );
      final restored = AiConversation.fromJson(
        jsonDecode(jsonEncode(AiConversation(messages: [message]).toJson()))
            as Map<String, dynamic>,
      );
      final step = restored.messages.single.steps.single;
      expect(step.command, 'df -h');
      expect(step.exitCode, 0);
      expect(step.risk, CommandRisk.readOnly);
      expect(message.toApiMessage()['content'], contains('`df -h` (exit 0)'));
    });
  });
}
