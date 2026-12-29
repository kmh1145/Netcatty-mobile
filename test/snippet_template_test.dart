import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/models/host.dart';
import 'package:netcatty_mobile/domain/services/snippet_template.dart';

void main() {
  test('parses parameters with defaults while preserving Go templates', () {
    const source =
        'docker ps --filter name={{service:nginx}} --format "{{range \$i, \$v := .Items}}{{\$v}}:{{.Name}}{{end}}" && echo {{service}}';
    final template = SnippetTemplate.parse(source);

    expect(template.parameters.length, 1);
    expect(template.parameters.single.name, 'service');
    expect(template.parameters.single.defaultValue, 'nginx');

    final renderedDefault = template.render(const {});
    expect(renderedDefault.isComplete, isTrue);
    expect(
      renderedDefault.text,
      'docker ps --filter name=nginx --format "{{range \$i, \$v := .Items}}{{\$v}}:{{.Name}}{{end}}" && echo nginx',
    );

    final renderedCustom = template.render(const {'service': 'caddy'});
    expect(renderedCustom.text, contains('name=caddy'));
    expect(renderedCustom.text, contains('echo caddy'));
  });

  test('reports incomplete when required parameter has no default', () {
    final template = SnippetTemplate.parse('tail -n {{lines}} {{file}}');
    final result = template.render(const {'lines': '100'});
    expect(result.isComplete, isFalse);
    expect(result.text, 'tail -n 100 {{file}}');
  });

  test('CommandSnippet target matching honors hosts and nested groups', () {
    final host = HostProfile({
      'id': 'h1',
      'label': 'Web 1',
      'hostname': 'web1.example.com',
      'username': 'root',
      'group': 'prod/web',
    });
    expect(
      CommandSnippet({'id': '1', 'label': 'a', 'command': 'ls'})
          .matchesSessionHost(host),
      isTrue,
    );
    expect(
      CommandSnippet({
        'id': '2',
        'label': 'b',
        'command': 'ls',
        'targetGroups': ['prod'],
      }).matchesSessionHost(host),
      isTrue,
    );
    expect(
      CommandSnippet({
        'id': '3',
        'label': 'c',
        'command': 'ls',
        'targetGroups': ['staging'],
      }).matchesSessionHost(host),
      isFalse,
    );
  });
}
