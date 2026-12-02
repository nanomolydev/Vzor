import 'dart:convert';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/account.dart';
import 'widgets.dart';

/// Lets the user keep sync on the shared Vzor server or move it to their own free Supabase project.
class ServerScreen extends StatefulWidget {
  const ServerScreen({super.key});

  @override
  State<ServerScreen> createState() => _ServerScreenState();
}

class _ServerScreenState extends State<ServerScreen> {
  static const guide = 'https://github.com/nanomolydev/vzor/blob/main/supabase/README.md';

  late final _url = TextEditingController(text: Supabase.isCustom ? Supabase.url : '');
  late final _key = TextEditingController(text: Supabase.isCustom ? Supabase.anonKey : '');
  bool _busy = false;
  String? _error;

  Future<bool> _confirm(String text) async =>
      await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('Сменить сервер?'),
          content: Text(text),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Отмена')),
            TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Сменить')),
          ],
        ),
      ) ??
      false;

  static const _note =
      'Ты выйдешь из аккаунта. «Моё» и история на этом устройстве останутся и загрузятся на новый сервер, '
      'когда ты войдёшь там. Аккаунт на новом сервере создаётся заново.';

  Future<void> _connect() async {
    final url = Supabase.normalize(_url.text);
    final key = _key.text.trim();
    if (url == null || key.isEmpty) {
      setState(() => _error = 'Вставь адрес проекта и ключ');
      return;
    }
    if (_isSecret(key)) {
      setState(() => _error = 'Это секретный ключ, его нельзя хранить в приложении. Нужен publishable (anon).');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final problem = await Supabase.probe(url, key);
    if (!mounted) return;
    setState(() => _busy = false);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    if (Account.shared.session != null && !await _confirm(_note)) return;
    await Supabase.use(url, key);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Свой сервер подключён. Войди или создай аккаунт.')));
    Navigator.pop(context);
  }

  static bool _isSecret(String key) {
    if (key.startsWith('sb_secret_')) return true;
    final parts = key.split('.');
    if (parts.length != 3) return false;
    try {
      return utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))).contains('service_role');
    } catch (_) {
      return false;
    }
  }

  Future<void> _reset() async {
    if (Account.shared.session != null && !await _confirm(_note)) return;
    await Supabase.use(null, null);
    if (!mounted) return;
    Navigator.pop(context);
  }

  Future<void> _paste(TextEditingController c) async {
    final t = (await Clipboard.getData('text/plain'))?.text;
    if (t != null) setState(() => c.text = t.trim());
  }

  Widget _field(TextEditingController c, String label, String hint) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          autocorrect: false,
          enableSuggestions: false,
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            filled: true,
            fillColor: AppColors.card,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
            suffixIcon: IconButton(icon: const Icon(CupertinoIcons.doc_on_clipboard, size: 18), onPressed: () => _paste(c)),
          ),
        ),
      );

  Future<void> _copySql() async {
    final sql = await rootBundle.loadString('assets/setup.sql');
    await Clipboard.setData(ClipboardData(text: sql));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('SQL скопирован')));
  }

  Widget _step(String n, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: AppColors.accent.withValues(alpha: 0.2), shape: BoxShape.circle),
            child: Text(n, style: const TextStyle(color: AppColors.accent, fontSize: 12, fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(color: AppColors.secondary, fontSize: 13, height: 1.35))),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final custom = Supabase.isCustom;
    return Scaffold(
      appBar: AppBar(title: const Text('Сервер синхронизации')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            Icon(custom ? CupertinoIcons.lock_shield_fill : CupertinoIcons.cloud_fill,
                color: custom ? Colors.green : AppColors.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(custom ? 'Свой сервер' : 'Общий сервер Vzor', style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(
                  custom
                      ? Uri.parse(Supabase.url).host
                      : 'Бесплатный и общий для всех. Если он загружен, синхронизация встаёт в очередь и идёт реже.',
                  style: const TextStyle(color: AppColors.secondary, fontSize: 12),
                ),
              ]),
            ),
          ]),
        ),
        if (custom) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: _reset,
            icon: const Icon(CupertinoIcons.arrow_uturn_left, size: 16),
            label: const Text('Вернуться на общий сервер'),
          ),
        ],
        const SizedBox(height: 20),
        const Text('СВОЙ SUPABASE', style: TextStyle(color: AppColors.secondary, fontSize: 12, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        const Text('Бесплатный проект Supabase: синхронизация мгновенная и не зависит от нагрузки на общий сервер, данные хранятся только у тебя.',
            style: TextStyle(fontSize: 13, height: 1.35)),
        const SizedBox(height: 14),
        _step('1', 'Создай проект на supabase.com (бесплатно).'),
        _step('2', 'Нажми «Скопировать SQL» ниже, открой в проекте SQL Editor, вставь и нажми Run.'),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _copySql,
            icon: const Icon(CupertinoIcons.doc_on_clipboard, size: 16),
            label: const Text('Скопировать SQL'),
          ),
        ),
        _step('3', 'Settings → API Keys: скопируй адрес проекта и publishable (anon) ключ. Секретный ключ не нужен и вставлять его нельзя.'),
        TextButton.icon(
          onPressed: () => launchUrl(Uri.parse(guide), mode: LaunchMode.externalApplication),
          icon: const Icon(CupertinoIcons.book, size: 16),
          label: const Text('Подробная инструкция'),
        ),
        const SizedBox(height: 8),
        _field(_url, 'Адрес проекта', 'https://xxxx.supabase.co'),
        _field(_key, 'Publishable (anon) ключ', 'sb_publishable_… или eyJ…'),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 13)),
          ),
        FilledButton(
          onPressed: _busy ? null : _connect,
          style: FilledButton.styleFrom(
              backgroundColor: AppColors.accent, minimumSize: const Size.fromHeight(48),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
          child: _busy
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : Text(custom ? 'Проверить и переподключить' : 'Проверить и подключить'),
        ),
      ]),
    );
  }
}
