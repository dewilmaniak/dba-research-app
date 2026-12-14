import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'api/mendeley_errors.dart';
import 'app_state.dart';
import 'screens/bug_report_dialog.dart';
import 'screens/history_screen.dart';
import 'screens/library_screen.dart';
import 'screens/listen_bar.dart';
import 'screens/saved_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_screen.dart';
import 'services/bug_report.dart';
import 'services/demo.dart';
import 'screens/demo_banner.dart';
import 'theme.dart';

Future<void> main() async {
  // every HTTP client of the app goes through the switch: in the demo, Mendeley, Scopus and Claude
  // are answered inside the app
  http.runWithClient(() async {
    WidgetsFlutterBinding.ensureInitialized();
    BugReports.watchErrors();
    final app = ValueNotifier(await AppState.create());
    Demo.restart = () async {
      final old = app.value;
      app.value = await AppState.create();
      await old.close();
    };
    runApp(ValueListenableBuilder(
      valueListenable: app,
      builder: (_, a, _) => DbaResearchApp(key: ObjectKey(a), app: a),
    ));
  }, SwitchingClient.new);
}

/// Store screenshots are taken in the demo, without its banner (--dart-define=SCREENSHOTS=true).
bool get _banner => Demo.on && !const bool.fromEnvironment('SCREENSHOTS');

class DbaResearchApp extends StatelessWidget {
  const DbaResearchApp({super.key, required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) => MaterialApp(
        navigatorKey: app.navigator,
        title: 'DBA Companion',
        debugShowCheckedModeBanner: false,
        theme: appTheme(Brightness.light),
        darkTheme: appTheme(Brightness.dark),
        home: HomeShell(app: app),
        // the listen controls stay visible on every screen while a paper is read aloud
        // (in an Overlay of its own: the bar sits outside the navigator, and its tooltips need one)
        // (inside a RepaintBoundary: what "Report bug" takes its screenshot of)
        builder: (context, child) => RepaintBoundary(
          key: BugReports.boundary,
          child: Overlay.wrap(
            child: Column(children: [
              if (_banner) DemoBanner(navigator: app.navigator),
              // the banner takes the room under the status bar
              Expanded(child: _banner ? MediaQuery.removePadding(context: context, removeTop: true, child: child!) : child!),
              ListenBar(speaker: app.speaker),
            ]),
          ),
        ),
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
  final _navigators = List.generate(5, (_) => GlobalKey<NavigatorState>());

  /// A section picked: shown as it was left; picked again while shown, back to its start.
  void _select(int i) {
    if (i == _tab) {
      _navigators[i].currentState?.popUntil((r) => r.isFirst);
    } else {
      setState(() => _tab = i);
    }
  }
  /// "Report bug": says which screen is shown, then asks.
  void _reportBug() {
    final detail = _navigators[_tab].currentState?.canPop() ?? false;
    BugReports.section = '${_destinations[_tab].$3}${detail ? ' (a page opened from it)' : ''}';
    reportBug(context);
  }

  var _asking = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    widget.app.foundPdfs.addListener(_askAboutFound);
    // back from the background (a phone app is rarely started anew): bring the library and its
    // PDFs up to date, so they are there offline later
    _lifecycle = AppLifecycleListener(onResume: () {
      widget.app.syncIfOlderThan(const Duration(minutes: 5));
      widget.app.lookInDownloads();
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.app.foundPdfs.removeListener(_askAboutFound);
    super.dispose();
  }

  /// A PDF the person downloaded in the browser was found in Downloads: attach it to the paper in
  /// Mendeley only when they say so.
  Future<void> _askAboutFound() async {
    if (_asking || !mounted) return;
    final found = widget.app.foundPdfs.value.firstOrNull;
    if (found == null) return;
    _asking = true;
    try {
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.picture_as_pdf_outlined),
          title: const Text('PDF found in Downloads'),
          content: Text('Attach “${found.fileName}” to\n“${found.paper.title}” in Mendeley?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Attach')),
          ],
        ),
      );
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      try {
        await widget.app.answerFoundPdf(found, attach: yes == true);
        if (yes == true) messenger?.showSnackBar(const SnackBar(content: Text('PDF attached in Mendeley.')));
      } on MendeleyException catch (e) {
        messenger?.showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      _asking = false;
    }
    if (mounted) unawaited(_askAboutFound()); // the next one, if more were found
  }

  static const _destinations = [
    (Icons.search_rounded, Icons.search_rounded, 'Search'),
    (Icons.bookmark_border_rounded, Icons.bookmark_rounded, 'Saved'),
    (Icons.auto_stories_outlined, Icons.auto_stories_rounded, 'Library'),
    (Icons.history_rounded, Icons.history_rounded, 'History'),
    (Icons.tune_rounded, Icons.tune_rounded, 'Settings'),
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
    // each section keeps its own pages (a paper, the reader) beside the sidebar
    final body = PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _navigators[_tab].currentState?.maybePop();
      },
      child: IndexedStack(index: _tab, children: [
        for (final (i, page) in pages.indexed)
          Navigator(
            key: _navigators[i],
            onGenerateRoute: (_) => PageRouteBuilder<void>(pageBuilder: (_, _, _) => page),
          ),
      ]),
    );
    final width = MediaQuery.sizeOf(context).width;
    if (width >= 760) {
      return Scaffold(
        body: Row(children: [
          ListenableBuilder(
            listenable: widget.app,
            builder: (context, _) => _Sidebar(
              destinations: _destinations,
              selected: _tab,
              onReportBug: _reportBug,
              supervisorLink: widget.app.supervisorLink,
              expanded: width >= 1100,
              onSelect: _select,
            ),
          ),
          Expanded(child: body),
        ]),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant))),
        child: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: _select,
          destinations: [
            for (final (icon, selected, label) in _destinations)
              NavigationDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: label),
          ],
        ),
      ),
    );
  }
}

/// The navy bar on the left on computers and tablets: the app's name on top, then the sections.
/// Wide windows show names beside the icons, narrower ones names below them.
class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.destinations,
    required this.selected,
    required this.expanded,
    required this.onSelect,
    required this.onReportBug,
    required this.supervisorLink,
  });

  final List<(IconData, IconData, String)> destinations;
  final int selected;
  final bool expanded;
  final ValueChanged<int> onSelect;
  final VoidCallback onReportBug;
  final Uri? supervisorLink;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: expanded ? 216 : 84,
      color: dark ? const Color(0xFF07101D) : Brand.navy,
      child: SafeArea(
        right: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: 18),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: expanded ? 18 : 0),
            child: Row(mainAxisAlignment: expanded ? MainAxisAlignment.start : MainAxisAlignment.center, children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.asset('assets/brand/logo.png', width: 40, height: 40, filterQuality: FilterQuality.medium),
              ),
              if (expanded) ...[
                const SizedBox(width: 10),
                // larger iPad text must not overflow the sidebar
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('DBA Companion',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.titleSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w700, letterSpacing: -0.2)),
                    Text('Your research companion',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.labelSmall?.copyWith(color: Colors.white54)),
                  ]),
                ),
              ],
            ]),
          ),
          const SizedBox(height: 26),
          for (final (i, (icon, selectedIcon, label)) in destinations.indexed)
            if (i < destinations.length - 1) _item(context, i, icon, selectedIcon, label),
          const Spacer(),
          _link(context, Icons.bug_report_outlined, 'Report bug', 'Bug', 'Send a screenshot and what went wrong',
              onReportBug, outside: false),
          if (supervisorLink case final link?)
            _link(context, Icons.event_note_rounded, 'Supervisor meeting', 'Supervisor',
                'Log a meeting with your supervisor', () => launchUrl(link, mode: LaunchMode.externalApplication)),
          const SizedBox(height: 2),
          _item(context, destinations.length - 1, destinations.last.$1, destinations.last.$2, destinations.last.$3),
          const SizedBox(height: 14),
        ]),
      ),
    );
  }

  /// A link out of the app (opens in the browser), looking like the sections but with an arrow.
  Widget _link(BuildContext context, IconData icon, String label, String short, String tooltip, VoidCallback onTap,
      {bool outside = true}) {
    final t = Theme.of(context).textTheme;
    const color = Colors.white70;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: expanded ? 10 : 8, vertical: 2),
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: Colors.white.withValues(alpha: 0.06),
          onTap: onTap,
          child: Container(
            height: expanded ? 42 : 58,
            padding: EdgeInsets.symmetric(horizontal: expanded ? 12 : 0),
            alignment: expanded ? Alignment.centerLeft : Alignment.center,
            child: expanded
                ? Row(children: [
                    Icon(icon, size: 21, color: color),
                    const SizedBox(width: 12),
                    Expanded(child: Text(label, style: t.bodyMedium?.copyWith(color: color, fontWeight: FontWeight.w500))),
                    if (outside) const Icon(Icons.north_east_rounded, size: 14, color: Colors.white38),
                  ])
                : Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, size: 22, color: color),
                    const SizedBox(height: 4),
                    Text(short,
                        style: t.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w500, fontSize: 11)),
                  ]),
          ),
        ),
      ),
    );
  }

  Widget _item(BuildContext context, int i, IconData icon, IconData selectedIcon, String label) {
    final on = i == selected;
    final t = Theme.of(context).textTheme;
    final color = on ? Colors.white : Colors.white70;
    final content = expanded
        ? Row(children: [
            Icon(on ? selectedIcon : icon, size: 21, color: color),
            const SizedBox(width: 12),
            Text(label, style: t.bodyMedium?.copyWith(color: color, fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
          ])
        : Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(on ? selectedIcon : icon, size: 22, color: color),
            const SizedBox(height: 4),
            Text(label,
                style: t.labelSmall?.copyWith(color: color, fontWeight: on ? FontWeight.w700 : FontWeight.w500, fontSize: 11)),
          ]);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: expanded ? 10 : 8, vertical: 2),
      child: Material(
        color: on ? Brand.navyLight : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => onSelect(i),
          hoverColor: Colors.white.withValues(alpha: 0.06),
          child: Container(
            height: expanded ? 42 : 58,
            padding: EdgeInsets.symmetric(horizontal: expanded ? 12 : 0),
            alignment: expanded ? Alignment.centerLeft : Alignment.center,
            decoration: on
                ? const BoxDecoration(border: Border(left: BorderSide(color: Brand.blueDark, width: 3)))
                : null,
            child: Semantics(selected: on, button: true, label: label, child: content),
          ),
        ),
      ),
    );
  }
}
