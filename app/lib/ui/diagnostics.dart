import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/diag.dart';
import 'widgets.dart';

class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({super.key});

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  Future<void> _share() async {
    final dir = await getTemporaryDirectory();
    final stamp = DateTime.now().toIso8601String().replaceAll(RegExp(r'[:.]'), '-').substring(0, 16);
    final f = File('${dir.path}/KinoGo-diagnostics-$stamp.txt');
    await f.writeAsString(await Diag.export());
    await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], subject: 'KinoGo диагностика'));
  }

  @override
  Widget build(BuildContext context) {
    final events = Diag.recent.reversed.toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Диагностика'), actions: [
        IconButton(tooltip: 'Обновить', icon: const Icon(CupertinoIcons.arrow_clockwise), onPressed: () => setState(() {})),
      ]),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(onPressed: _share, icon: const Icon(CupertinoIcons.share), label: const Text('Поделиться отчётом')),
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: events.length,
            itemBuilder: (c, i) {
              final e = events[i];
              final rest = Map.of(e)..remove('t')..remove('c')..remove('m');
              return ListTile(
                dense: true,
                title: Text('${e['c']} · ${e['m']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(
                  '${(e['t'] as String).substring(11, 19)}  ${rest.entries.map((x) => '${x.key}=${x.value}').join(' ')}',
                  style: const TextStyle(color: AppColors.secondary, fontSize: 11),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}
