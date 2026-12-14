import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show GlobalKey, NavigatorState;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/mendeley_auth.dart';
import 'api/mendeley_client.dart';
import 'api/mendeley_errors.dart';
import 'api/open_access.dart';
import 'api/ai.dart';
import 'api/openalex.dart';
import 'api/scopus.dart';
import 'data/annotations.dart';
import 'data/library_db.dart';
import 'data/rankings.dart';
import 'data/research_db.dart';
import 'services/ai_tasks.dart';
import 'services/demo.dart';
import 'services/pdf_inbox.dart';
import 'services/secrets.dart';
import 'services/listen_handler.dart';
import 'services/speaker.dart';

/// Plain settings (not secret), kept on the device.
class Prefs {
  static const unpaywallEmail = 'unpaywall_email';
  static const mendeleyFolder = 'mendeley_folder';
  static const libraryLink = 'library_link_template';
  static const supervisorLink = 'supervisor_link';
  static const keepPdfsOffline = 'keep_pdfs_offline';
  static const aiProvider = 'ai_provider';
  static const openAiModel = 'ai_openai_model';
  static const researchTopic = 'research_topic';
  static const researchQuestions = 'research_questions';
  static const inclusion = 'research_inclusion';
  static const exclusion = 'research_exclusion';
  static const extractionFields = 'research_extraction_fields';
}

/// What happened when a search result was added to Mendeley.
class AddResult {
  AddResult(this.documentId, {required this.withPdf});
  final String documentId;
  final bool withPdf;
}

/// Everything the screens share: keys, the Mendeley login, the offline library, rankings, voice.
class AppState extends ChangeNotifier {
  AppState({
    required this.secrets,
    required this.auth,
    required this.client,
    required this.library,
    required this.research,
    required this.rankings,
    required this.prefs,
    Speaker? speaker,
  }) : speaker = speaker ?? Speaker();

  static Future<AppState> create() async {
    final prefs = await SharedPreferences.getInstance();
    Demo.load(prefs);
    final secrets = Secrets();
    final auth = MendeleyAuth(secrets);
    final home = await getApplicationSupportDirectory();
    // the demo keeps its own database and files: the person's own are not touched
    final dir = Demo.on ? (await Directory(await Demo.dir()).create(recursive: true)) : home;
    final library = LibraryDb.open(dir.path);
    final state = AppState(
      secrets: secrets,
      auth: auth,
      client: MendeleyClient(auth),
      library: library,
      research: ResearchDb(library.db, p.join(dir.path, 'saved-pdfs')),
      rankings: Rankings(p.join(dir.path, 'rankings')),
      prefs: prefs,
      speaker: Speaker(voicesDir: p.join(home.path, 'voices')),
    );
    await state.rankings.load();
    state.rankings.sampleOnly = Demo.on;
    // builds before 9 put the ranking lists in this folder on every start: so it marks an upgrade
    await state._keepOldLinks(upgrade: Directory(p.join(home.path, 'rankings')).existsSync());
    state.speaker.prepareNeural(); // the English voice, once, in the background
    await ListenHandler.start(state.speaker); // lock screen and headphone controls
    await state.refreshLogin();
    return state;
  }

  /// Before 1.3.0 (9) the library and supervisor links had Warwick defaults; installs from then
  /// keep them as their own settings. New installs start without.
  Future<void> _keepOldLinks({required bool upgrade}) async {
    if (Demo.on || (prefs.getBool('links_kept') ?? false)) return;
    if (upgrade) {
      if (!prefs.containsKey(Prefs.libraryLink)) {
        await prefs.setString(Prefs.libraryLink, 'https://warwick.summon.serialssolutions.com/#!/search?q={doi}');
      }
      if (!prefs.containsKey(Prefs.supervisorLink)) {
        await prefs.setString(Prefs.supervisorLink, 'https://my.wbs.ac.uk/-/profile/me/mytutor/');
      }
    }
    await prefs.setBool('links_kept', true);
  }

  final Secrets secrets;
  final MendeleyAuth auth;

  /// The app's top navigator: for dialogs from places above it (the demo banner).
  final navigator = GlobalKey<NavigatorState>();
  final MendeleyClient client;
  final LibraryDb library;

  /// The shortlist ("Saved") and the search log; kept when signing out of Mendeley.
  final ResearchDb research;

  /// Bumped when the shortlist or the search log changes.
  int savedVersion = 0;
  final Rankings rankings;
  final SharedPreferences prefs;
  final Speaker speaker;

  bool configured = false;
  bool signedIn = false;
  bool hasScopusKey = false;
  bool syncing = false;

  /// Bumped after every sync so lists reload.
  int libraryVersion = 0;

  String get mendeleyFolder => prefs.getString(Prefs.mendeleyFolder) ?? 'DBA Research';
  String get unpaywallEmail => prefs.getString(Prefs.unpaywallEmail) ?? '';
  // ---- AI with the person's own key ----

  AiProvider get aiProvider =>
      AiProvider.values.firstWhere((v) => v.name == prefs.getString(Prefs.aiProvider), orElse: () => AiProvider.claude);
  String get openAiModel => prefs.getString(Prefs.openAiModel) ?? OpenAiClient.defaultModel;

  ResearchProfile get researchProfile => ResearchProfile(
        topic: prefs.getString(Prefs.researchTopic) ?? '',
        questions: prefs.getString(Prefs.researchQuestions) ?? '',
        include: prefs.getString(Prefs.inclusion) ?? '',
        exclude: prefs.getString(Prefs.exclusion) ?? '',
        fields: prefs.getString(Prefs.extractionFields) ?? ResearchProfile.defaultFields,
      );

  late final aiResults = AiResults(prefs);

  /// The client for the chosen AI; throws when its key is missing.
  late Future<AiClient> Function() ai = () async {
    final provider = aiProvider;
    final key = await secrets.read(provider == AiProvider.claude ? Secrets.anthropicKey : Secrets.openAiKey);
    if (key == null) {
      throw AiException('Add your ${provider == AiProvider.claude ? 'Claude (Anthropic)' : 'OpenAI'} API key '
          'in Settings → AI to use this.');
    }
    return provider == AiProvider.claude ? ClaudeClient(key) : OpenAiClient(key, model: openAiModel);
  };

  String get libraryLinkTemplate => prefs.getString(Prefs.libraryLink) ?? '';

  /// An optional link of the user's own, e.g. their university's page for logging supervisor meetings.
  Uri? get supervisorLink {
    final s = prefs.getString(Prefs.supervisorLink)?.trim() ?? '';
    final u = Uri.tryParse(s);
    return s.isEmpty || u == null || !u.hasScheme ? null : u;
  }

  Future<void> setPref(String key, String value) async {
    value.trim().isEmpty ? await prefs.remove(key) : await prefs.setString(key, value.trim());
    notifyListeners();
  }

  Future<void> refreshLogin() async {
    configured = await auth.configured;
    signedIn = await auth.signedIn;
    hasScopusKey = await secrets.read(Secrets.scopusKey) != null;
    notifyListeners();
  }

  Future<ScopusClient> scopus() async {
    final key = await secrets.read(Secrets.scopusKey);
    if (key == null) throw const ScopusException('Enter your Scopus API key in Settings first.');
    return ScopusClient(apiKey: key, instToken: await secrets.read(Secrets.scopusInstToken));
  }

  /// OpenAlex, for the sources of a paper; tests put a fake in.
  late Future<OpenAlex> Function() openAlex = () async => OpenAlex(apiKey: await secrets.read(Secrets.openAlexKey));

  final _sources = <String, Future<PaperSources>>{};

  /// The references of a paper and the papers citing it, found by [doi] or else by [title], with the
  /// journal ratings. Looked up once per paper while the app runs; a failed look-up is tried again.
  Future<PaperSources> sources({String? doi, required String title}) {
    final key = doi?.toLowerCase().trim() ?? title.toLowerCase().trim();
    return _sources[key] ??= _loadSources(doi, title)..catchError((Object _) {
      _sources.remove(key);
      return PaperSources.none;
    });
  }

  Future<PaperSources> _loadSources(String? doi, String title) async {
    final api = await openAlex();
    final work = await api.find(doi: doi, title: title);
    if (work == null) return PaperSources.none;
    final (refs, citing) = await (api.references(work), api.citing(work)).wait;
    for (final a in [...refs, ...citing]) {
      final r = rankings.rate(issn: a.issn, eissn: a.eissn, journal: a.journal);
      a
        ..ajg = r.ajg
        ..vhb = r.vhb;
    }
    return PaperSources(work: work, references: refs, citing: citing);
  }

  /// Download every PDF of the library after a sync, so all of it can be read offline.
  bool get keepPdfsOffline => prefs.getBool(Prefs.keepPdfsOffline) ?? true;

  Future<void> setKeepPdfsOffline(bool on) async {
    await prefs.setBool(Prefs.keepPdfsOffline, on);
    notifyListeners();
    if (on) downloadMissingPdfs();
  }

  /// PDFs being fetched for offline use: (done, total), or null when idle.
  (int, int)? pdfDownload;

  int get missingPdfCount => library.missingPdfs().length;

  /// Fetch the PDFs that are not on this device yet; stops quietly when the network goes away.
  Future<void> downloadMissingPdfs() async {
    if (pdfDownload != null) return;
    final missing = library.missingPdfs();
    if (missing.isEmpty) return;
    pdfDownload = (0, missing.length);
    notifyListeners();
    try {
      for (final (i, f) in missing.indexed) {
        try {
          await library.ensurePdf(client, f);
        } on Offline {
          return;
        } on NotSignedIn {
          return;
        } on MendeleyException {
          // a single broken file should not stop the others
        }
        pdfDownload = (i + 1, missing.length);
        libraryVersion++;
        notifyListeners();
      }
    } finally {
      pdfDownload = null;
      notifyListeners();
    }
  }

  /// A quiet sync when the last one is older than [age] (and then the missing PDFs are fetched).
  Future<void> syncIfOlderThan(Duration age) async {
    if (!signedIn || syncing) return;
    final last = library.lastSync;
    if (last != null && DateTime.now().difference(last) < age) {
      if (keepPdfsOffline) unawaited(downloadMissingPdfs());
      return;
    }
    await _quietSync();
  }

  Future<SyncResult> sync() async {
    if (_running != null) {
      // one at a time; a change made meanwhile is sent by one more round
      _again = true;
      return _running!;
    }
    _syncTimer?.cancel();
    syncing = true;
    notifyListeners();
    final run = _sync();
    _running = run;
    try {
      return await run;
    } finally {
      _running = null;
      syncing = false;
      notifyListeners();
      if (_again) {
        _again = false;
        _scheduleSync(const Duration(seconds: 1));
      }
    }
  }

  Future<SyncResult>? _running;
  bool _again = false;
  Timer? _syncTimer;

  Future<SyncResult> _sync() async {
    try {
      final r = await library.sync(client);
      libraryVersion++;
      if (keepPdfsOffline) downloadMissingPdfs();
      return r;
    } on NotSignedIn {
      await refreshLogin();
      rethrow;
    } on MendeleyException {
      // changes still waiting: try again in a while, by itself
      if (library.pendingCount > 0) _scheduleSync(const Duration(seconds: 20));
      rethrow;
    }
  }

  void _scheduleSync(Duration after) {
    _syncTimer?.cancel();
    if (!signedIn) return;
    _syncTimer = Timer(after, () => sync().then((_) {}, onError: (_) {}));
  }

  /// Changes made on this device that Mendeley has not got yet.
  int get pendingChanges => library.pendingCount;

  /// After a change on this device: show it at once, send it to Mendeley a few seconds later.
  void _changed() {
    libraryVersion++;
    notifyListeners();
    _scheduleSync(const Duration(seconds: 5));
  }

  // --- highlights, notes and paper details; kept here at once, sent by the next sync ---

  List<Annotation> annotations(String documentId) => library.annotations(documentId);

  Annotation addAnnotation(Map<String, dynamic> data) {
    final a = library.addAnnotation(data);
    _changed();
    return a;
  }

  void updateAnnotation(String id, Map<String, dynamic> patch) {
    library.updateAnnotation(id, patch);
    _changed();
  }

  void deleteAnnotation(String id) {
    library.deleteAnnotation(id);
    _changed();
  }

  /// A new Mendeley folder (see [LibraryDb.createFolder]); its id.
  String createFolder(String name, {String? parentId}) {
    final id = library.createFolder(name, parentId: parentId);
    _changed();
    return id;
  }

  /// Puts a paper in a folder or takes it out (see [LibraryDb.setInFolder]).
  void setInFolder(String documentId, String folderId, bool inFolder) {
    library.setInFolder(documentId, folderId, inFolder);
    _changed();
  }

  /// Moves the paper to Mendeley's trash (see [LibraryDb.trashDocument]).
  void trashPaper(String id) {
    if (speaker.paperId == id) speaker.stop();
    library.trashDocument(id);
    _changed();
  }

  /// The PDF of a Mendeley paper was opened: marks it as read, unless it already is (as Mendeley
  /// does). Never marks it unread.
  void markOpened(String id) {
    final p = library.paper(id);
    if (p != null && !p.read) updatePaper(id, {'read': true});
  }

  void updatePaper(String id, Map<String, dynamic> patch) {
    library.updateDocument(id, patch);
    _changed();
  }

  /// Stops what runs in the background, before the app starts again with another state.
  Future<void> close() async {
    _syncTimer?.cancel();
    _wantedTimer?.cancel();
    await speaker.stop();
    library.db.close();
  }

  Future<void> signOut() async {
    _syncTimer?.cancel();
    _wanted.clear();
    _wantedTimer?.cancel();
    await speaker.stop();
    await auth.signOut();
    library.clear(); // the local copy belongs to the account that signed out
    libraryVersion++;
    await refreshLogin();
  }

  /// Saving a different Mendeley app ID or secret signs out: the login belongs to the old app.
  Future<void> saveKeys(Map<String, String?> values) async {
    var mendeleyChanged = false;
    for (final e in values.entries) {
      if (e.key == Secrets.mendeleyClientId || e.key == Secrets.mendeleyClientSecret) {
        if (await secrets.read(e.key) != (e.value?.isEmpty == true ? null : e.value)) mendeleyChanged = true;
      }
      await secrets.write(e.key, e.value?.trim());
    }
    if (mendeleyChanged && signedIn) {
      await signOut();
    } else {
      await refreshLogin();
    }
  }

  /// Adds a search result to Mendeley (details from the Mendeley catalogue, ratings as tags) into
  /// the DBA Research folder, with a free open-access PDF when Unpaywall finds one.
  Future<AddResult> addToMendeley(Article a) async {
    final catalog = a.doi == null ? null : await client.catalogByDoi(a.doi!);
    final doc = await client.createDocument(documentBody(a, catalog));
    final id = doc['id'] as String;
    await client.addToFolder(await client.folderId(mendeleyFolder), id);
    var withPdf = false;
    if (a.doi != null && unpaywallEmail.isNotEmpty) {
      final pdf = await OpenAccess(unpaywallEmail).download(a.doi!);
      if (pdf != null) {
        await client.attachFile(
            id, pdf, pdfFileName(firstAuthor: a.authors.firstOrNull, year: a.year, title: a.title));
        withPdf = true;
      }
    }
    await _quietSync();
    return AddResult(id, withPdf: withPdf);
  }

  /// Uploads a PDF the person picked (for example one downloaded from the library) to a paper.
  Future<void> attachPdf(Paper paper, List<int> bytes) async {
    if (!isPdf(bytes)) throw const MendeleyException('That file is not a PDF.');
    final first = ((paper.doc['authors'] as List?)?.firstOrNull as Map?)?['last_name'] as String?;
    await client.attachFile(paper.id, bytes, pdfFileName(firstAuthor: first, year: paper.year, title: paper.title));
    await _quietSync();
  }

  // ---- a PDF downloaded by hand in the browser, for a Mendeley paper ----

  /// Mendeley papers whose PDF the person is downloading in their browser, with since when.
  final _wanted = <String, DateTime>{};
  final _offered = <String>{}; // Downloads files already offered, not offered again
  Timer? _wantedTimer;
  var _looking = false;

  /// PDFs found in Downloads that wait for the person to say yes; [HomeShell] asks.
  final foundPdfs = ValueNotifier<List<FoundPdf>>(const []);

  /// How long the app looks in Downloads after the browser opened.
  static const wantedFor = Duration(minutes: 20);

  /// The browser is open on [paper]'s publisher: look in Downloads every 5 s for its PDF.
  void awaitPdfInDownloads(Paper paper) {
    if (!canWatchDownloads) return;
    _wanted[paper.id] = DateTime.now();
    _wantedTimer ??= Timer.periodic(const Duration(seconds: 5), (_) => lookInDownloads());
  }

  bool isAwaitingPdf(String paperId) => _wanted.containsKey(paperId);

  Future<void> lookInDownloads() async {
    if (_looking) return;
    _looking = true;
    try {
      final now = DateTime.now();
      _wanted.removeWhere((id, since) => now.difference(since) > wantedFor || library.paper(id) == null);
      if (_wanted.isEmpty) {
        _wantedTimer?.cancel();
        _wantedTimer = null;
        return;
      }
      final papers = [for (final id in _wanted.keys) library.paper(id)!];
      final since = _wanted.values.reduce((a, b) => a.isBefore(b) ? a : b);
      final found = await findDownloadedFor(papers,
          since: since, title: (p) => p.title, doi: (p) => p.doi, skip: _offered);
      if (found.isEmpty) return;
      for (final (paper, file) in found) {
        _offered.add(file.path);
        _wanted.remove(paper.id);
      }
      foundPdfs.value = [...foundPdfs.value, for (final (paper, file) in found) FoundPdf(paper, file)];
    } finally {
      _looking = false;
    }
  }

  /// The person answered for [found]: attach it to the paper in Mendeley, or leave it.
  Future<void> answerFoundPdf(FoundPdf found, {required bool attach}) async {
    foundPdfs.value = [...foundPdfs.value]..remove(found);
    if (attach) await attachPdf(found.paper, await found.file.readAsBytes());
  }

  /// Puts [bytes] in place of the paper's PDF(s) in Mendeley (see [LibraryDb.replacePdf]).
  Future<void> replacePdf(Paper paper, List<int> bytes) async {
    if (!isPdf(bytes)) throw const MendeleyException('That file is not a PDF.');
    final first = ((paper.doc['authors'] as List?)?.firstOrNull as Map?)?['last_name'] as String?;
    await library.replacePdf(
        client, paper, bytes, pdfFileName(firstAuthor: first, year: paper.year, title: paper.title));
    await _quietSync();
  }

  /// Removes the paper's PDF(s) in Mendeley and here (see [LibraryDb.removePdf]).
  Future<void> removePdf(Paper paper) async {
    await library.removePdf(client, paper);
    await _quietSync();
  }

  Future<void> _quietSync() async {
    try {
      await sync();
    } on MendeleyException {
      // the next sync picks it up
    }
  }

  /// Ratings for a Mendeley paper, from its ISSN or journal name.
  ({String? ajg, String? vhb}) rate(Paper paper) => rankings.rate(
      issn: formatIssn(paper.identifiers['issn'] as String?),
      eissn: formatIssn(paper.identifiers['eissn'] as String?),
      journal: paper.source);

  /// DOIs and Scopus ids already in the Mendeley library, to mark search results.
  ({Set<String> dois, Set<String> eids}) libraryIds() {
    final dois = <String>{}, eids = <String>{};
    for (final paper in library.papers()) {
      if (paper.doi != null) dois.add(paper.doi!.toLowerCase());
      final eid = paper.identifiers['scopus'];
      if (eid is String) eids.add(eid);
    }
    return (dois: dois, eids: eids);
  }

  void rankingsChanged() => notifyListeners();

  void savedChanged() {
    savedVersion++;
    notifyListeners();
  }

  // --- shortlist ("Saved"), as in the desktop app ---

  void saveArticle(Article a) {
    research.save(a);
    savedChanged();
  }

  void removeSaved(String eid) {
    research.remove(eid);
    savedChanged();
  }

  /// A free open-access PDF first. Without one, the article waits for a PDF the person downloads
  /// from the library by hand ([libraryUrl] is opened by the screen); returns whether a PDF came.
  Future<bool> fetchPdf(SavedArticle a) async {
    if (a.doi != null && unpaywallEmail.isNotEmpty) {
      final pdf = await OpenAccess(unpaywallEmail).download(a.doi!);
      if (pdf != null) {
        await research.storePdf(a.eid, pdf);
        savedChanged();
        return true;
      }
    }
    research.setAwaiting(a.eid, true);
    savedChanged();
    return false;
  }

  void cancelWaiting(SavedArticle a) {
    research.setAwaiting(a.eid, false);
    savedChanged();
  }

  Future<void> storeSavedPdf(SavedArticle a, List<int> bytes) async {
    if (!isPdf(bytes)) throw const MendeleyException('That file is not a PDF.');
    await research.storePdf(a.eid, bytes);
    savedChanged();
  }

  /// Files PDFs found in Downloads for articles waiting for one; returns their titles.
  Future<List<String>> checkDownloads() async {
    final waiting = research.saved().where((a) => a.status == SavedStatus.awaitingPdf).toList();
    final found = await findDownloadedPdfs(waiting);
    for (final (a, file) in found) {
      await research.storePdf(a.eid, await file.readAsBytes());
    }
    if (found.isNotEmpty) savedChanged();
    return [for (final (a, _) in found) a.title];
  }

  /// Creates the Mendeley document once (folder, catalogue details, ratings as tags) and uploads
  /// the stored PDF once. Returns whether a PDF was uploaded now.
  Future<bool> savedToMendeley(SavedArticle a) async {
    var docId = a.mendeleyId;
    if (docId == null) {
      final article = a.toArticle();
      final catalog = a.doi == null ? null : await client.catalogByDoi(a.doi!);
      docId = (await client.createDocument(documentBody(article, catalog)))['id'] as String;
      research.setMendeley(a.eid, docId, withPdf: false);
      await client.addToFolder(await client.folderId(mendeleyFolder), docId);
    }
    var uploaded = false;
    if (a.hasPdf && !a.pdfInMendeley) {
      await client.attachFile(docId, await File(a.pdfPath!).readAsBytes(), a.fileName);
      research.setMendeley(a.eid, docId, withPdf: true);
      uploaded = true;
    }
    savedChanged();
    await _quietSync();
    return uploaded;
  }
}

/// A PDF in Downloads that looks like [paper]'s.
class FoundPdf {
  const FoundPdf(this.paper, this.file);

  final Paper paper;
  final File file;

  String get fileName => file.uri.pathSegments.last;
}

/// What OpenAlex knows of a paper's sources; [work] is null when it does not know the paper.
class PaperSources {
  const PaperSources({this.work, this.references = const [], this.citing = const []});

  static const none = PaperSources();

  final OpenAlexWork? work;
  final List<Article> references;
  final List<Article> citing;

  /// References in the paper's list that OpenAlex could not match to a work.
  int get unmatched => (work?.references.length ?? 0) - references.length;
}
