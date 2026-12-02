import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/account.dart';
import '../core/models.dart';
import '../core/settings.dart';
import '../core/transfer.dart';
import '../core/updater.dart';
import 'diagnostics.dart';
import 'feedback_screen.dart';
import '../core/feedback.dart';
import 'library_screen.dart';
import 'server_screen.dart';
import 'party_ui.dart';
import 'player_host.dart';
import '../core/party.dart';
import 'widgets.dart';
import '../main.dart' show restartForPatch;

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool checking = false;

  Widget _section(String title, List<Widget> children) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
            child: Text(title.toUpperCase(),
                style: const TextStyle(color: AppColors.secondary, fontSize: 12, fontWeight: FontWeight.w600)),
          ),
          Container(
            decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(12)),
            child: Column(children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 52, color: Color(0x22FFFFFF)),
                children[i],
              ],
            ]),
          ),
        ]),
      );

  Widget _icon(IconData i, Color c) => Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(7)),
        child: Icon(i, size: 18, color: Colors.white),
      );

  Future<void> _editNick() async {
    if (await editNick(context)) setState(() {});
  }

  Future<void> _rename() async {
    final c = TextEditingController(text: TransferServer.shared.name);
    final name = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Имя устройства'),
        content: TextField(controller: c, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
          TextButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Сохранить')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    TransferServer.shared.name = name;
    (await SharedPreferences.getInstance()).setString('transfer.name', name);
    Realtime.shared.announce();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([Account.shared, Settings.shared, Updater.shared]),
      builder: (context, _) {
        final a = Account.shared;
        final st = Settings.shared;
        final up = Updater.shared;
        return Scaffold(
          appBar: AppBar(title: const Text('Профиль')),
          body: ListView(padding: const EdgeInsets.only(bottom: 40), children: [
            _section('Аккаунт и синхронизация', [
              ListTile(
                leading: _icon(CupertinoIcons.person_fill, Colors.blue),
                title: Text(a.session?.email ?? 'Войти или создать аккаунт'),
                subtitle: Text(
                  a.session == null
                      ? '«Моё» и история будут одинаковыми на всех устройствах'
                      : (a.error ?? a.cloudSummary ?? 'Вход выполнен'),
                  style: TextStyle(color: a.error != null ? Colors.redAccent : AppColors.secondary, fontSize: 12),
                ),
                trailing: const Icon(CupertinoIcons.chevron_right, size: 16, color: AppColors.secondary),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountScreen())),
              ),
              if (a.session != null)
                ListTile(
                  leading: _icon(CupertinoIcons.arrow_2_circlepath, Colors.green),
                  title: const Text('Синхронизировать сейчас'),
                  subtitle: a.lastSync == null
                      ? null
                      : Text('Последняя: ${TimeOfDay.fromDateTime(a.lastSync!).format(context)}',
                          style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                  trailing: a.syncing ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : null,
                  onTap: a.syncing ? null : () => a.syncNow(force: true),
                ),
              ListTile(
                leading: _icon(CupertinoIcons.cloud_fill, Colors.cyan),
                title: const Text('Сервер синхронизации'),
                subtitle: Text(Supabase.isCustom ? 'Свой: ${Uri.parse(Supabase.url).host}' : 'Общий Vzor',
                    style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                trailing: const Icon(CupertinoIcons.chevron_right, size: 16, color: AppColors.secondary),
                onTap: () async {
                  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ServerScreen()));
                  if (mounted) setState(() {});
                },
              ),
            ]),
            _section('Плеер', [
              ListTile(
                leading: _icon(CupertinoIcons.play_rectangle_fill, AppColors.accent),
                title: const Text('Плеер по умолчанию'),
                trailing: DropdownButton<Provider?>(
                  value: st.provider,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: null, child: Text('Авто')),
                    DropdownMenuItem(value: Provider.collaps, child: Text('CCDN')),
                    DropdownMenuItem(value: Provider.alloha, child: Text('ACDN')),
                    DropdownMenuItem(value: Provider.kinoton, child: Text('KINOGO')),
                  ],
                  onChanged: st.setProvider,
                ),
              ),
              ListTile(
                leading: _icon(CupertinoIcons.slider_horizontal_3, Colors.purple),
                title: const Text('Качество CCDN'),
                subtitle: const Text('1080p нагружает телефон сильнее', style: TextStyle(color: AppColors.secondary, fontSize: 12)),
                trailing: DropdownButton<CollapsMode>(
                  value: st.collaps,
                  underline: const SizedBox.shrink(),
                  items: [for (final m in CollapsMode.values) DropdownMenuItem(value: m, child: Text(m.title))],
                  onChanged: (v) => st.setCollaps(v ?? CollapsMode.auto),
                ),
              ),
              SwitchListTile(
                secondary: _icon(CupertinoIcons.forward_end_fill, Colors.teal),
                title: const Text('Следующая серия автоматически'),
                value: st.autoNext,
                onChanged: st.setAutoNext,
              ),
              SwitchListTile(
                secondary: _icon(CupertinoIcons.scissors, Colors.orange),
                title: const Text('Пропускать заставку сама'),
                subtitle: const Text('Без нажатия на «Пропустить заставку» (где плеер её отмечает, сейчас ACDN)',
                    style: TextStyle(color: AppColors.secondary, fontSize: 12)),
                value: st.skipInserts,
                onChanged: st.setSkipInserts,
              ),
            ]),
            _section('Вместе', [
              ListTile(
                leading: _icon(CupertinoIcons.at, Colors.deepPurple),
                title: const Text('Ник'),
                subtitle: Text(WatchParty.shared.myName, style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                trailing: const Icon(CupertinoIcons.pencil, size: 18, color: AppColors.secondary),
                onTap: _editNick,
              ),
              ListenableBuilder(
                listenable: WatchParty.shared,
                builder: (context, _) {
                  final p = WatchParty.shared;
                  return ListTile(
                    leading: _icon(CupertinoIcons.person_2_fill, Colors.pink),
                    title: Text(p.active ? 'Комната ${p.code}' : 'Смотреть вместе'),
                    subtitle: Text(
                        p.active
                            ? 'В комнате: ${p.members.length + 1}. Нажми, чтобы вернуться к просмотру'
                            : 'Войти по коду от друга. Создать комнату можно в плеере',
                        style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                    trailing: p.active
                        ? IconButton(
                            tooltip: 'Выйти из комнаты',
                            icon: const Icon(CupertinoIcons.square_arrow_left, color: Colors.redAccent, size: 20),
                            onPressed: p.leave)
                        : const Icon(CupertinoIcons.chevron_right, size: 16, color: AppColors.secondary),
                    onTap: () {
                      final s = p.state;
                      if (p.active && PlayerHost.active) {
                        PlayerHost.expand();
                      } else if (p.active && s != null) {
                        PlayerHost.open(PartyLoader(state: s));
                      } else {
                        joinPartyDialog(context);
                      }
                    },
                  );
                },
              ),
            ]),
            _section('Голос в комнате', const [Padding(padding: EdgeInsets.symmetric(horizontal: 16), child: VoiceSettings())]),
            _section('Передача видео', [
              ListTile(
                leading: _icon(CupertinoIcons.device_phone_portrait, Colors.indigo),
                title: const Text('Имя устройства'),
                subtitle: Text(TransferServer.shared.name, style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                trailing: const Icon(CupertinoIcons.pencil, size: 18, color: AppColors.secondary),
                onTap: _rename,
              ),
            ]),
            _section('Обратная связь', [
              ListTile(
                leading: _icon(CupertinoIcons.ant_fill, Colors.redAccent),
                title: const Text('Сообщить о проблеме'),
                subtitle: const Text('Что-то не работает или работает не так',
                    style: TextStyle(color: AppColors.secondary, fontSize: 12)),
                trailing: const Icon(CupertinoIcons.chevron_right, size: 16, color: AppColors.secondary),
                onTap: () => openFeedback(context, FeedbackKind.bug),
              ),
              ListTile(
                leading: _icon(CupertinoIcons.lightbulb_fill, Colors.amber),
                title: const Text('Предложить идею'),
                subtitle: const Text('Что добавить или сделать удобнее',
                    style: TextStyle(color: AppColors.secondary, fontSize: 12)),
                trailing: const Icon(CupertinoIcons.chevron_right, size: 16, color: AppColors.secondary),
                onTap: () => openFeedback(context, FeedbackKind.idea),
              ),
            ]),
            _section('Приложение', [
              ListTile(
                leading: _icon(CupertinoIcons.arrow_down_circle_fill, Colors.orange),
                title: Text(up.available != null
                    ? 'Обновить до ${up.available!.version}'
                    : up.patchReady
                        ? 'Перезапустить и обновить'
                        : 'Проверить обновления'),
                subtitle: Text('Установлена версия ${up.current.isEmpty ? '…' : up.currentLabel}',
                    style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                trailing: checking ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : null,
                onTap: () async {
                  if (up.available != null) return up.install();
                  if (up.patchReady) return restartForPatch(context);
                  setState(() => checking = true);
                  await up.check(force: true);
                  if (!mounted) return;
                  setState(() => checking = false);
                  if (up.available == null) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('У тебя последняя версия')));
                  }
                },
              ),
              ListTile(
                leading: _icon(CupertinoIcons.wrench_fill, Colors.grey),
                title: const Text('Диагностика'),
                trailing: const Icon(CupertinoIcons.chevron_right, size: 16, color: AppColors.secondary),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DiagnosticsScreen())),
              ),
            ]),
          ]),
        );
      },
    );
  }
}

/// The nickname friends see in a room; true when it was changed.
Future<bool> editNick(BuildContext context) async {
  final c = TextEditingController(text: Settings.shared.nick);
  final nick = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Ник'),
      content: TextField(
        controller: c,
        autofocus: true,
        maxLength: 32,
        decoration: InputDecoration(hintText: WatchParty.shared.myName, helperText: 'Так тебя увидят друзья в комнате'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
        TextButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Сохранить')),
      ],
    ),
  );
  if (nick == null) return false;
  Settings.shared.setNick(nick);
  return true;
}
