import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import '../../application/vault_controller.dart';
import '../../domain/models/host.dart';
import '../../infrastructure/ssh/host_connection_info_formatter.dart';
import '../../infrastructure/ssh/ssh_identity.dart';
import '../../infrastructure/ssh/ssh_key_generator.dart';
import '../localization/localized_widgets.dart';
import 'apple_controls.dart';
import 'ssh_auth_dialogs.dart';
import 'ssh_key_deploy_dialog.dart';

class KeychainSheet extends ConsumerWidget {
  const KeychainSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vault = ref.watch(vaultControllerProvider).data;
    final keys = vault?.keys ?? const <SshKeyProfile>[];
    return SafeArea(
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close),
          ),
          title: const LText('SSH 密钥'),
          actions: [
            IconButton(
              key: const ValueKey('keychain-generate'),
              tooltip: localized('生成新密钥'),
              onPressed: () => _generate(context, ref),
              icon: const Icon(Icons.vpn_key_outlined),
            ),
            IconButton(
              key: const ValueKey('keychain-import'),
              tooltip: localized('导入私钥'),
              onPressed: () => _import(context, ref),
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        body: keys.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FilledButton.icon(
                        onPressed: () => _generate(context, ref),
                        icon: const Icon(Icons.vpn_key_outlined),
                        label: const LText('生成新密钥'),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () => _import(context, ref),
                        icon: const Icon(Icons.key),
                        label: const LText('导入私钥'),
                      ),
                    ],
                  ),
                ),
              )
            : ListView.separated(
                padding: const EdgeInsets.all(12),
                itemCount: keys.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, index) {
                  final key = keys[index];
                  final baseType = key.keyType;
                  final missingMaterial = key.privateKey.trim().isEmpty;
                  final isReference = key.data['source'] == 'reference';
                  final isGenerated = key.data['source'] == 'generated';
                  return ListTile(
                    leading: CircleAvatar(
                      child: Icon(
                        isGenerated ? Icons.vpn_key_outlined : Icons.key,
                      ),
                    ),
                    title: LText(key.label),
                    subtitle: LText(
                      missingMaterial
                          ? (isReference
                              ? '$baseType · 仅桌面引用（无私钥内容）'
                              : '$baseType · 私钥内容为空')
                          : (key.fingerprint?.isNotEmpty == true
                              ? '$baseType · ${key.fingerprint}'
                              : baseType),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => _openDetail(context, ref, key),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!missingMaterial) ...[
                          IconButton(
                            key: ValueKey('key-export-private-${key.id}'),
                            tooltip: localized('导出私钥'),
                            onPressed: () =>
                                exportPrivateKeyToPhone(context, key),
                            icon: const Icon(Icons.download_outlined),
                          ),
                          IconButton(
                            tooltip: localized('部署公钥'),
                            onPressed: () => showDeployPublicKeyDialog(
                              context: context,
                              ref: ref,
                              initialKey: key,
                            ),
                            icon: const Icon(Icons.upload_file_outlined),
                          ),
                        ],
                        IconButton(
                          tooltip: localized('删除'),
                          onPressed: () => _confirmDelete(context, ref, key),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),
    );
  }

  Future<void> _generate(BuildContext context, WidgetRef ref) async {
    final created = await showAppleDialog<SshKeyProfile>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _GenerateSshKeyDialog(),
    );
    if (created == null) return;
    await ref.read(vaultControllerProvider.notifier).upsertKey(created);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: LText('已生成密钥「${created.label}」')),
    );
  }

  Future<void> _openDetail(
    BuildContext context,
    WidgetRef ref,
    SshKeyProfile key,
  ) =>
      showAppleBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => _KeyDetailSheet(keyProfile: key),
      );

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    SshKeyProfile key,
  ) async {
    final confirmed = await showAppleDialog<bool>(
          context: context,
          builder: (context) => AppleAlertDialog(
            icon: const Icon(Icons.delete_outline),
            title: const LText('删除密钥？'),
            destructive: true,
            content: LText('将从保险库中删除「${key.label}」，已绑定该密钥的主机将无法继续使用它认证。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const LText('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    await ref.read(vaultControllerProvider.notifier).deleteKey(key.id);
  }

  Future<void> _import(BuildContext context, WidgetRef ref) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.any,
      withData: true,
    );
    if (result == null) return;
    final file = result.files.single;
    final bytes = file.bytes ?? await File(file.path!).readAsBytes();
    final privateKey = utf8.decode(bytes);
    if (!privateKey.contains('PRIVATE KEY')) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: LText('所选文件不是受支持的私钥')));
      }
      return;
    }
    if (!context.mounted) return;
    final key = await showAppleDialog<SshKeyProfile>(
      context: context,
      builder: (context) => _ImportSshKeyDialog(
        initialLabel: file.name,
        privateKey: privateKey,
      ),
    );
    if (key != null) {
      await ref.read(vaultControllerProvider.notifier).upsertKey(key);
    }
  }
}

class _ImportSshKeyDialog extends StatefulWidget {
  const _ImportSshKeyDialog({
    required this.initialLabel,
    required this.privateKey,
  });

  final String initialLabel;
  final String privateKey;

  @override
  State<_ImportSshKeyDialog> createState() => _ImportSshKeyDialogState();
}

class _ImportSshKeyDialogState extends State<_ImportSshKeyDialog> {
  late final TextEditingController _label =
      TextEditingController(text: widget.initialLabel);
  final TextEditingController _passphrase = TextEditingController();

  @override
  void dispose() {
    _label.dispose();
    _passphrase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppleAlertDialog(
        title: const LText('导入 SSH 私钥'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _label,
              decoration: LInputDecoration(labelText: '名称'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _passphrase,
              obscureText: true,
              decoration: LInputDecoration(labelText: '口令（可选）'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: () {
              final passphraseText = _passphrase.text;
              Navigator.pop(
                context,
                SshKeyProfile({
                  'id': const Uuid().v4(),
                  'label': _label.text.trim(),
                  'type': detectPrivateKeyType(widget.privateKey) ??
                      'OpenSSH / PEM',
                  'privateKey': widget.privateKey,
                  // An empty optional field must not be persisted as '': the
                  // SSH client rejects any passphrase argument for a key that
                  // turns out to be unencrypted.
                  if (passphraseText.isNotEmpty) 'passphrase': passphraseText,
                  if (passphraseText.isNotEmpty) 'savePassphrase': true,
                  'source': 'imported',
                  'category': 'key',
                  'created': DateTime.now().millisecondsSinceEpoch,
                }),
              );
            },
            child: const LText('导入'),
          ),
        ],
      );
}

class _GenerateSshKeyDialog extends StatefulWidget {
  const _GenerateSshKeyDialog();

  @override
  State<_GenerateSshKeyDialog> createState() => _GenerateSshKeyDialogState();
}

class _GenerateSshKeyDialogState extends State<_GenerateSshKeyDialog> {
  SshKeyAlgorithm _algorithm = SshKeyAlgorithm.ed25519;
  final _nameController = TextEditingController(text: 'Netcatty Ed25519');
  final _commentController = TextEditingController(text: 'netcatty@mobile');
  final _passphraseController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _nameEdited = false;
  bool _obscurePassphrase = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _commentController.dispose();
    _passphraseController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  String _defaultNameFor(SshKeyAlgorithm algorithm) => switch (algorithm) {
        SshKeyAlgorithm.ed25519 => 'Netcatty Ed25519',
        SshKeyAlgorithm.rsa2048 => 'Netcatty RSA 2048',
        SshKeyAlgorithm.rsa4096 => 'Netcatty RSA 4096',
      };

  Future<void> _submit() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请输入密钥名称');
      return;
    }
    final passphrase = _passphraseController.text;
    final confirm = _confirmController.text;
    if (passphrase != confirm) {
      setState(() => _error = '两次输入的口令不一致');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final generated = await generateSshKeyPair(
        algorithm: _algorithm,
        comment: _commentController.text,
        passphrase: passphrase,
      );
      if (!mounted) return;
      final profile = SshKeyProfile({
        'id': const Uuid().v4(),
        'label': name,
        'type': generated.typeLabel,
        'keySize': generated.keySize,
        'privateKey': generated.privateKeyPem,
        'publicKey': generated.publicKey,
        'fingerprint': generated.fingerprint,
        if (generated.comment.isNotEmpty) 'comment': generated.comment,
        // Never persist an empty string passphrase.
        if (passphrase.isNotEmpty) 'passphrase': passphrase,
        if (passphrase.isNotEmpty) 'savePassphrase': true,
        'source': 'generated',
        'category': 'key',
        'created': DateTime.now().millisecondsSinceEpoch,
      });
      Navigator.pop(context, profile);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '生成密钥失败：$error';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AppleAlertDialog(
        icon: const Icon(Icons.vpn_key_outlined),
        title: const LText('生成新密钥'),
        maxWidth: 440,
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const LText('密钥算法',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              AppleSegmentedControl<SshKeyAlgorithm>(
                key: const ValueKey('keygen-algorithm-selector'),
                segments: const [
                  (SshKeyAlgorithm.ed25519, 'Ed25519（推荐）'),
                  (SshKeyAlgorithm.rsa2048, 'RSA 2048'),
                  (SshKeyAlgorithm.rsa4096, 'RSA 4096'),
                ],
                value: _algorithm,
                onChanged: _busy
                    ? (_) {}
                    : (next) => setState(() {
                          _algorithm = next;
                          if (!_nameEdited) {
                            _nameController.text = _defaultNameFor(next);
                          }
                        }),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('keygen-name-field'),
                controller: _nameController,
                enabled: !_busy,
                onChanged: (_) => _nameEdited = true,
                decoration: LInputDecoration(labelText: '密钥名称'),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('keygen-comment-field'),
                controller: _commentController,
                enabled: !_busy,
                autocorrect: false,
                decoration: LInputDecoration(
                  labelText: '注释（可选）',
                  hintText: '例如 user@device',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('keygen-passphrase-field'),
                controller: _passphraseController,
                enabled: !_busy,
                obscureText: _obscurePassphrase,
                autocorrect: false,
                enableSuggestions: false,
                decoration: LInputDecoration(
                  labelText: '私钥加密口令（可选）',
                  hintText: '留空则生成无口令私钥',
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscurePassphrase
                          ? Icons.visibility_outlined
                          : Icons.visibility_off,
                    ),
                    onPressed: () => setState(
                      () => _obscurePassphrase = !_obscurePassphrase,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('keygen-confirm-passphrase-field'),
                controller: _confirmController,
                enabled: !_busy,
                obscureText: _obscurePassphrase,
                autocorrect: false,
                enableSuggestions: false,
                decoration: LInputDecoration(labelText: '确认口令（可选）'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                LText(
                  _error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 13,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const LText('取消'),
          ),
          FilledButton(
            key: const ValueKey('keygen-submit'),
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const LText('生成'),
          ),
        ],
      );
}

class _KeyDetailSheet extends ConsumerStatefulWidget {
  const _KeyDetailSheet({required this.keyProfile});

  final SshKeyProfile keyProfile;

  @override
  ConsumerState<_KeyDetailSheet> createState() => _KeyDetailSheetState();
}

class _KeyDetailSheetState extends ConsumerState<_KeyDetailSheet> {
  String? _publicKey;
  String? _fingerprint;
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _publicKey = widget.keyProfile.publicKey?.trim().isNotEmpty == true
        ? widget.keyProfile.publicKey!.trim()
        : null;
    _fingerprint = widget.keyProfile.fingerprint?.trim().isNotEmpty == true
        ? widget.keyProfile.fingerprint!.trim()
        : (_publicKey == null ? null : computeSshKeyFingerprint(_publicKey!));
    if (_publicKey == null && widget.keyProfile.privateKey.trim().isNotEmpty) {
      _extractPublicKey();
    }
  }

  Future<void> _extractPublicKey({String? passphrase}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final pub = await extractPublicKeyFromProfile(
        widget.keyProfile,
        passphrase: passphrase,
      );
      if (!mounted) return;
      setState(() {
        _publicKey = pub;
        _fingerprint = computeSshKeyFingerprint(pub);
        _loading = false;
      });
    } on SshKeyException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _unlockAndExtract() async {
    final passphrase = await promptKeyPassphraseDialog(
      context: context,
      key: widget.keyProfile,
      retry: false,
    );
    if (passphrase == null || !mounted) return;
    await _extractPublicKey(passphrase: passphrase);
  }

  Future<void> _copyPublicKey() async {
    final pub = _publicKey;
    if (pub == null || pub.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: pub));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: LText('已复制公钥'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _sharePublicKey() async {
    final pub = _publicKey;
    if (pub == null || pub.isEmpty) return;
    final dir = await getTemporaryDirectory();
    final safeName = widget.keyProfile.label
        .replaceAll(RegExp(r'[^A-Za-z0-9_.-]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final fileName = '${safeName.isEmpty ? 'id_netcatty' : safeName}.pub';
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    await file.writeAsString('$pub\n');
    try {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(file.path)], title: fileName),
      );
    } finally {
      if (await file.exists()) {
        await file.delete().catchError((_) => file);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final key = widget.keyProfile;
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    backgroundColor: colors.primaryContainer,
                    foregroundColor: colors.onPrimaryContainer,
                    child: const Icon(Icons.vpn_key_outlined),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        LText(
                          key.label,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        LText(
                          key.keyType,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (_fingerprint != null && _fingerprint!.isNotEmpty) ...[
                const SizedBox(height: 14),
                const LText('SHA-256 指纹', style: TextStyle(fontSize: 12)),
                const SizedBox(height: 4),
                SelectableText(
                  _fingerprint!,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ],
              const SizedBox(height: 14),
              const LText('公钥（.pub）', style: TextStyle(fontSize: 12)),
              const SizedBox(height: 6),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_publicKey != null)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: 0.055),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: SelectableText(
                    _publicKey!,
                    style:
                        const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  ),
                )
              else ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.errorContainer.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: LText(_error ?? '无法提取公钥'),
                ),
                if (key.privateKey.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _unlockAndExtract,
                    icon: const Icon(Icons.lock_open_outlined),
                    label: const LText('输入口令提取公钥'),
                  ),
                ],
              ],
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('key-detail-copy-pub'),
                    onPressed: _publicKey == null ? null : _copyPublicKey,
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const LText('复制公钥'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('key-detail-share-pub'),
                    onPressed: _publicKey == null ? null : _sharePublicKey,
                    icon: const Icon(Icons.share_outlined, size: 18),
                    label: const LText('分享 .pub'),
                  ),
                  if (key.privateKey.trim().isNotEmpty)
                    OutlinedButton.icon(
                      key: const ValueKey('key-detail-export-private'),
                      onPressed: () => exportPrivateKeyToPhone(context, key),
                      icon: const Icon(Icons.download_outlined, size: 18),
                      label: const LText('导出私钥'),
                    ),
                  FilledButton.icon(
                    key: const ValueKey('key-detail-deploy'),
                    onPressed: _publicKey == null
                        ? null
                        : () => showDeployPublicKeyDialog(
                              context: context,
                              ref: ref,
                              initialKey: key,
                            ),
                    icon: const Icon(Icons.upload_file_outlined, size: 18),
                    label: const LText('部署到服务器'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Confirms and exports [key]'s private key file to phone storage (with share fallback).
Future<void> exportPrivateKeyToPhone(
  BuildContext context,
  SshKeyProfile key,
) async {
  final rawKey = key.privateKey.trim();
  if (rawKey.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: LText('该密钥仅包含桌面引用，没有可导出的本地私钥')),
    );
    return;
  }
  final confirmed = await showAppleDialog<bool>(
        context: context,
        builder: (dialogContext) => AppleAlertDialog(
          icon: const Icon(Icons.warning_amber_rounded),
          destructive: true,
          title: const LText('导出私钥？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const LText(
                '导出的私钥文件包含敏感凭据，请妥善保管，切勿上传到公开仓库或发给不可信对象。',
              ),
              if (key.passphrase?.isEmpty ?? true) ...[
                const SizedBox(height: 8),
                const LText('该私钥未设置加密口令，导出文件为明文私钥。'),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const LText('取消'),
            ),
            FilledButton(
              key: const ValueKey('key-confirm-export-private'),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const LText('确认导出'),
            ),
          ],
        ),
      ) ??
      false;
  if (!confirmed || !context.mounted) return;

  final fileName = suggestedPrivateKeyFileName(key);
  final normalized = '${rawKey.replaceAll('\r\n', '\n')}\n';
  final bytes = Uint8List.fromList(utf8.encode(normalized));
  try {
    final savedPath = await FilePicker.platform.saveFile(
      dialogTitle: localized('导出 SSH 私钥'),
      fileName: fileName,
      bytes: bytes,
    );
    if (!context.mounted) return;
    if (savedPath != null && savedPath.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: LText('已导出私钥：$fileName')),
      );
    }
  } catch (_) {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    await file.writeAsBytes(bytes, flush: true);
    try {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(file.path)], title: fileName),
      );
    } finally {
      if (await file.exists()) {
        await file.delete().catchError((_) => file);
      }
    }
  }
}
