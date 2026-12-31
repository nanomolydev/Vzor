import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'core/autotest.dart';
import 'core/voice.dart';
import 'ui/player.dart' show PlayerScreen;
import 'core/links.dart';
import 'ui/float_window.dart';
import 'ui/player_host.dart';
import 'ui/party_ui.dart' show PartyLoader;
import 'core/account.dart';
import 'core/detail_cache.dart';
import 'core/profile.dart';
import 'core/torrent_check.dart';
import 'core/diag.dart';
import 'core/pip.dart';
import 'core/download_note.dart';
import 'core/downloads.dart';
import 'core/library.dart';
import 'core/site.dart';
import 'core/transfer.dart';
import 'core/party.dart';
import 'core/posters.dart';
import 'core/settings.dart';
import 'core/old_id.dart';
import 'core/open_files.dart';
import 'core/updater.dart';
import 'ui/catalog.dart';
import 'ui/downloads_screen.dart';
import 'ui/home.dart';
import 'core/site_relay.dart';
import 'ui/library_screen.dart';
import 'ui/settings_screen.dart';
import 'ui/splash.dart';
import 'core/ai_self_check.dart';
import 'ui/web_player.dart';
import 'ui/tv_focus.dart';
import 'ui/widgets.dart';
import 'core/tizen.dart';
import 'core/tizen_tabs.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Tizen.on) MediaKit.ensureInitialized(); // a Samsung TV plays with its own player
  // CI's smoke test (.github/workflows/linux-smoke.yml): only a player on this file, nothing else.
  final smoke = Platform.environment['VZOR_SMOKE_VIDEO'];
  if (smoke != null) return runApp(SmokePlayer(smoke));
  await OldId.move(); // first: the data of the app's old id (see OldId)
  // The torrent engine checked with no window (see TorrentSelfCheck), then quit: before the
  // window is set up (that waits for a window to show).
  final torrentTest = Platform.environment['VZOR_TORRENTTEST'];
  if (torrentTest != null) {
    await Diag.start();
    await TorrentSelfCheck.run(torrentTest);
    exit(0);
  }
  final aiTest = Platform.environment['VZOR_AITEST'];
  if (aiTest != null) {
    await Diag.start();
    await DiskStore.init();
    HttpOverrides.global = RelayHttpOverrides();
    await Settings.shared.load();
    Library.shared.load();
    await AiSelfCheck.run(aiTest);
    exit(0);
  }
  final files = OpenFiles.raise();
  await FloatWindow.init();
  await Diag.start();
  if (files != null) Diag.log('app', 'open-files', {'limit': files});
  Pip.init();
  KeyNav.init();
  if (OldId.result != null) Diag.log('app', 'old-id', OldId.result!);
  // Errors nobody caught go to the log too: a screen that failed to build was only a blank one.
  final shown = FlutterError.onError;
  FlutterError.onError = (d) {
    Diag.log('app', 'flutter-error', {'error': '${d.exception}'.split('\n').first, 'stack': '${d.stack}'.split('\n').take(6).join(' | ')});
    shown?.call(d);
  };
  PlatformDispatcher.instance.onError = (e, st) {
    Diag.log('app', 'uncaught', {'error': '$e'.split('\n').first, 'stack': '$st'.split('\n').take(6).join(' | ')});
    return false;
  };
  await DiskStore.init();
  // The film site through our relay where it is cut off (Russia), checked right away.
  HttpOverrides.global = RelayHttpOverrides();
  unawaited(SiteRelay.shared.ready());
  Tombstones.load();
  WatchHistory.shared.load();
  Library.shared.load();
  await Realtime.shared.init();
  await Account.shared.load();
  await DownloadCenter.shared.load();
  DownloadNote.init();
  await TransferServer.shared.init();
  await Settings.shared.load();
  await Profile.shared.load(); // after Settings (the nick) and Account (the session)
  await Posters.load();
  DetailCache.load(); // titles seen before open at once; not waited for
  // Room for a few screens of covers in memory, so scrolling back doesn't load them again.
  PaintingBinding.instance.imageCache
    ..maximumSize = 2000
    ..maximumSizeBytes = (Tizen.on ? 96 : 256) << 20; // a TV closes apps that take too much
  final packageInfo = await PackageInfo.fromPlatform();
  final appVersion = '${packageInfo.version}+${packageInfo.buildNumber}';
  WatchParty.appVersion = appVersion;
  await Voice.detect();
  Voice.shared; // listens for rooms from the start, to turn voice on as soon as you join one
  Links.init(args); // invite links: vzor://join/CODE and the join page
  Diag.log('app', 'launch', {
    'version': appVersion,
    // Linux: the system's libmpv in use (main.cc), or "bundled".
    if (Platform.isLinux) 'mpv': Platform.environment['VZOR_MPV'],
  });
  await Orientation2.detect();
  Orientation2.app();
  runApp(const VzorApp());
  if (AutoTest.on) {
    AutoTest.openFilm = (url, title, ep, at) async => PlayerHost.open(PartyLoader(
        state: PartyState(url: url, title: title, poster: '', episode: ep, pos: at, playing: true, at: DateTime.now().millisecondsSinceEpoch)));
    AutoTest.joinRoom = (code) async => PlayerHost.open(PartyLoader(code: code));
    PlayerScreen.wireAutoTest();
    WidgetsBinding.instance.addPostFrameCallback((_) => AutoTest.run());
  }
}

final navKey = GlobalKey<NavigatorState>();
final messengerKey = GlobalKey<ScaffoldMessengerState>();

class VzorApp extends StatelessWidget {
  const VzorApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(seedColor: AppColors.accent, brightness: Brightness.dark).copyWith(
      primary: AppColors.accent,
      onPrimary: Colors.white,
      surface: AppColors.bg,
      surfaceContainerHighest: AppColors.card,
    );
    return MaterialApp(
      title: 'Vzor',
      navigatorKey: navKey,
      scaffoldMessengerKey: messengerKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        // Presses shade white, not in the accent: an orange flash on every button looked odd.
        splashColor: const Color(0x1AFFFFFF),
        highlightColor: const Color(0x0FFFFFFF),
        hoverColor: const Color(0x0AFFFFFF),
        focusColor: const Color(0x1FFFFFFF),
        scaffoldBackgroundColor: AppColors.bg,
        canvasColor: AppColors.bg,
        appBarTheme: const AppBarTheme(
          backgroundColor: AppColors.bg,
          surfaceTintColor: Colors.transparent,
          centerTitle: false,
          titleTextStyle: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Colors.white),
        ),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: const Color(0xF2141416),
          indicatorColor: Colors.transparent,
          height: 64,
          iconTheme: WidgetStateProperty.resolveWith(
              (s) => IconThemeData(color: s.contains(WidgetState.selected) ? AppColors.accent : AppColors.secondary)),
          labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
              fontSize: 11, color: s.contains(WidgetState.selected) ? AppColors.accent : AppColors.secondary)),
        ),
        popupMenuTheme: const PopupMenuThemeData(color: AppColors.card),
        snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
        useMaterial3: true,
      ),
      // Back is always the app's own (RootScreen's PopScope and the player's guard decide). The
      // nested navigators (each tab's, the player's) said "nothing to go back to" up the tree, so on
      // Android 16 the system took Back itself: it closed the app from the player and mpv brought
      // it down after (19.12).
      builder: (context, child) => NotificationListener<NavigationNotification>(
        onNotification: (_) {
          if (Platform.isAndroid) SystemNavigator.setFrameworkHandlesBack(true);
          return Platform.isAndroid;
        },
        child: Stack(
          textDirection: TextDirection.ltr,
          fit: StackFit.expand,
          children: [
            if (Tizen.on) const TizenTabsHost(),
            PlayerHost(key: PlayerHost.hostKey, child: NotchStrip(child: child!)),
            const Positioned.fill(child: FocusRing()),
            const Positioned.fill(child: Splash()),
          ],
        ),
      ),
      home: const RootScreen(),
    );
  }
}

class RootScreen extends StatefulWidget {
  const RootScreen({super.key});

  @override
  State<RootScreen> createState() => _RootScreenState();
}

class _RootScreenState extends State<RootScreen> with WidgetsBindingObserver {
  int tab = 0;

  /// The tabs in the menu: no downloads on a Samsung TV.
  static final shown = [0, 1, 2, if (!Tizen.on) 3, 4];
  final keys = List.generate(5, (_) => GlobalKey<NavigatorState>());
  /// The side rail's own focus zone: a remote's Left at the edge of a screen jumps into it, its
  /// Right jumps back (each tab is a Navigator with a focus scope arrows alone never leave).
  final _rail = FocusScopeNode(debugLabel: 'rail');
  bool showingVerification = false;
  Verification? _bgVerification;
  bool showingOffer = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SiteClient.shared.verification.addListener(_verify);
    SiteClient.shared.linuxCheck.addListener(_linuxCheck);
    // An invite link (now or one the app was opened with): straight into the room.
    Links.ready((code) => PlayerHost.open(PartyLoader(code: code)));
    TransferServer.shared.addListener(_transfer);
    if (!Tizen.on) TransferServer.shared.start();
    Account.shared.startPeriodicSync();
    Account.shared.syncNow();
    Updater.shared.addListener(_update);
    Future.delayed(const Duration(seconds: 3), Updater.shared.check);
  }

  void _update() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SiteClient.shared.verification.removeListener(_verify);
    SiteClient.shared.linuxCheck.removeListener(_linuxCheck);
    TransferServer.shared.removeListener(_transfer);
    Updater.shared.removeListener(_update);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Not on every coming and going: the iPhone's small window and control centre switch it every
    // few seconds, and each sync sent the whole history (118 KB, 7 times in 35 s on 14.12).
    final last = Account.shared.lastSync;
    final due = last == null || DateTime.now().difference(last) > const Duration(seconds: 30);
    if (state == AppLifecycleState.resumed) {
      if (due) Account.shared.syncNow();
      Account.shared.startPeriodicSync();
      if (!Tizen.on) TransferServer.shared.start();
      Updater.shared.check();
    } else if (state == AppLifecycleState.paused) {
      if (due) Account.shared.syncNow();
      Account.shared.stopPeriodicSync();
    }
  }

  void _verify() {
    final v = SiteClient.shared.verification.value;
    if (v == null || showingVerification) return;
    showingVerification = true;
    if (mounted) { setState(() => _bgVerification = v); }
    v.result.then((_) {
      if (mounted) setState(() {
        _bgVerification = null;
        showingVerification = false;
      });
      if (SiteClient.shared.verification.value == v) SiteClient.shared.verification.value = null;
    });
  }

  /// Linux: the check opens in vzor-web's own window; this says so in the app.
  void _linuxCheck() {
    final m = messengerKey.currentState;
    if (m == null) return;
    if (SiteClient.shared.linuxCheck.value) {
      m.showSnackBar(const SnackBar(
        duration: Duration(minutes: 5),
        content: Text('Сайт просит проверку «я не робот». Пройди её в открывшемся окне, и всё загрузится.'),
      ));
    } else {
      m.hideCurrentSnackBar();
    }
  }

  void _transfer() {
    final t = TransferServer.shared;
    final auto = t.autoReceived;
    if (auto != null) {
      t.autoReceived = null;
      messengerKey.currentState?.showSnackBar(SnackBar(
        content: Text('Принимаю ${auto.files.length} файл(ов) с «${auto.sender}»'),
        action: SnackBarAction(label: 'Загрузки', onPressed: () => setState(() => tab = 3)),
      ));
    }
    final o = t.incoming;
    if (o != null && !showingOffer) {
      showingOffer = true;
      showDialog<bool>(
        context: navKey.currentContext!,
        builder: (c) => AlertDialog(
          title: Text('«${o.sender}» хочет отправить ${o.files.length} файл(ов), ${formatBytes(o.totalBytes)}'),
          content: const Text('Файлы появятся во вкладке «Загрузки».'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отклонить')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Принять')),
          ],
        ),
      ).then((ok) {
        showingOffer = false;
        ok == true ? t.accept() : t.decline();
      });
    }
    if (mounted) setState(() {});
  }

  // Hidden tabs stay built but out of reach of the remote: Offstage alone leaves them focusable,
  // so the arrows wandered into them (the login field of the profile tab opened the keyboard).
  Widget _tab(int i, Widget root) => Offstage(
        offstage: tab != i,
        child: ExcludeFocus(
          excluding: tab != i,
          child: TickerMode(
            enabled: tab == i,
            child: Navigator(key: keys[i], onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => root)),
          ),
        ),
      );

  /// Left at the left edge of a screen goes to the rail; Right in the rail goes back to the tab.
  KeyEventResult _edgeKey(KeyEvent e, {required bool left}) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final want = left ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight;
    if (e.logicalKey != want) return KeyEventResult.ignored;
    final f = FocusManager.instance.primaryFocus;
    // With nothing chosen yet (the home page just opened) a direction means "the furthest control
    // that way": Left jumped to the right edge instead of the rail (25.12).
    if (left && f != null && f is! FocusScopeNode && f.focusInDirection(TraversalDirection.left)) {
      return KeyEventResult.handled;
    }
    if (left) {
      // On the open tab's own item, wherever the remote left the rail before.
      final at = shown.indexOf(tab);
      final items = _rail.traversalDescendants.where((n) => n is! FocusScopeNode).toList()
        ..sort((a, b) => a.rect.top.compareTo(b.rect.top));
      if (at >= 0 && at < items.length) {
        items[at].requestFocus();
      } else {
        _rail.requestFocus();
        if (_rail.focusedChild == null) _rail.nextFocus();
      }
    } else {
      final scope = keys[tab].currentState?.focusNode;
      if (scope == null) return KeyEventResult.ignored;
      (tvLanding(scope) ?? scope).requestFocus();
    }
    return KeyEventResult.handled;
  }

  DateTime? _backAt;

  /// Back on the home screen: nothing to go back to, so a second press leaves the app (it did
  /// nothing, and only the Home button got out; 27.12). Downloads go on.
  void _leave() {
    if (!Tizen.remote) return;
    final at = _backAt;
    if (at != null && DateTime.now().difference(at) < const Duration(seconds: 3)) {
      _backAt = null;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      Diag.log('app', 'leave');
      const MethodChannel('vzor/app').invokeMethod<void>('leave').catchError((_) => SystemNavigator.pop());
      return;
    }
    _backAt = DateTime.now();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Нажми «Назад» ещё раз, чтобы выйти'), duration: Duration(seconds: 3)));
  }

  @override
  Widget build(BuildContext context) {
    // A TV always gets the side rail: the remote reaches it with Left from anywhere.
    final wide = Orientation2.tv || MediaQuery.sizeOf(context).width >= 800;
    const dest = [
      (CupertinoIcons.house, CupertinoIcons.house_fill, 'Главная'),
      (CupertinoIcons.search, CupertinoIcons.search, 'Поиск'),
      (CupertinoIcons.square_stack, CupertinoIcons.square_stack_fill, 'Моё'),
      (CupertinoIcons.arrow_down_circle, CupertinoIcons.arrow_down_circle_fill, 'Загрузки'),
      (CupertinoIcons.person_crop_circle, CupertinoIcons.person_crop_circle_fill, 'Профиль'),
    ];

    void select(int i) {
      if (i == tab) {
        keys[i].currentState?.popUntil((r) => r.isFirst);
      } else {
        setState(() => tab = i);
      }
    }

    final out = TransferServer.shared.outgoing;
    final body = Stack(children: [
      _tab(0, const HomeScreen()),
      _tab(1, const SearchScreen()),
      _tab(2, const LibraryScreen()),
      _tab(3, const DownloadsScreen()),
      _tab(4, const SettingsScreen()),
      if (Updater.shared.show)
        Positioned(
          left: 12,
          right: 12,
          top: MediaQuery.paddingOf(context).top + 8,
          child: Center(
            child: Material(
              color: const Color(0xF22C2C2E),
              borderRadius: BorderRadius.circular(14),
              elevation: 6,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 460),
                padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
                child: Row(children: [
                  const Icon(CupertinoIcons.arrow_down_circle_fill, color: AppColors.accent, size: 28),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text(
                          Updater.shared.available != null
                              ? 'Доступна версия ${Updater.shared.available!.version}'
                              : 'Обновление загружено',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      if (Updater.shared.available == null)
                        const Text('Перезапусти Vzor, чтобы применить. Скачивать ничего не нужно.',
                            maxLines: 2, style: TextStyle(fontSize: 12, color: AppColors.secondary))
                      else if (Updater.shared.available!.notes.isNotEmpty)
                        // Two lines here; the whole list of what changed on a tap.
                        GestureDetector(
                          onTap: () => _whatsNew(context, Updater.shared.available!),
                          child: Text.rich(
                            TextSpan(children: [
                              TextSpan(text: Updater.shared.available!.notes.split('\n').first),
                              const TextSpan(text: '  Подробнее', style: TextStyle(color: AppColors.accent)),
                            ]),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, color: AppColors.secondary),
                          ),
                        ),
                    ]),
                  ),
                  TextButton(
                    onPressed: Updater.shared.installing
                        ? null
                        : Updater.shared.available != null
                            ? Updater.shared.install
                            : () => restartForPatch(context),
                    child: Text(Updater.shared.installing
                        ? 'Скачиваю…'
                        : Updater.shared.available != null
                            ? 'Обновить'
                            : 'Перезапустить'),
                  ),
                  IconButton(
                    icon: const Icon(CupertinoIcons.xmark, size: 18, color: AppColors.secondary),
                    onPressed: Updater.shared.dismiss,
                  ),
                ]),
              ),
            ),
          ),
        ),
      if (out != null)
        Positioned(
          left: 16,
          right: 16,
          bottom: 12,
          child: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 420),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: const Color(0xF22C2C2E), borderRadius: BorderRadius.circular(14)),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(out.finished == null ? 'Отправка на «${out.peer}»' : 'Отправлено на «${out.peer}»',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                LinearProgressIndicator(value: out.fraction, color: AppColors.accent, backgroundColor: Colors.white12),
                const SizedBox(height: 4),
                Text(
                    '${formatBytes(out.sent)} из ${formatBytes(out.total)}${out.finished == null && out.speed > 0 ? ' · ${formatBytes(out.speed.round())}/с' : ''}',
                    style: const TextStyle(fontSize: 12, color: AppColors.secondary)),
              ]),
            ),
          ),
        ),
      if (_bgVerification != null && Tizen.on)
        // Seen on a TV: its browser may want an answer from whoever holds the remote.
        Positioned.fill(child: TvVerification(v: _bgVerification!)),
      if (_bgVerification != null && !Tizen.on)
        Positioned(
          left: 0, top: 0,
          child: SizedBox(
            width: 400, height: 600,
            child: Opacity(
              opacity: 0.0,
              child: IgnorePointer(child: VerificationScreen(v: _bgVerification!)),
            ),
          ),
        ),
    ]);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        // The site's check over the whole TV: Back gives it up.
        final check = _bgVerification;
        if (Tizen.on && check != null) return check.finish(null);
        final nav = keys[tab].currentState;
        if (nav != null && await nav.maybePop()) return;
        if (tab != 0) return setState(() => tab = 0);
        _leave();
      },
      child: ListenableBuilder(
        listenable: Listenable.merge([DownloadCenter.shared, Updater.shared, Account.shared]),
        builder: (context, _) {
          final active = DownloadCenter.shared.activeCount;
          Widget icon(int i, bool sel) {
            final w = Icon(sel ? dest[i].$2 : dest[i].$1);
            if (i == 3 && active > 0) return Badge(label: Text('$active'), child: w);
            if (i == 4 && (Updater.shared.available != null || Account.shared.session == null)) {
              return Badge(smallSize: 8, child: w);
            }
            return w;
          }

          return wide
              ? Scaffold(
                  body: Row(children: [
                    FocusScope(
                      node: _rail,
                      onKeyEvent: (_, e) => _edgeKey(e, left: false),
                      // The remote's place: an orange shade under the item, no white frame.
                      child: NoFocusRing(
                      child: Theme(
                      data: Theme.of(context).copyWith(focusColor: AppColors.accent.withValues(alpha: 0.3)),
                      child: NavigationRail(
                      backgroundColor: const Color(0xFF141416),
                      selectedIndex: shown.indexOf(tab),
                      onDestinationSelected: (i) => select(shown[i]),
                      labelType: NavigationRailLabelType.all,
                      indicatorColor: Colors.transparent,
                      selectedIconTheme: const IconThemeData(color: AppColors.accent),
                      selectedLabelTextStyle: const TextStyle(color: AppColors.accent, fontSize: 12),
                      unselectedLabelTextStyle: const TextStyle(color: AppColors.secondary, fontSize: 12),
                      destinations: [
                        for (final i in shown)
                          NavigationRailDestination(icon: icon(i, false), selectedIcon: icon(i, true), label: Text(dest[i].$3)),
                      ],
                    ),
                    ),
                    ),
                    ),
                    Expanded(
                      child: Focus(
                        canRequestFocus: false,
                        skipTraversal: true,
                        onKeyEvent: (_, e) => _edgeKey(e, left: true),
                        child: body,
                      ),
                    ),
                  ]),
                )
              : Scaffold(
                  body: body,
                  bottomNavigationBar: NavigationBar(
                    selectedIndex: shown.indexOf(tab),
                    onDestinationSelected: (i) => select(shown[i]),
                    destinations: [
                      for (final i in shown)
                        NavigationDestination(icon: icon(i, false), selectedIcon: icon(i, true), label: dest[i].$3),
                    ],
                  ),
                );
        },
      ),
    );
  }
}


/// Applies a downloaded code patch: Android relaunches itself, elsewhere the app closes and is opened again.
/// What changed in [u], all of it (the update banner shows two lines).
void _whatsNew(BuildContext context, Update u) {
  showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF1C1C1E),
    builder: (context) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Что нового в ${u.version}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        for (final line in u.notes.split('\n').where((l) => l.trim().isNotEmpty))
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('•  ', style: TextStyle(color: AppColors.accent)),
              Expanded(child: Text(line.trim(), style: const TextStyle(fontSize: 14, height: 1.35))),
            ]),
          ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.accent),
            onPressed: () {
              Navigator.pop(context);
              Updater.shared.install();
            },
            child: const Text('Обновить'),
          ),
        ),
      ]),
    ),
  );
}

Future<void> restartForPatch(BuildContext context) async {
  if (await Updater.shared.restart()) return;
  if (!context.mounted) return;
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Перезапуск'),
      content: const Text('Vzor закроется. Открой его снова, и обновление уже будет на месте.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Позже')),
        TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Закрыть Vzor')),
      ],
    ),
  );
  if (ok == true) {
    await Account.shared.syncNow();
    exit(0);
  }
}

/// The smoke test's whole app: one player on a local file, its state printed every second.
class SmokePlayer extends StatefulWidget {
  const SmokePlayer(this.path, {super.key});
  final String path;

  @override
  State<SmokePlayer> createState() => _SmokePlayerState();
}

class _SmokePlayerState extends State<SmokePlayer> {
  final player = Player();
  late final controller = VideoController(player);

  @override
  void initState() {
    super.initState();
    // ignore: avoid_print
    player.stream.error.listen((e) => print('smoke error $e'));
    player.open(Media(widget.path));
    Stream.periodic(const Duration(seconds: 1)).listen((_) {
      final s = player.state;
      // ignore: avoid_print
      print('smoke t=${s.position.inMilliseconds} playing=${s.playing} size=${s.width}x${s.height} mpv=${Platform.environment['VZOR_MPV']}');
    });
  }

  @override
  Widget build(BuildContext context) =>
      MaterialApp(debugShowCheckedModeBanner: false, home: Scaffold(body: Video(controller: controller)));
}
