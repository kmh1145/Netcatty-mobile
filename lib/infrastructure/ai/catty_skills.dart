import '../../domain/models/host.dart';

/// Quick ops prompt template invoked from the `/` skill palette in Catty.
class CattySkill {
  const CattySkill({
    required this.slug,
    required this.title,
    required this.description,
    required this.prompt,
    this.isSnippet = false,
  });

  final String slug;
  final String title;
  final String description;
  final String prompt;
  final bool isSnippet;
}

const builtInCattySkills = <CattySkill>[
  CattySkill(
    slug: 'health',
    title: '健康巡检',
    description: '检查负载、内存、磁盘、服务状态与最近报错',
    prompt: '请对当前服务器做一次只读健康巡检，重点检查负载、内存/Swap、磁盘空间、失败的 systemd 服务和最近的严重日志。',
  ),
  CattySkill(
    slug: 'disk',
    title: '磁盘分析',
    description: '定位大目录、大文件和过期日志',
    prompt: '分析当前磁盘使用情况，找出占用空间最大的目录、大文件和可安全清理的缓存/日志，只列出建议，不要直接删除。',
  ),
  CattySkill(
    slug: 'ports',
    title: '端口排查',
    description: '查看监听端口、对应进程及防火墙状态',
    prompt: '排查当前服务器的监听端口、占用进程以及防火墙规则，标注异常或公网暴露的高风险端口。',
  ),
  CattySkill(
    slug: 'docker',
    title: 'Docker 排障',
    description: '检查异常容器、退出原因与资源占用',
    prompt: '检查 Docker 容器运行状态，找出异常退出、重启频繁或资源占用过高的容器，并分析其最近日志。',
  ),
  CattySkill(
    slug: 'web',
    title: 'Web 代理',
    description: '排查 Nginx / Caddy 配置与 502/504 错误',
    prompt: '检查当前服务器上的 Nginx 或 Caddy 服务状态、配置语法及最近错误日志，定位可能的 502/504/证书问题。',
  ),
  CattySkill(
    slug: 'security',
    title: '安全审计',
    description: '检查 SSH 登录、异常进程与可疑定时任务',
    prompt: '执行只读安全巡检：检查近期 SSH 失败/成功登录记录、sshd 安全配置、可疑进程和定时任务。',
  ),
];

List<CattySkill> resolveCattySkills({
  String query = '',
  List<CommandSnippet> snippets = const [],
}) {
  final all = <CattySkill>[
    ...builtInCattySkills,
    for (final snippet in snippets.take(12))
      if (snippet.command.trim().isNotEmpty)
        CattySkill(
          slug: 'snippet',
          title: snippet.label.trim().isEmpty ? snippet.command : snippet.label,
          description: snippet.command.trim(),
          prompt:
              '请解释或在需要时帮我执行以下命令，并分析结果：\n```bash\n${snippet.command.trim()}\n```',
          isSnippet: true,
        ),
  ];
  final q = query.trim().toLowerCase().replaceFirst(RegExp(r'^/'), '');
  if (q.isEmpty) return all;
  return all
      .where((s) =>
          s.slug.toLowerCase().contains(q) ||
          s.title.toLowerCase().contains(q) ||
          s.description.toLowerCase().contains(q))
      .toList(growable: false);
}
