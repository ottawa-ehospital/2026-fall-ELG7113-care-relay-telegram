import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../services/api_client.dart';
import '../services/app_state.dart';
import '../theme.dart';

/// Shown only when the app could not reach the built-in backend at launch (config.dart), e.g. without internet:
/// filled in with the built-in address and code, to try again (or to use another backend).
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key});
  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _url = TextEditingController(text: kBackendUrl);
  final _code = TextEditingController(text: kAccessCode);
  bool _showCode = false;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _url.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<AppState>().connect(_url.text, _code.text);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.status == 401 ? 'Wrong access code. Ask whoever runs the backend for it.' : '$e');
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not reach the backend at ${_url.text}. Check the address and your internet connection.\n\n$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Icon(Icons.monitor_heart, size: 56, color: AppColors.accent),
              const SizedBox(height: 12),
              const Text('Surgical AI Assistant', textAlign: TextAlign.center, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text('Your AI assistant for Telegram: it reads, sends and keeps notes for you.\nPrototype',
                  textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted)),
              const SizedBox(height: 28),
              TextField(controller: _url, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Backend address'), onSubmitted: (_) => _connect()),
              const SizedBox(height: 12),
              TextField(
                controller: _code,
                obscureText: !_showCode,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: 'Access code',
                  helperText: 'From whoever runs the backend. Leave empty for a backend on this computer.',
                  suffixIcon: IconButton(
                    tooltip: _showCode ? 'Hide' : 'Show',
                    icon: Icon(_showCode ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _showCode = !_showCode),
                  ),
                ),
                onSubmitted: (_) => _connect(),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _busy ? null : _connect,
                icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.link),
                label: const Text('Connect'),
              ),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 16), child: Text(_error!, style: TextStyle(color: AppColors.alarm))),
            ]),
          ),
        ),
      ),
    );
  }
}
