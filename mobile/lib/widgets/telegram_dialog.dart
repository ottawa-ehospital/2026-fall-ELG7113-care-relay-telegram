import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/models.dart';
import '../services/app_state.dart';
import '../theme.dart';

/// Connect Telegram: anyone logs in to their own Telegram account from the app, two ways:
/// - QR code: scan it in Telegram on the phone (Settings > Devices > Link Desktop Device). No code to wait for.
/// - Code: phone number, then the code Telegram sends (in the Telegram app, or by SMS / email / call).
/// Then the two-step verification password, if the account has one.
Future<void> showTelegramDialog(BuildContext context) => showDialog(context: context, builder: (_) => const TelegramDialog());

class TelegramDialog extends StatefulWidget {
  const TelegramDialog({super.key});
  @override
  State<TelegramDialog> createState() => _TelegramDialogState();
}

class _TelegramDialogState extends State<TelegramDialog> {
  TelegramSetup? _setup;
  String? _error;
  bool _busy = false, _changeApi = false, _relogin = false;
  Timer? _qrPoll;
  final _apiId = TextEditingController(), _apiHash = TextEditingController(), _phone = TextEditingController(text: '+');
  final _code = TextEditingController(), _password = TextEditingController();

  AppState get _s => context.read<AppState>();

  @override
  void initState() {
    super.initState();
    _run(() => _s.api!.telegramSetup());
  }

  @override
  void dispose() {
    _qrPoll?.cancel();
    for (final c in [_apiId, _apiHash, _phone, _code, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<TelegramSetup> Function() call) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      _show(await call());
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Show a new state; while a QR code is waiting to be scanned, keep asking the backend (the code renews itself).
  void _show(TelegramSetup st) {
    if (!mounted) return;
    setState(() => _setup = st);
    if (st.step == 'qr_waiting') {
      _qrPoll ??= Timer.periodic(const Duration(seconds: 2), (_) async {
        try {
          _show(await _s.api!.telegramSetup());
        } catch (_) {}
      });
    } else {
      _qrPoll?.cancel();
      _qrPoll = null;
    }
    if (st.step == 'idle' && st.loggedIn && !st.connected && st.error == null) _waitForConnection();
  }

  bool _waiting = false;

  /// Right after logging in, the backend connects in the background: wait a moment for "Connected as ...".
  Future<void> _waitForConnection() async {
    if (_waiting) return;
    _waiting = true;
    try {
      for (var i = 0; i < 15 && mounted; i++) {
        await Future.delayed(const Duration(seconds: 1));
        final st = await _s.api!.telegramSetup();
        if (!mounted) return;
        setState(() => _setup = st);
        if (st.connected || st.error != null) break;
      }
      _relogin = false;
      await _s.refreshStatus();
    } catch (_) {
    } finally {
      _waiting = false;
    }
  }

  /// The API id and hash typed in the dialog, when they are needed. Null (and an error shown) if incomplete.
  ({int? id, String? hash})? _apiArgs() {
    final needApi = !(_setup?.hasApiCredentials ?? false) || _changeApi;
    if (!needApi) return (id: null, hash: null);
    final id = int.tryParse(_apiId.text.trim());
    if (id == null || _apiHash.text.trim().isEmpty) {
      setState(() => _error = 'Enter the API id (a number) and the API hash from my.telegram.org.');
      return null;
    }
    return (id: id, hash: _apiHash.text.trim());
  }

  void _sendCode() {
    final api = _apiArgs();
    if (api != null) _run(() => _s.api!.telegramStart(_phone.text.trim(), apiId: api.id, apiHash: api.hash));
  }

  void _startQr() {
    final api = _apiArgs();
    if (api != null) _run(() => _s.api!.telegramQr(apiId: api.id, apiHash: api.hash));
  }

  /// Telegram is on this same phone: get a temporary link that shows the QR code in any other browser.
  void _startQrLink() {
    final api = _apiArgs();
    if (api != null) _run(() => _s.api!.telegramQrLink(apiId: api.id, apiHash: api.hash));
  }

  Widget _linkBox(String link) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppColors.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Open this link on another phone, tablet or computer:', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          SelectableText(link, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link));
                if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Link copied')));
              },
              icon: const Icon(Icons.copy, size: 18),
              label: const Text('Copy link'),
            ),
          ),
          Text('It shows the QR code. Scan it with Telegram on this phone: Settings > Devices > Link Desktop Device. '
              'The link works for 10 minutes; this dialog updates by itself once you are logged in.', style: _muted),
        ]),
      );

  Future<void> _logout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log out of Telegram?'),
        content: const Text('The assistant stops using this Telegram account and the login is ended on Telegram\'s side. '
            'Your conversation and contacts in this app are deleted, so the next person who logs in here starts empty. '
            'Nothing in your Telegram account itself is deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Log out')),
        ],
      ),
    );
    if (ok == true) {
      await _run(() => _s.api!.telegramLogout());
      await _s.refreshStatus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = _setup;
    return AlertDialog(
      title: Row(children: [Icon(Icons.send, color: AppColors.spo2), SizedBox(width: 10), Text('Telegram account')]),
      content: SizedBox(
        width: 460,
        child: st == null
            ? const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  ..._body(st),
                  if (_error != null || st.loginError != null)
                    Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error ?? st.loginError!, style: TextStyle(color: AppColors.alarm))),
                ]),
              ),
      ),
      actions: _actions(st),
    );
  }

  static TextStyle get _muted => TextStyle(color: AppColors.muted, fontSize: 13, height: 1.4);

  /// Where each person gets their own API id and API hash.
  Future<void> _openTelegramApps() async {
    bool opened = false;
    try {
      opened = await launchUrl(Uri.parse('https://my.telegram.org/apps'), mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!opened && mounted) setState(() => _error = 'Could not open the browser. Go to my.telegram.org/apps yourself.');
  }

  List<Widget> _body(TelegramSetup st) {
    if (st.step == 'qr_waiting' && st.qrLink != null) {
      return [_linkBox(st.qrLink!)];
    }
    if (st.step == 'qr_waiting') {
      return [
        const Text('Scan this code with Telegram on your phone:', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text('1. Open Telegram on your phone\n2. Settings > Devices > Link Desktop Device\n3. Point the camera at this code', style: _muted),
        const SizedBox(height: 14),
        Center(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
            child: st.qrUrl == null
                ? const SizedBox(width: 220, height: 220, child: Center(child: CircularProgressIndicator()))
                : QrImageView(data: st.qrUrl!, size: 220, backgroundColor: Colors.white),
          ),
        ),
        const SizedBox(height: 10),
        Text('The code renews itself every 30 seconds.', textAlign: TextAlign.center, style: _muted),
        const SizedBox(height: 14),
        const Text('Telegram is on this same phone?', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text('A phone cannot scan its own screen. Show the code on another screen instead:', style: _muted),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: _busy ? null : _startQrLink,
          icon: const Icon(Icons.screen_share_outlined, size: 18),
          label: const Text('Show it on another screen'),
        ),
      ];
    }
    if (st.step == 'code_sent') {
      return [
        Text('Telegram sent the login code for ${st.phoneHint ?? 'your number'} ${st.codeDelivery ?? 'to your Telegram app'}.', style: _muted),
        if (st.resendLabel != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : () => _run(() => _s.api!.telegramResend()),
              icon: const Icon(Icons.sms_outlined, size: 18),
              label: Text('No code? ${st.resendLabel}'),
            ),
          ),
        const SizedBox(height: 8),
        TextField(controller: _code, autofocus: true, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Login code'),
            onSubmitted: (_) => _run(() => _s.api!.telegramCode(_code.text))),
        const SizedBox(height: 8),
        Text('Each new request cancels the previous code, so do not tap Send code again: look in the "Telegram" chat. '
            'Type the code here; do not forward it or paste it into any chat, or Telegram blocks the login. '
            'Still nothing? Tap Start over and use the QR code (with "Show the QR code on another screen" if Telegram is on this phone).',
            style: _muted),
      ];
    }
    if (st.step == 'password_needed') {
      return [
        Text('Your account has two-step verification. Enter that password (the one you set in Telegram, not a code).', style: _muted),
        const SizedBox(height: 12),
        TextField(controller: _password, autofocus: true, obscureText: true, decoration: const InputDecoration(labelText: 'Two-step verification password'),
            onSubmitted: (_) => _run(() => _s.api!.telegramPassword(_password.text))),
      ];
    }
    if (st.loggedIn && !_relogin) {
      return [
        if (st.connected)
          Row(children: [
            Icon(Icons.check_circle, color: AppColors.ok),
            const SizedBox(width: 8),
            Expanded(child: Text('Connected as ${st.account ?? 'your account'}', style: const TextStyle(fontWeight: FontWeight.w600))),
          ])
        else if (st.error != null)
          Text(st.error!, style: TextStyle(color: AppColors.warn))
        else
          const Row(children: [
            SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 8),
            Text('Connecting…'),
          ]),
        const SizedBox(height: 10),
        Text('The assistant sends from this account when you ask it to, and shows replies from the people you message. '
            'It appears in Telegram under Settings > Devices as "Pixel 5". This login and your conversation are yours only.', style: _muted),
      ];
    }
    final needApi = !st.hasApiCredentials || _changeApi;
    return [
      Text('Log in with your own Telegram account. Nothing is posted and nobody is messaged.', style: _muted),
      const SizedBox(height: 12),
      if (needApi) ...[
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppColors.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Once only: your API id and API hash', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: _openTelegramApps,
              icon: const Icon(Icons.open_in_new, size: 18),
              label: const Text('Open my.telegram.org'),
            ),
            const SizedBox(height: 8),
            Text(
                '1. Log in there with your phone number; the code comes in your Telegram app.\n'
                '2. Tap "API development tools".\n'
                '3. First time only: fill in App title (e.g. Surgical Assistant) and Short name (e.g. surgassist), '
                'leave URL empty, Platform Desktop, then Create application.\n'
                '4. Copy "App api_id" and "App api_hash" into the two boxes below, then come back here.',
                style: _muted),
          ]),
        ),
        const SizedBox(height: 10),
        TextField(controller: _apiId, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'API id (a number)')),
        const SizedBox(height: 10),
        TextField(controller: _apiHash, decoration: const InputDecoration(labelText: 'API hash')),
        const SizedBox(height: 14),
      ] else
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(onPressed: () => setState(() => _changeApi = true), child: Text('API id ${st.apiId ?? ''} is set · use a different one')),
        ),
      FilledButton.tonalIcon(
        onPressed: _busy ? null : _startQr,
        icon: const Icon(Icons.qr_code_2),
        label: const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Text('Log in with QR code (recommended)')),
      ),
      const SizedBox(height: 4),
      Text('Scan it with Telegram on your phone. No code to wait for.', textAlign: TextAlign.center, style: _muted),
      TextButton.icon(
        onPressed: _busy ? null : _startQrLink,
        icon: const Icon(Icons.screen_share_outlined, size: 18),
        label: const Text('Telegram is on this phone? Show the QR code on another screen'),
      ),
      Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Row(children: [
          Expanded(child: Divider()),
          Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('or with a code', style: _muted)),
          Expanded(child: Divider()),
        ]),
      ),
      TextField(controller: _phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Phone number with country code (+1…, +46…)'),
          onSubmitted: (_) => _sendCode()),
    ];
  }

  List<Widget> _actions(TelegramSetup? st) {
    final spinner = _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : null;
    Widget primary(String label, VoidCallback onPressed) =>
        FilledButton.icon(onPressed: _busy ? null : onPressed, icon: spinner ?? const Icon(Icons.arrow_forward), label: Text(label));
    final close = TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'));
    final startOver = TextButton(onPressed: _busy ? null : () => _run(() => _s.api!.telegramCancel()), child: const Text('Start over'));
    if (st == null) return [close];
    if (st.step == 'qr_waiting') return [startOver, close];
    if (st.step == 'code_sent') return [startOver, primary('Log in', () => _run(() => _s.api!.telegramCode(_code.text)))];
    if (st.step == 'password_needed') return [startOver, primary('Log in', () => _run(() => _s.api!.telegramPassword(_password.text)))];
    if (st.loggedIn && !_relogin) {
      return [
        TextButton(onPressed: _busy ? null : _logout, child: Text('Log out', style: TextStyle(color: AppColors.alarm))),
        if (!st.connected && st.error != null) TextButton(onPressed: () => setState(() => _relogin = true), child: const Text('Log in again')),
        close,
      ];
    }
    return [close, primary('Send code', _sendCode)];
  }
}
