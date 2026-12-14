import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/account.dart';
import '../core/profile.dart';
import 'library_screen.dart' show AccountScreen;
import 'widgets.dart';

/// "Поделиться" in Моё: a link to a page of the site with this account's lists and what it
/// watched lately (supabase/share.sql, docs/u/). The page reads the synced cloud copy, so it
/// stays current; "Закрыть доступ" makes the link stop working.
void showShareLibrary(BuildContext context) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppColors.card,
    builder: (_) => const _ShareSheet(),
  );
}

class _ShareSheet extends StatefulWidget {
  const _ShareSheet();

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  final name = TextEditingController();
  ({String code, String name})? share;
  bool loading = true, busy = false;
  String? error;

  bool get _signedIn => Account.shared.session != null;

  @override
  void initState() {
    super.initState();
    if (_signedIn && !Supabase.isCustom) {
      _run(() async {
        share = await Account.shared.share();
        // A new link starts with the profile's nick.
        name.text = share?.name ?? Profile.shared.nick;
      });
    } else {
      loading = false;
    }
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await f();
    } catch (e) {
      error = '$e';
    }
    if (mounted) {
      setState(() {
        busy = false;
        loading = false;
      });
    }
  }

  String get _name => name.text.trim().length > 40 ? name.text.trim().substring(0, 40) : name.text.trim();

  void _toast(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(color: AppColors.secondary, height: 1.35);
    final s = share;
    Widget body;
    if (!_signedIn) {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Ссылка показывает то, что синхронизировано в аккаунте. Войди, и «Моё» появится на странице.', style: muted),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () {
            Navigator.pop(context);
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountScreen()));
          },
          child: const Text('Войти в аккаунт'),
        ),
      ]);
    } else if (Supabase.isCustom) {
      body = Text('Ссылки работают только с общим сервером Vzor, а у тебя подключён свой.', style: muted);
    } else if (loading) {
      body = const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
    } else if (s == null) {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
            'По ссылке откроется страница с твоими списками «Смотрю», «Буду смотреть», «Просмотрено» '
            'и тем, что ты недавно смотрел. Её увидит любой, у кого есть ссылка. Почта не показывается. '
            'Страница обновляется сама, а доступ можно закрыть в любой момент.',
            style: muted),
        const SizedBox(height: 14),
        TextField(
          controller: name,
          maxLength: 40,
          decoration: const InputDecoration(labelText: 'Имя на странице (можно оставить пустым)'),
        ),
        const SizedBox(height: 6),
        FilledButton(
          onPressed: busy ? null : () => _run(() async => share = await Account.shared.startSharing(_name)),
          child: Text(busy ? 'Создаю…' : 'Создать ссылку'),
        ),
      ]);
    } else {
      final link = Account.shareLink(s.code);
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(color: AppColors.cardHi, borderRadius: BorderRadius.circular(12)),
          child: SelectableText(link, style: const TextStyle(fontSize: 14)),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              icon: const Icon(CupertinoIcons.doc_on_doc, size: 18),
              label: const Text('Скопировать'),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: link));
                _toast('Ссылка скопирована');
              },
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              icon: const Icon(CupertinoIcons.share, size: 18),
              label: const Text('Отправить'),
              onPressed: () {
                final box = context.findRenderObject() as RenderBox?;
                SharePlus.instance.share(ShareParams(
                  text: 'Моё в Vzor: $link',
                  sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
                ));
              },
            ),
          ),
        ]),
        TextButton(
          onPressed: () => launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication),
          child: const Text('Открыть страницу'),
        ),
        const SizedBox(height: 4),
        TextField(
          controller: name,
          maxLength: 40,
          decoration: InputDecoration(
            labelText: 'Имя на странице',
            suffixIcon: IconButton(
              tooltip: 'Сохранить',
              icon: const Icon(CupertinoIcons.checkmark_alt),
              onPressed: busy
                  ? null
                  : () => _run(() async {
                        await Account.shared.renameShare(_name);
                        share = (code: s.code, name: _name);
                        _toast('Сохранено');
                      }),
            ),
          ),
        ),
        Text('Страница показывает то, что синхронизировано в аккаунте, и обновляется сама.', style: muted.copyWith(fontSize: 13)),
        const SizedBox(height: 8),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
          onPressed: busy
              ? null
              : () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: const Text('Закрыть доступ?'),
                      content: const Text('Ссылка перестанет открываться. Потом можно будет сделать новую.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
                        TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Закрыть')),
                      ],
                    ),
                  );
                  if (ok == true) {
                    _run(() async {
                      await Account.shared.stopSharing();
                      share = null;
                    });
                  }
                },
          child: const Text('Закрыть доступ'),
        ),
      ]);
    }
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 18, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Поделиться «Моим»', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          body,
          if (error != null) ...[
            const SizedBox(height: 10),
            Text(error!, style: const TextStyle(color: Colors.redAccent)),
          ],
        ]),
      ),
    );
  }
}
