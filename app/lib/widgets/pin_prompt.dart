import 'package:flutter/material.dart';

import 'cancel_button.dart';
import 'dialog_keyboard.dart';
import 'package:flutter/services.dart';

import '../data/app_lock.dart';
import '../data/local_database.dart';
import '../l10n/app_localizations.dart';

/// 弹一个「输入锁屏码」对话框：校验通过返回该码，取消返回 null。
///
/// 用途：**新增空间**。新增空间要把新凭证写进**加密锁包**（`addSpace` 必须给 pin），
/// 而弹层/聊天页都刻意不持有 pin（PIN 只存在于锁屏页/启动门/向导）。
/// 所以这一步要用户现输一次——顺带也是一道合理的确认（往锁屏保护的身份里加东西）。
///
/// 校验走 `AppLockService.unlock`：与锁屏同一套 **Argon2id + 防爆破**（连错 5 次锁 30 秒），
/// 不另造一套。
Future<String?> promptLockCode(
  BuildContext context, {
  required LocalDatabase db,
  String? title,
  String? hint,
}) async {
  if (!context.mounted) return null;
  final l10n = AppLocalizations.of(context)!;
  return showEscDialog<String>(
    context: context,
    // 含输入框：禁误触关闭（点外面/系统返回都不行），必须点按钮（老板 2026-10-15）
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        // Esc/系统返回 = 取消（老板 2026-11-26），同其余 PopScope 弹窗
        if (!didPop) Navigator.of(ctx).pop(null);
      },
      child: _LockCodeDialog(
        db: db,
        title: title ?? l10n.promptLockCodeTitle,
        hint: hint ?? l10n.promptLockCodeHint,
      ),
    ),
  );
}

class _LockCodeDialog extends StatefulWidget {
  const _LockCodeDialog({required this.db, required this.title, required this.hint});

  final LocalDatabase db;
  final String title;
  final String hint;

  @override
  State<_LockCodeDialog> createState() => _LockCodeDialogState();
}

class _LockCodeDialogState extends State<_LockCodeDialog> {
  final _ctrl = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context)!;
    if (_busy) return;
    final pin = _ctrl.text;
    if (pin.isEmpty) {
      setState(() => _error = l10n.verifyPinRequired);
      return;
    }
    // 位数不足立刻失败，不跑 Argon2id（与解锁页同款）：最低 6 位是公开规则，
    // 短 PIN 不可能正确，不计失败次数不降低安全性；文案沿用错误提示不暴露
    // 位数差异；无计算故不进 _busy。
    if (pin.length < AppLockService.pinMinLength) {
      setState(() => _error = l10n.verifyPinWrong);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    // Argon2id 已移入后台 isolate（passphrase_crypto.derivePassphraseKey），
    // UI 不再冻结，反馈帧由框架正常渲染，无需等帧。
    try {
      // 校验用 unlockVault 而非 unlock：后者还要求 Vault 里有可用空间——解绑
      // 最后一个空间后 Vault 为空，PIN 再对也会抛"Vault 里没有可用空间"，
      // 被下面的分支显示成"锁屏码错误"（2026-12-10 实测）。
      await AppLockService(widget.db).unlockVault(pin);
      if (!mounted) return;
      Navigator.of(context).pop(pin);
    } on AppLockLockedException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = l10n.lockPageTooManyAttempts(e.remainingSeconds);
      });
    } on AppLockException {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = l10n.verifyPinWrong;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = l10n.setPinDialogSetupFailed('$e');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      // 标题居中（老板 2026-09-25：弹窗标题一律居中，不居左）
      title: Center(child: Text(widget.title)),
      // 标题→备注 4 / 备注→内容 14（参考底部弹层的节奏；老板 2026-10-15）
      contentPadding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.hint,
            style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _ctrl,
            obscureText: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            autofocus: true,
            decoration: InputDecoration(
              hintText: l10n.resetEntrancePinLabel,
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 13)),
          ],
        ],
      ),
      actions: [
        CancelButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          style: dialogKeyboardFocusStyle(grayButtonStyle()),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          style: dialogKeyboardFocusStyle(FilledButton.styleFrom()),
          child: Text(l10n.confirm),
        ),
      ],
    );
  }
}
