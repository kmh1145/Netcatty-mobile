import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import '../localization/localized_widgets.dart';

import '../../infrastructure/ai/ai_provider_presets.dart';
import '../../infrastructure/ai/ai_service.dart';
import '../../infrastructure/ai/ai_workspace.dart';
import 'apple_controls.dart';

class AiProvidersPage extends StatefulWidget {
  const AiProvidersPage({super.key, required this.workspace});
  final AiWorkspace workspace;
  @override
  State<AiProvidersPage> createState() => _AiProvidersPageState();
}

class _AiProvidersPageState extends State<AiProvidersPage> {
  List<AiProviderProfile>? _profiles;
  String? _error;
  bool _saving = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final profiles = await widget.workspace.profiles();
      if (mounted) setState(() => _profiles = profiles);
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取服务商配置，请返回重试');
    }
  }

  Future<void> _save(List<AiProviderProfile> next) async {
    setState(() => _saving = true);
    try {
      await widget.workspace.saveProfiles(next);
      if (mounted) {
        setState(() {
          _profiles = next;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = '保存失败，请重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _edit([AiProviderProfile? profile]) async {
    final result = await Navigator.of(context).push<AiProviderProfile>(
        MaterialPageRoute(builder: (_) => _ProviderEditor(profile: profile)));
    if (result == null || !mounted) return;
    await _save([..._profiles!.where((p) => p.id != result.id), result]);
  }

  Future<void> _delete(AiProviderProfile profile) async {
    final confirm = await showAppleDialog<bool>(
        context: context,
        builder: (context) => AppleAlertDialog(
                title: const LText('删除服务商？'),
                destructive: true,
                content: Text(profile.name),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const LText('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const LText('删除'))
                ]));
    if (confirm == true && mounted) {
      await _save(_profiles!.where((p) => p.id != profile.id).toList());
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const LText('AI 服务商'), actions: [
        IconButton(
            onPressed: _profiles == null || _saving ? null : () => _edit(),
            tooltip: localized('添加服务商'),
            icon: const Icon(Icons.add))
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        const LText(
            '支持 OpenAI 兼容与 Anthropic Messages 接口。服务商及密钥仅保存在本机安全存储中，不修改或同步 PC 的 Agent 配置。'),
        if (_error != null)
          LText(_error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (_profiles == null || _saving) const LinearProgressIndicator(),
        for (final p in _profiles ?? <AiProviderProfile>[])
          ListTile(
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (p.apiFormat == 'anthropic') ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Anthropic',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSecondaryContainer,
                            ),
                      ),
                    ),
                  ],
                ],
              ),
              subtitle: LText('${p.endpoint}\n${p.models.length} 个模型'),
              onTap: _saving ? null : () => _edit(p),
              trailing: IconButton(
                  tooltip: localized('删除'),
                  onPressed: _saving ? null : () => _delete(p),
                  icon: const Icon(Icons.delete_outline))),
      ]));
}

class _ProviderEditor extends StatefulWidget {
  const _ProviderEditor({this.profile});
  final AiProviderProfile? profile;
  @override
  State<_ProviderEditor> createState() => _ProviderEditorState();
}

class _ProviderEditorState extends State<_ProviderEditor> {
  final _name = TextEditingController(),
      _endpoint = TextEditingController(),
      _key = TextEditingController(),
      _models = TextEditingController();
  bool _json = false, _reasoning = true, _busy = false, _testing = false;
  String _apiFormat = 'openai';
  String? _error;
  String? _testResult;
  bool _testOk = false;

  @override
  void initState() {
    super.initState();
    final p = widget.profile;
    _name.text = p?.name ?? '';
    _endpoint.text = p?.endpoint ?? 'https://';
    _key.text = p?.apiKey ?? '';
    _models.text = p?.models.join('\n') ?? '';
    _json = p?.jsonMode ?? false;
    _reasoning = p?.reasoning ?? true;
    _apiFormat = normalizeAiApiFormat(p?.apiFormat, endpoint: _endpoint.text);
  }

  @override
  void dispose() {
    for (final c in [_name, _endpoint, _key, _models]) {
      c.dispose();
    }
    super.dispose();
  }

  void _applyPreset(AiProviderPreset preset) {
    setState(() {
      _name.text = preset.name;
      _endpoint.text = preset.endpoint;
      _models.text = preset.defaultModels.join('\n');
      _apiFormat = preset.apiFormat;
      _reasoning = preset.supportsReasoning;
      if (preset.apiFormat == 'anthropic') _json = false;
      _error = null;
      _testResult = null;
    });
  }

  List<String> _parsedModels() => _models.text
      .split(RegExp(r'[\n,]'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList();

  Future<void> _fetch() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final service = AiService();
    try {
      final models = await service.fetchModels(
        endpoint: _endpoint.text,
        apiKey: _key.text,
        apiFormat: _apiFormat,
      );
      if (mounted) setState(() => _models.text = models.join('\n'));
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      service.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testConnection() async {
    final models = _parsedModels();
    if (models.isEmpty) {
      setState(() {
        _testOk = false;
        _testResult = '请先填写至少一个模型名称';
      });
      return;
    }
    setState(() {
      _testing = true;
      _testResult = null;
      _error = null;
    });
    final service = AiService(requestTimeout: const Duration(seconds: 25));
    try {
      final res = await service.testConnection(
        endpoint: _endpoint.text,
        apiKey: _key.text,
        model: models.first,
        apiFormat: _apiFormat,
      );
      if (!mounted) return;
      setState(() {
        _testOk = true;
        _testResult = '连接成功 · ${res.latency.inMilliseconds} ms · ${res.model}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testOk = false;
        _testResult = '$e';
      });
    } finally {
      service.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  void _save() {
    final uri = Uri.tryParse(_endpoint.text.trim());
    final models = _parsedModels();
    if (_name.text.trim().isEmpty ||
        uri == null ||
        !['https', 'http'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        models.isEmpty) {
      setState(() => _error = '请填写名称、有效 API 地址（不含账号、查询参数）和至少一个模型');
      return;
    }
    Navigator.pop(
        context,
        AiProviderProfile(
          id: widget.profile?.id ?? const Uuid().v4(),
          name: _name.text.trim(),
          endpoint: _endpoint.text.trim(),
          apiKey: _key.text.trim(),
          models: models,
          jsonMode: _json,
          reasoning: _reasoning,
          apiFormat: _apiFormat,
          favoriteModels: widget.profile?.favoriteModels ?? const [],
        ));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final locked = _busy || _testing;
    return Scaffold(
      appBar: AppBar(title: const LText('服务商配置'), actions: [
        TextButton(onPressed: locked ? null : _save, child: const LText('保存'))
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        LText(
          '快速预设',
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 36,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: aiProviderPresets.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final preset = aiProviderPresets[index];
              final selected = _endpoint.text.trim() == preset.endpoint;
              return ActionChip(
                key: ValueKey('provider-preset-${preset.id}'),
                avatar: selected
                    ? Icon(Icons.check, size: 15, color: colors.primary)
                    : null,
                label: Text(preset.name),
                visualDensity: VisualDensity.compact,
                onPressed: locked ? null : () => _applyPreset(preset),
              );
            },
          ),
        ),
        const SizedBox(height: 20),
        TextField(
            key: const ValueKey('provider-name'),
            controller: _name,
            decoration: LInputDecoration(labelText: '名称')),
        const SizedBox(height: 24),
        TextField(
            key: const ValueKey('provider-endpoint'),
            controller: _endpoint,
            decoration: LInputDecoration(labelText: 'API 地址（通常以 /v1 结尾）')),
        const SizedBox(height: 24),
        TextField(
            key: const ValueKey('provider-key'),
            controller: _key,
            obscureText: true,
            decoration: LInputDecoration(labelText: 'API Key（无鉴权接口可留空）')),
        const SizedBox(height: 20),
        LText(
          '接口协议',
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<String>(
            key: const ValueKey('provider-api-format'),
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: 'openai',
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('OpenAI'),
                ),
              ),
              ButtonSegment(
                value: 'anthropic',
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('Anthropic'),
                ),
              ),
            ],
            selected: {_apiFormat},
            onSelectionChanged: locked
                ? null
                : (selection) => setState(() {
                      _apiFormat = selection.first;
                      if (_apiFormat == 'anthropic') _json = false;
                    }),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 42,
                child: OutlinedButton.icon(
                  key: const ValueKey('provider-test-connection'),
                  onPressed: locked ? null : _testConnection,
                  icon: _testing
                      ? const SizedBox.square(
                          dimension: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.network_check_outlined, size: 18),
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: LText(_testing ? '测试中…' : '测试连接'),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SizedBox(
                height: 42,
                child: OutlinedButton.icon(
                  onPressed: locked ? null : _fetch,
                  icon: _busy
                      ? const SizedBox.square(
                          dimension: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download_outlined, size: 18),
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: LText(_busy ? '正在拉取…' : '自动拉取模型'),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (_testResult != null) ...[
          const SizedBox(height: 12),
          Container(
            key: const ValueKey('provider-test-result'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: _testOk
                  ? const Color(0xff2e9e5b).withValues(alpha: 0.12)
                  : colors.errorContainer,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _testOk
                    ? const Color(0xff2e9e5b).withValues(alpha: 0.4)
                    : colors.error.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  _testOk ? Icons.check_circle_outline : Icons.error_outline,
                  size: 18,
                  color: _testOk ? const Color(0xff2e9e5b) : colors.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    localized(_testResult!),
                    style: TextStyle(
                      fontSize: 13,
                      color:
                          _testOk ? colors.onSurface : colors.onErrorContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 24),
        TextField(
            key: const ValueKey('provider-models'),
            controller: _models,
            minLines: 1,
            maxLines: null,
            keyboardType: TextInputType.multiline,
            decoration: LInputDecoration(labelText: '模型列表（每行一个）')),
        const SizedBox(height: 20),
        if (_apiFormat == 'openai')
          AppleSwitchListTile(
              title: const LText('发送 JSON 模式参数'),
              subtitle: const LText('默认关闭；仍会通过提示词请求结构化命令'),
              value: _json,
              onChanged: (v) => setState(() => _json = v)),
        AppleSwitchListTile(
            title: const LText('发送思考强度参数'),
            subtitle: const LText('不支持 reasoning_effort 的模型请关闭'),
            value: _reasoning,
            onChanged: (v) => setState(() => _reasoning = v)),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: LText(_error!, style: TextStyle(color: colors.error)),
          ),
      ]),
    );
  }
}
