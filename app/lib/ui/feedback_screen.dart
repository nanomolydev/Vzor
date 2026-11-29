import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../core/account.dart';
import '../core/feedback.dart';
import 'widgets.dart';

class FeedbackScreen extends StatefulWidget {
  const FeedbackScreen({super.key, required this.kind, this.context});
  final FeedbackKind kind;

  /// Prefilled details, e.g. which film failed in the player.
  final String? context;

  @override
  State<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends State<FeedbackScreen> {
  late final message = TextEditingController(text: widget.context == null ? '' : '${widget.context}\n\n');
  late final contact = TextEditingController(text: Account.shared.session?.email ?? '');
  late bool attach = widget.kind == FeedbackKind.bug;
  bool sending = false;
  String? error;

  Future<void> _send() async {
    if (message.text.trim().length < 3) {
      setState(() => error = 'Напиши хотя бы пару слов');
      return;
    }
    setState(() {
      sending = true;
      error = null;
    });
    try {
      await FeedbackSender.send(kind: widget.kind, message: message.text, contact: contact.text, attachDiagnostics: attach);
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Спасибо! Сообщение отправлено')));
    } catch (e) {
      if (mounted) {
        setState(() {
          error = '$e'.replaceFirst('Exception: ', '');
          sending = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bug = widget.kind == FeedbackKind.bug;
    return Scaffold(
      appBar: AppBar(
        title: Text(bug ? 'Проблема' : 'Идея', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        actions: [
          TextButton(onPressed: sending ? null : _send, child: const Text('Отправить')),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(
          controller: message,
          autofocus: true,
          minLines: 6,
          maxLines: 14,
          maxLength: 5000,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            hintText: widget.kind.hint,
            filled: true,
            fillColor: AppColors.card,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: contact,
          keyboardType: TextInputType.emailAddress,
          maxLength: 200,
          decoration: InputDecoration(
            labelText: 'Как с тобой связаться (необязательно)',
            hintText: 'Почта или Telegram',
            filled: true,
            fillColor: AppColors.card,
            counterText: '',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
          ),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: attach,
          onChanged: (v) => setState(() => attach = v),
          title: const Text('Приложить отчёт диагностики'),
          subtitle: const Text(
            'Журнал работы приложения: какие страницы и плееры открывались, ошибки. '
            'Помогает найти причину. Паролей и файлов в нём нет.',
            style: TextStyle(color: AppColors.secondary, fontSize: 12),
          ),
        ),
        if (error != null)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: const TextStyle(color: Colors.redAccent))),
        const SizedBox(height: 16),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: AppColors.accent, minimumSize: const Size.fromHeight(50)),
          onPressed: sending ? null : _send,
          icon: sending
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(CupertinoIcons.paperplane_fill),
          label: const Text('Отправить'),
        ),
      ]),
    );
  }
}

void openFeedback(BuildContext context, FeedbackKind kind, {String? details}) {
  Navigator.of(context, rootNavigator: true)
      .push(MaterialPageRoute(builder: (_) => FeedbackScreen(kind: kind, context: details)));
}
