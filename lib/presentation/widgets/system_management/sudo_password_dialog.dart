import 'package:flutter/material.dart';

import '../apple_controls.dart';
import '../../localization/localized_widgets.dart';

/// Prompts the user for their remote `sudo` password when privilege escalation
/// requires interactive authentication.
Future<String?> showSystemSudoPasswordDialog(
  BuildContext context, {
  required String message,
}) =>
    showAppleDialog<String>(
      context: context,
      builder: (_) => _SystemSudoPasswordDialog(message: message),
    );

class _SystemSudoPasswordDialog extends StatefulWidget {
  const _SystemSudoPasswordDialog({required this.message});

  final String message;

  @override
  State<_SystemSudoPasswordDialog> createState() =>
      _SystemSudoPasswordDialogState();
}

class _SystemSudoPasswordDialogState extends State<_SystemSudoPasswordDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_controller.text.isNotEmpty) {
      Navigator.pop(context, _controller.text);
    }
  }

  @override
  Widget build(BuildContext context) => AppleAlertDialog(
        icon: const Icon(Icons.lock_outline),
        title: const LText('需要 sudo 权限'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LText(widget.message),
              const SizedBox(height: 12),
              TextField(
                controller: _controller,
                obscureText: _obscure,
                autofocus: true,
                onSubmitted: (_) => _submit(),
                decoration: LInputDecoration(
                  labelText: 'sudo 密码',
                  suffixIcon: IconButton(
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const LText('取消'),
          ),
          FilledButton(
            onPressed: _submit,
            child: const LText('继续'),
          ),
        ],
      );
}
