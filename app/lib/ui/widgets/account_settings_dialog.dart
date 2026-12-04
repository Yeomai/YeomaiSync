import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../sync/sync_controller.dart';

class AccountSettingsDialog extends ConsumerStatefulWidget {
  const AccountSettingsDialog({super.key});

  @override
  ConsumerState<AccountSettingsDialog> createState() =>
      _AccountSettingsDialogState();
}

class _AccountSettingsDialogState extends ConsumerState<AccountSettingsDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _username;
  late final TextEditingController _deviceName;
  final _currentPassword = TextEditingController();
  final _newPassword = TextEditingController();
  final _confirmPassword = TextEditingController();
  bool _saving = false;
  String? _error;
  late final String _originalUsername;
  late final String _originalDeviceName;

  bool get _accountChanged =>
      _username.text.trim() != _originalUsername ||
      _newPassword.text.isNotEmpty;

  @override
  void initState() {
    super.initState();
    final state = ref.read(syncControllerProvider);
    _originalUsername = state.username ?? '';
    _originalDeviceName = state.currentDeviceName ?? '';
    _username = TextEditingController(text: _originalUsername);
    _deviceName = TextEditingController(text: _originalDeviceName);
  }

  @override
  void dispose() {
    _username.dispose();
    _deviceName.dispose();
    _currentPassword.dispose();
    _newPassword.dispose();
    _confirmPassword.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false) || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final controller = ref.read(syncControllerProvider.notifier);
    if (_accountChanged) {
      final error = await controller.updateAccount(
          currentPassword: _currentPassword.text,
          username: _username.text,
          newPassword: _newPassword.text,
        );
      if (!mounted) return;
      if (error != null) {
        setState(() {
          _saving = false;
          _error = error;
        });
        return;
      }
    }
    if (_deviceName.text.trim() != _originalDeviceName) {
      final error = await controller.updateDeviceName(_deviceName.text);
      if (!mounted) return;
      if (error != null) {
        setState(() {
          _saving = false;
          _error = error;
        });
        return;
      }
    }
    if (!mounted) return;
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('修改个人信息'),
      content: SizedBox(
        width: 390,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _deviceName,
                  decoration: const InputDecoration(labelText: '修改当前设备名称'),
                  validator: (value) {
                    final text = (value ?? '').trim();
                    if (text.isEmpty) return '请输入设备名称';
                    return text.length > 100 ? '设备名称不能超过 100 个字符' : null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _username,
                  decoration: const InputDecoration(labelText: '新用户名'),
                  validator: (value) =>
                      (value ?? '').trim().isEmpty ? '请输入用户名' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _currentPassword,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '当前密码'),
                  validator: (value) => _accountChanged && (value ?? '').isEmpty
                      ? '修改用户名或密码时请输入当前密码'
                      : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _newPassword,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: '新密码',
                    helperText: '留空表示不修改，至少 8 个字符',
                  ),
                  validator: (value) {
                    final text = value ?? '';
                    return text.isNotEmpty && text.length < 8
                        ? '新密码至少需要 8 个字符'
                        : null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _confirmPassword,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '确认新密码'),
                  validator: (value) =>
                      _newPassword.text.isNotEmpty && value != _newPassword.text
                      ? '两次输入的新密码不一致'
                      : null,
                  onFieldSubmitted: (_) => _save(),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: TextStyle(color: scheme.error)),
                ],
                const SizedBox(height: 12),
                Text(
                  '设备名称会用于设备列表和局域网发送；修改用户名或密码后，其他设备会被退出登录。',
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '保存中' : '保存'),
        ),
      ],
    );
  }
}
