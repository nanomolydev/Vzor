import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'core/diag.dart';
import 'core/site.dart';
import 'core/store.dart';
import 'ui/catalog.dart';
import 'ui/home.dart';
import 'ui/web_player.dart';
import 'ui/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await Diag.start();
  await WatchStore.shared.load();
  Diag.log('app', 'launch');
  runApp(const KinoGoApp());
}

final navKey = GlobalKey<NavigatorState>();

class KinoGoApp extends StatelessWidget {
  const KinoGoApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(seedColor: AppColors.accent, brightness: Brightness.dark).copyWith(
      primary: AppColors.accent,
      surface: AppColors.bg,
    );
    return MaterialApp(
      title: 'KinoGo',
      navigatorKey: navKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: AppColors.bg,
        appBarTheme: const AppBarTheme(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent),
        navigationBarTheme: const NavigationBarThemeData(backgroundColor: AppColors.card),
        useMaterial3: true,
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

class _RootScreenState extends State<RootScreen> {
  int tab = 0;
  final keys = List.generate(3, (_) => GlobalKey<NavigatorState>());
  bool showingVerification = false;

  @override
  void initState() {
    super.initState();
    SiteClient.shared.verification.addListener(_verify);
  }

  @override
  void dispose() {
    SiteClient.shared.verification.removeListener(_verify);
    super.dispose();
  }

  void _verify() {
    final v = SiteClient.shared.verification.value;
    if (v == null || showingVerification) return;
    showingVerification = true;
    navKey.currentState!
        .push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => VerificationScreen(v: v)))
        .whenComplete(() => showingVerification = false);
  }

  Widget _tab(int i, Widget root) => Offstage(
        offstage: tab != i,
        child: Navigator(key: keys[i], onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => root)),
      );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    const dest = [
      (Icons.home_outlined, Icons.home, 'Главная'),
      (Icons.grid_view_outlined, Icons.grid_view, 'Каталог'),
      (Icons.search, Icons.search, 'Поиск'),
    ];
    void select(int i) {
      if (i == tab) {
        keys[i].currentState?.popUntil((r) => r.isFirst);
      } else {
        setState(() => tab = i);
      }
    }

    final body = Stack(children: [
      _tab(0, const HomeScreen()),
      _tab(1, const CatalogScreen()),
      _tab(2, const SearchScreen()),
    ]);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final nav = keys[tab].currentState;
        if (nav != null && await nav.maybePop()) return;
        if (tab != 0) setState(() => tab = 0);
      },
      child: wide
          ? Scaffold(
              body: Row(children: [
                NavigationRail(
                  backgroundColor: AppColors.card,
                  selectedIndex: tab,
                  onDestinationSelected: select,
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    for (final d in dest)
                      NavigationRailDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: Text(d.$3)),
                  ],
                ),
                Expanded(child: body),
              ]),
            )
          : Scaffold(
              body: body,
              bottomNavigationBar: NavigationBar(
                selectedIndex: tab,
                onDestinationSelected: select,
                destinations: [
                  for (final d in dest) NavigationDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: d.$3),
                ],
              ),
            ),
    );
  }
}
