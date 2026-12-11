import 'package:flutter/material.dart';

import 'app_state.dart';
import 'screens/history_screen.dart';
import 'screens/library_screen.dart';
import 'screens/listen_bar.dart';
import 'screens/saved_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final app = await AppState.create();
  runApp(DbaResearchApp(app: app));
}

const _accent = Color(0xFF5B2A86); // same purple as the desktop app

class DbaResearchApp extends StatelessWidget {
  const DbaResearchApp({super.key, required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'DBA Research',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(colorSchemeSeed: _accent),
        darkTheme: ThemeData(colorSchemeSeed: _accent, brightness: Brightness.dark),
        home: HomeShell(app: app),
        // the listen controls stay visible on every screen while a paper is read aloud
        builder: (context, child) => Column(children: [
          Expanded(child: child!),
          ListenBar(speaker: app.speaker),
        ]),
      );
}

/// Navigation beside the content on tablets and computers, at the bottom on phones.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.app});

  final AppState app;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  var _tab = 0;

  static const _destinations = [
    (Icons.travel_explore_outlined, Icons.travel_explore, 'Search'),
    (Icons.bookmarks_outlined, Icons.bookmarks, 'Saved'),
    (Icons.library_books_outlined, Icons.library_books, 'Mendeley'),
    (Icons.history, Icons.history, 'History'),
    (Icons.settings_outlined, Icons.settings, 'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    final pages = [
      SearchScreen(app: widget.app, openSettings: () => setState(() => _tab = 4)),
      SavedScreen(app: widget.app),
      LibraryScreen(app: widget.app, openSettings: () => setState(() => _tab = 4)),
      HistoryScreen(app: widget.app),
      SettingsScreen(app: widget.app),
    ];
    final body = IndexedStack(index: _tab, children: pages);
    if (MediaQuery.sizeOf(context).width >= 760) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: _tab,
            labelType: NavigationRailLabelType.all,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: [
              for (final (icon, selected, label) in _destinations)
                NavigationRailDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: Text(label)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ]),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          for (final (icon, selected, label) in _destinations)
            NavigationDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: label),
        ],
      ),
    );
  }
}
