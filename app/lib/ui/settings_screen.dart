import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/account.dart';
import '../core/profile.dart';
import '../core/torrents.dart';
import 'glow.dart';
import 'age_gate.dart';
import 'avatar.dart';
import '../core/models.dart';
import '../core/settings.dart';
import '../core/transfer.dart';
import '../core/updater.dart';
import '../core/voice.dart';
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
import '../core/build_info.dart';
import '../core/tizen.dart';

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

  /// Who you are to others: the picture and nick (tap to change), and the account under them.
  Widget _header(Account a) {
    final nick = Profile.shared.nick;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Material(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => editProfile(context),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Avatar.mine(size: 64),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(nick.isEmpty ? 'Без ника' : nick,
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Text(
                      a.session == null
                          ? 'Ник и картинку видят друзья в комнатах и в комментариях'
                          : (a.cloudSummary ?? 'Вход выполнен'),
                      style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
                ]),
              ),
              const Icon(CupertinoIcons.pencil, size: 20, color: AppColors.secondary),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _icon(IconData i, Color c) => Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(7)),
        child: Icon(i, size: 18, color: Colors.white),
      );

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

  String _aiProviderName(String p) => switch (p) {
        'groq' => 'Groq (Llama 70B)',
        'gemini' => 'Google Gemini',
        'openai' => 'OpenAI',
        _ => 'Pollinations',
      };

  String _aiUsageHint(String p, int calls) {
    switch (p) {
      case 'groq':
        return 'Использовано $calls из ~14 400 сегодня';
      case 'gemini':
        return 'Использовано $calls из ~1 500 сегодня';
      case 'openai':
        return 'Запросов сегодня: $calls (платный ключ)';
      default:
        return 'Запросов сегодня: $calls (лимит: ~1 в 45 сек)';
    }
  }

  static const _providerModels = {
    'pollinations': <String>[],
    'groq': ['llama-3.3-70b-versatile', 'llama-3.1-70b-versatile', 'llama-3.1-8b-instant', 'mixtral-8x7b-32768', 'gemma2-9b-it'],
    'gemini': ['models/gemini-3.5-flash-lite', 'models/gemini-flash-latest', 'models/gemini-pro-latest', 'models/gemini-3.1-flash-lite'],
    'openai': ['gpt-4o-mini', 'gpt-4o', 'gpt-4o-mini-2024-07-18', 'gpt-3.5-turbo'],
  };

  Future<void> _aiDialog() async {
    var prov = Settings.shared.aiProvider;
    var mdl = Settings.shared.aiModel;
    final keyCtrl = TextEditingController(text: Settings.shared.aiKey);
    await showDialog<void>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (ctx, setS) {
          final models = _providerModels[prov] ?? [];
          if (mdl.isNotEmpty && !models.contains(mdl)) mdl = '';
          return AlertDialog(
            title: const Text('Нейросеть для AI-поиска'),
            content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final entry in const {
                  'pollinations': 'Pollinations (бесплатно, без ключа)',
                  'groq': 'Groq (Llama, бесплатный ключ)',
                  'gemini': 'Google Gemini (бесплатный ключ)',
                  'openai': 'OpenAI (платный ключ)',
                }.entries)
                  RadioListTile<String>(
                    title: Text(entry.value, style: const TextStyle(fontSize: 14)),
                    value: entry.key,
                    groupValue: prov,
                    contentPadding: EdgeInsets.zero,
                    onChanged: (v) => setS(() { prov = v!; mdl = ''; }),
                  ),
                if (prov != 'pollinations') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: keyCtrl,
                    decoration: const InputDecoration(hintText: 'API-ключ', isDense: true),
                    obscureText: true,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    switch (prov) {
                      'groq' => 'Получить ключ: console.groq.com',
                      'gemini' => 'Получить ключ: aistudio.google.com',
                      _ => 'Получить ключ: platform.openai.com',
                    },
                    style: const TextStyle(fontSize: 12, color: AppColors.secondary),
                  ),
                ],
                if (models.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Row(children: [
                    const Text('Модель:', style: TextStyle(fontSize: 13)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButton<String>(
                        value: mdl.isEmpty ? models.first : mdl,
                        isExpanded: true,
                        isDense: true,
                        items: [for (final m in models) DropdownMenuItem(value: m, child: Text(m, style: const TextStyle(fontSize: 13)))],
                        onChanged: (v) => setS(() => mdl = v!),
                      ),
                    ),
                  ]),
                ],
              ]),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
              TextButton(
                onPressed: () {
                  final key = prov == 'pollinations' ? '' : keyCtrl.text.trim();
                  final models2 = _providerModels[prov] ?? [];
                  final chosenModel = models2.isEmpty ? '' : (mdl.isEmpty ? models2.first : mdl);
                  Settings.shared.setAi(prov, key, model: chosenModel);
                  Navigator.pop(d);
                },
                child: const Text('Сохранить'),
              ),
            ],
          );
        },
      ),
    );
    keyCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([Account.shared, Settings.shared, Updater.shared, Profile.shared]),
      builder: (context, _) {
        final a = Account.shared;
        final st = Settings.shared;
        final up = Updater.shared;
        return Scaffold(
          appBar: AppBar(title: const Text('Профиль')),
          body: ListView(padding: const EdgeInsets.only(bottom: 40), children: [
            _header(a),
            _section('Аккаунт и синхронизация', [
              ListTile(
                leading: _icon(CupertinoIcons.person_fill, Colors.blue),
                title: Text(a.session == null ? 'Войти или создать аккаунт' : 'Аккаунт'),
                subtitle: Text(
                  a.session == null
                      ? '«Моё», история и профиль будут одинаковыми на всех устройствах'
                      : (a.error ?? a.session!.email),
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
              birthYearTile(context, _icon(CupertinoIcons.calendar, Colors.redAccent)),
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
                  items: [
                    const DropdownMenuItem(value: null, child: Text('Авто')),
                    const DropdownMenuItem(value: Provider.collaps, child: Text('CCDN')),
                    if (!Tizen.on) const DropdownMenuItem(value: Provider.alloha, child: Text('ACDN')),
                    const DropdownMenuItem(value: Provider.kinoton, child: Text('KINOGO')),
                    const DropdownMenuItem(value: Provider.veon, child: Text('VEON')),
                    if (Torrents.supported) const DropdownMenuItem(value: Provider.torrent, child: Text('TORRENT')),
                  ],
                  onChanged: st.setProvider,
                ),
              ),
              ListTile(
                leading: _icon(CupertinoIcons.slider_horizontal_3, Colors.blueAccent),
                title: const Text('Качество по умолчанию'),
                subtitle: const Text('Если такого нет, включится ближайшее ниже. Меняется и когда выбираешь качество в плеере',
                    style: TextStyle(color: AppColors.secondary, fontSize: 12)),
                trailing: DropdownButton<int?>(
                  value: st.quality,
                  underline: const SizedBox.shrink(),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('Авто')),
                    for (final h in {2160, 1080, 720, 480, 360, ?st.quality}.toList()..sort((a, b) => b.compareTo(a)))
                      DropdownMenuItem(value: h, child: Text(h == 2160 ? '4K' : '${h}p')),
                  ],
                  onChanged: st.setQuality,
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
              if (Glow.supported)
                SwitchListTile(
                  secondary: _icon(CupertinoIcons.sun_max_fill, Colors.indigo),
                  title: const Text('Свечение вокруг картинки'),
                  subtitle: const Text('Пустые полосы вокруг видео светятся его цветами',
                      style: TextStyle(color: AppColors.secondary, fontSize: 12)),
                  value: st.glow,
                  onChanged: st.setGlow,
                ),
            ]),
            _section('Вместе', [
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
            if (Voice.available) _section('Голос в комнате', const [Padding(padding: EdgeInsets.symmetric(horizontal: 16), child: VoiceSettings())]),
            if (!Tizen.on) _section('Передача видео', [
              ListTile(
                leading: _icon(CupertinoIcons.device_phone_portrait, Colors.indigo),
                title: const Text('Имя устройства'),
                subtitle: Text(TransferServer.shared.name, style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                trailing: const Icon(CupertinoIcons.pencil, size: 18, color: AppColors.secondary),
                onTap: _rename,
              ),
            ]),
            _section('AI-поиск', [
              ListTile(
                leading: _icon(CupertinoIcons.sparkles, Colors.purple),
                title: const Text('Нейросеть для AI-поиска'),
                subtitle: Text(
                  '${_aiProviderName(st.aiProvider)} - ${_aiUsageHint(st.aiProvider, st.aiCallsToday)}',
                  style: const TextStyle(color: AppColors.secondary, fontSize: 12),
                ),
                trailing: const Icon(CupertinoIcons.chevron_right, size: 16, color: AppColors.secondary),
                onTap: _aiDialog,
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
                subtitle: Text('Установлена версия ${up.current.isEmpty ? '…' : up.currentLabel}${kBuild.isEmpty ? '' : ', сборка $kBuild'}',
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

