import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/account.dart';
import '../core/downloads.dart';
import '../core/models.dart';
import '../core/transfer.dart';
import 'player.dart';
import 'player_host.dart';
import 'widgets.dart';

class DownloadsScreen extends StatelessWidget {
  const DownloadsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: DownloadCenter.shared,
      builder: (context, _) {
        final dc = DownloadCenter.shared;
        final groups = <String, List<DownloadItem>>{};
        for (final i in [...dc.items]..sort((a, b) => b.added.compareTo(a.added))) {
          groups.putIfAbsent(i.media.url, () => []).add(i);
        }
        for (final g in groups.values) {
          g.sort((a, b) => a.episode.season != b.episode.season
              ? a.episode.season.compareTo(b.episode.season)
              : (int.tryParse(a.episode.number) ?? 0).compareTo(int.tryParse(b.episode.number) ?? 0));
        }
        return Scaffold(
          appBar: AppBar(
            title: const Text('Загрузки'),
            leading: IconButton(
              tooltip: 'Добавить видео с устройства',
              icon: const Icon(CupertinoIcons.tray_arrow_down),
              onPressed: () => _import(context),
            ),
          ),
          body: dc.items.isEmpty
              ? const EmptyView(
                  icon: CupertinoIcons.arrow_down_circle,
                  title: 'Здесь будут скачанные фильмы и серии',
                  text: 'Открой фильм и нажми кнопку загрузки, а у сериала выбери нужные серии. '
                      'Видео с другого своего устройства: там в загрузках нажми «Отправить на устройство», '
                      'и оно сразу появится здесь.',
                )
              : ListView(padding: const EdgeInsets.only(bottom: 40), children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Text('Загружено ${formatBytes(dc.usedBytes)}',
                        style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
                  ),
                  for (final g in groups.values) _group(context, g),
                ]),
        );
      },
    );
  }

  Future<void> _import(BuildContext context) async {
    final files = await FilePicker.pickFiles(type: FileType.video);
    if (files.isEmpty) return;
    var n = 0;
    for (final f in files) {
      if (f.path != null && await DownloadCenter.shared.importFile(f.path!)) n++;
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(n > 0 ? 'Добавлено: $n' : 'Не удалось добавить')));
    }
  }

  Widget _group(BuildContext context, List<DownloadItem> items) {
    final media = items.first.media;
    final done = items.where((i) => i.state == DownloadState.done).toList();
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14)),
      child: Column(children: [
        ListTile(
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(width: 36, height: 54, child: NetImage(media.poster, fallback: media.thumb)),
          ),
          title: Text(media.title, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text('${items.length} шт. · ${formatBytes(items.fold(0, (a, i) => a + (i.total > i.written ? i.total : i.written)))}',
              style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
          trailing: PopupMenuButton<String>(
            icon: const Icon(CupertinoIcons.ellipsis),
            itemBuilder: (_) => [
              if (done.isNotEmpty) const PopupMenuItem(value: 'send', child: Text('Отправить всё на устройство')),
              const PopupMenuItem(value: 'pause', child: Text('Поставить всё на паузу')),
              const PopupMenuItem(value: 'resume', child: Text('Продолжить всё')),
              const PopupMenuItem(value: 'delete', child: Text('Удалить всё', style: TextStyle(color: Colors.redAccent))),
            ],
            onSelected: (v) {
              final dc = DownloadCenter.shared;
              switch (v) {
                case 'send':
                  showSendSheet(context, done);
                case 'pause':
                  for (final i in items) {
                    dc.pause(i.id);
                  }
                case 'resume':
                  for (final i in items) {
                    dc.resume(i.id);
                  }
                case 'delete':
                  dc.deleteAll(media.url);
              }
            },
          ),
        ),
        for (final i in items) _row(context, i, items),
      ]),
    );
  }

  Widget _row(BuildContext context, DownloadItem i, List<DownloadItem> group) {
    final dc = DownloadCenter.shared;
    final speed = dc.speed(i.id);
    final note = dc.note(i.id);
    final left = dc.left(i);
    final status = switch (i.state) {
      DownloadState.done => formatBytes(i.total),
      DownloadState.downloading when note != null => note,
      DownloadState.downloading =>
        '${formatBytes(i.written)}${i.total > 0 ? ' из ${formatBytes(i.total)}' : ''}${speed > 0 ? ' · ${formatBytes(speed.round())}/с' : ''}${left != null ? ' · ${DownloadCenter.leftText(left)}' : ''}',
      DownloadState.queued => 'В очереди',
      DownloadState.paused => 'Пауза · ${formatBytes(i.written)}${i.total > 0 ? ' из ${formatBytes(i.total)}' : ''}',
      DownloadState.failed => i.error ?? 'Ошибка',
    };
    return Dismissible(
      key: ValueKey(i.id),
      direction: DismissDirection.endToStart,
      background: Container(
          alignment: Alignment.centerRight, padding: const EdgeInsets.only(right: 20), color: Colors.red, child: const Icon(CupertinoIcons.trash)),
      onDismissed: (_) => dc.delete(i.id),
      child: ListTile(
        dense: true,
        onTap: i.state == DownloadState.done ? () => _play(context, i, group) : null,
        title: Text(i.label, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (i.state != DownloadState.done && i.state != DownloadState.failed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: LinearProgressIndicator(
                  value: i.total > 0 ? i.progress : null, color: AppColors.accent, backgroundColor: AppColors.cardHi, minHeight: 3),
            ),
          Text(status,
              style: TextStyle(color: i.state == DownloadState.failed ? Colors.redAccent : AppColors.secondary, fontSize: 12)),
        ]),
        trailing: switch (i.state) {
          DownloadState.done => Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                  tooltip: 'Отправить на устройство',
                  icon: const Icon(CupertinoIcons.device_phone_portrait),
                  onPressed: () => showSendSheet(context, [i])),
              const Icon(CupertinoIcons.play_circle_fill, color: AppColors.accent),
            ]),
          DownloadState.downloading || DownloadState.queued =>
            IconButton(icon: const Icon(CupertinoIcons.pause_circle), onPressed: () => dc.pause(i.id)),
          _ => IconButton(icon: const Icon(CupertinoIcons.arrow_clockwise), onPressed: () => dc.resume(i.id)),
        },
      ),
    );
  }

  void _play(BuildContext context, DownloadItem i, List<DownloadItem> group) {
    final done = group.where((g) => g.state == DownloadState.done).toList();
    final eps = [
      for (final g in done)
        Episode(season: g.episode.season, number: g.episode.number, title: g.episode.title, duration: g.episode.duration, sources: [])
    ];
    PlayerHost.open(PlayerScreen(media: i.media, episodes: eps, start: done.indexOf(i)));
  }
}

void showSendSheet(BuildContext context, List<DownloadItem> items) {
  TransferServer.shared.start();
  showModalBottomSheet(
    context: context,
    backgroundColor: AppColors.card,
    builder: (c) => _SendSheet(items: items),
  );
}

class _SendSheet extends StatefulWidget {
  const _SendSheet({required this.items});
  final List<DownloadItem> items;

  @override
  State<_SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends State<_SendSheet> {
  String? sending;
  String? error;

  @override
  void initState() {
    super.initState();
    Realtime.shared.announce(ask: true);
    TransferServer.shared.scan();
  }

  Future<void> _send(Peer p) async {
    setState(() {
      sending = p.name;
      error = null;
    });
    try {
      await TransferServer.shared.send(widget.items, p);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = '$e'.replaceFirst('Exception: ', '');
          sending = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: TransferServer.shared,
      builder: (context, _) {
        final peers = TransferServer.shared.visiblePeers;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Отправить ${widget.items.length} файл(ов)', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              const Text(
                'Видео сразу появится в «Загрузках» на другом устройстве с твоим аккаунтом. '
                'Держи Vzor открытым на обоих, пока идёт передача.',
                style: TextStyle(color: AppColors.secondary, fontSize: 13),
              ),
              const SizedBox(height: 12),
              if (peers.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Row(children: [
                    if (TransferServer.shared.scanning)
                      const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    else
                      const Icon(CupertinoIcons.wifi_exclamationmark, color: AppColors.secondary),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text('Ищу устройства… Открой Vzor на другом устройстве в той же сети: Wi-Fi, точка доступа или кабель.'),
                    ),
                  ]),
                )
              else
                for (final p in peers)
                  ListTile(
                    leading: const Icon(CupertinoIcons.device_laptop),
                    title: Text(p.name),
                    subtitle: Text(p.host, style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                    trailing: sending == p.name
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(CupertinoIcons.paperplane_fill),
                    onTap: sending == null ? () => _send(p) : null,
                  ),
              if (!TransferServer.shared.scanning)
                TextButton.icon(
                  onPressed: TransferServer.shared.scan,
                  icon: const Icon(CupertinoIcons.arrow_clockwise, size: 16),
                  label: const Text('Искать ещё раз'),
                ),
              if (Account.shared.session == null)
                const Text('Совет: войди в один аккаунт на обоих устройствах, тогда видео будет приниматься без вопросов.',
                    style: TextStyle(color: AppColors.secondary, fontSize: 12)),
                            if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: const TextStyle(color: Colors.redAccent))),
            ]),
          ),
        );
      },
    );
  }
}
