import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:local_auth/local_auth.dart';
import 'package:video_player/video_player.dart';
import 'core.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final s = AppState();
  runApp(MaterialApp(
    title: 'Saathi AI',
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFFF4B63F), brightness: Brightness.dark),
    home: Boot(s),
  ));
}

/// Pehle screen dikhati hai, phir andar ka data load karti hai (15 sec se zyada nahi rukti).
class Boot extends StatefulWidget {
  final AppState s;
  const Boot(this.s, {super.key});
  @override
  State<Boot> createState() => _BootState();
}

class _BootState extends State<Boot> {
  bool done = false;
  @override
  void initState() { super.initState(); _go(); }
  Future<void> _go() async {
    try {
      await widget.s.load().timeout(const Duration(seconds: 15));
    } catch (e) {
      widget.s.status = 'Start error: $e';
    }
    if (mounted) setState(() => done = true);
  }
  @override
  Widget build(BuildContext c) => done
      ? Gate(widget.s)
      : Scaffold(
          body: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              ListenableBuilder(listenable: widget.s, builder: (c, _) => Text(widget.s.boot)),
            ]),
          ),
        );
}

/// App lock: fingerprint/PIN, aur background mein jaate hi dobara lock.
class Gate extends StatefulWidget {
  final AppState s;
  const Gate(this.s, {super.key});
  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> with WidgetsBindingObserver {
  bool ok = false;
  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); _auth(); }
  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState st) {
    if (st == AppLifecycleState.paused && widget.s.lock) setState(() => ok = false);
    if (st == AppLifecycleState.resumed && !ok) _auth();
  }
  Future<void> _auth() async {
    if (!widget.s.lock) { setState(() => ok = true); return; }
    try {
      final r = await LocalAuthentication().authenticate(
          localizedReason: 'Saathi AI kholne ke liye', options: const AuthenticationOptions(stickyAuth: true));
      if (mounted) setState(() => ok = r);
    } catch (_) {}
  }
  @override
  Widget build(BuildContext c) => ok
      ? Home(widget.s)
      : Scaffold(body: Center(child: FilledButton(onPressed: _auth, child: const Text('Unlock'))));
}

class Home extends StatefulWidget {
  final AppState s;
  const Home(this.s, {super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int i = 0;
  @override
  Widget build(BuildContext c) => Scaffold(
        body: SafeArea(child: IndexedStack(index: i, children: [TalkTab(widget.s), VideoTab(widget.s), PlanTab(widget.s), SetupTab(widget.s)])),
        bottomNavigationBar: NavigationBar(
          selectedIndex: i,
          onDestinationSelected: (v) => setState(() => i = v),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.mic), label: 'Baat'),
            NavigationDestination(icon: Icon(Icons.movie), label: 'Video'),
            NavigationDestination(icon: Icon(Icons.event), label: 'Plan'),
            NavigationDestination(icon: Icon(Icons.settings), label: 'Setup'),
          ],
        ),
      );
}

String _lbl(Map a) => switch (a['a']) {
      'open' => 'Kholo: ${a['u']}',
      'search' => 'Search: ${a['q']}',
      'call' => 'Call: ${a['n']}',
      'wa' => 'WhatsApp: ${a['n']}',
      'video' => 'Video: ${a['op']}',
      _ => '${a['a']}',
    };

class TalkTab extends StatelessWidget {
  final AppState s;
  const TalkTab(this.s, {super.key});
  @override
  Widget build(BuildContext c) => ListenableBuilder(
        listenable: s,
        builder: (c, _) => Column(children: [
          Expanded(
            child: s.msgs.isEmpty
                ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Mic dabao aur bolo: "kal subah 7 baje meeting add karo" ya "video ke pehle 10 second kaat do".', textAlign: TextAlign.center)))
                : ListView(reverse: true, padding: const EdgeInsets.all(12), children: [for (final m in s.msgs.reversed) _Bubble(s, m)]),
          ),
          Text(s.status),
          const SizedBox(height: 6),
          IconButton.filled(iconSize: 40, onPressed: () => s.listen(s.send), icon: Icon(s.listening ? Icons.stop : Icons.mic)),
          const SizedBox(height: 12),
        ]),
      );
}

class _Bubble extends StatelessWidget {
  final AppState s;
  final Msg m;
  const _Bubble(this.s, this.m);
  @override
  Widget build(BuildContext c) {
    final me = m.role == 'user';
    return Align(
      alignment: me ? Alignment.centerRight : Alignment.centerLeft,
      child: Card(
        color: me ? Theme.of(c).colorScheme.primaryContainer : (m.role == 'err' ? Theme.of(c).colorScheme.errorContainer : null),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(m.text),
            if (m.acts.isNotEmpty) Wrap(spacing: 6, children: [for (final a in m.acts) ActionChip(label: Text(_lbl(a)), onPressed: () => s.run(a))]),
          ]),
        ),
      ),
    );
  }
}

class VideoTab extends StatefulWidget {
  final AppState s;
  const VideoTab(this.s, {super.key});
  @override
  State<VideoTab> createState() => _VideoTabState();
}

class _VideoTabState extends State<VideoTab> {
  VideoPlayerController? vc;
  String? shown;
  AppState get s => widget.s;
  @override
  void dispose() { vc?.dispose(); super.dispose(); }

  Future<String?> _pick() async => (await FilePicker.platform.pickFiles(type: FileType.video))?.files.single.path;

  void _sync() {
    if (s.video == shown) return;
    shown = s.video;
    vc?.dispose();
    vc = null;
    if (shown != null) {
      vc = VideoPlayerController.file(File(shown!))..initialize().then((_) { if (mounted) setState(() {}); });
    }
  }

  Future<void> _trim() async {
    final a = TextEditingController(text: '0'), b = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Trim'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: a, decoration: const InputDecoration(labelText: 'Shuru (sec ya 0:05)')),
          TextField(controller: b, decoration: const InputDecoration(labelText: 'Khatam (sec ya 0:15)')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Kato')),
        ],
      ),
    );
    if (ok == true) s.editVideo({'op': 'trim', 's': a.text, 'e': b.text});
  }

  @override
  Widget build(BuildContext c) => ListenableBuilder(
        listenable: s,
        builder: (c, _) {
          _sync();
          final has = s.video != null;
          return ListView(padding: const EdgeInsets.all(12), children: [
            FilledButton.icon(
              onPressed: () async { final p = await _pick(); if (p != null) { s.video = p; s.videoMsg = null; s.refresh(); } },
              icon: const Icon(Icons.video_library),
              label: const Text('Video chuno'),
            ),
            if (vc != null && vc!.value.isInitialized) ...[
              const SizedBox(height: 8),
              AspectRatio(aspectRatio: vc!.value.aspectRatio, child: VideoPlayer(vc!)),
              IconButton(
                onPressed: () { vc!.value.isPlaying ? vc!.pause() : vc!.play(); setState(() {}); },
                icon: Icon(vc!.value.isPlaying ? Icons.pause : Icons.play_arrow),
              ),
            ],
            Wrap(spacing: 8, children: [
              ActionChip(label: const Text('Trim'), onPressed: has ? _trim : null),
              ActionChip(label: const Text('2x tez'), onPressed: has ? () => s.editVideo({'op': 'speed', 'f': 2}) : null),
              ActionChip(label: const Text('0.5x slow'), onPressed: has ? () => s.editVideo({'op': 'speed', 'f': 0.5}) : null),
              ActionChip(label: const Text('Mute'), onPressed: has ? () => s.editVideo({'op': 'mute'}) : null),
              ActionChip(label: const Text('Rotate'), onPressed: has ? () => s.editVideo({'op': 'rotate'}) : null),
              ActionChip(label: const Text('Compress'), onPressed: has ? () => s.editVideo({'op': 'compress'}) : null),
              ActionChip(
                label: const Text('Dusri video jodo'),
                onPressed: has ? () async { final p = await _pick(); if (p != null) s.editVideo({'op': 'merge', 'with': p}); } : null,
              ),
            ]),
            if (s.videoMsg != null) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(s.videoMsg!)),
            if (has)
              OutlinedButton(
                onPressed: () async {
                  try { await Gal.putVideo(s.video!); s.videoMsg = 'Gallery mein save ho gayi'; } catch (e) { s.videoMsg = '$e'; }
                  s.refresh();
                },
                child: const Text('Gallery mein save karo'),
              ),
            const SizedBox(height: 8),
            const Text('Baat tab mein bhi bol sakte ho: "pehle 10 second kaat do", "2x tez karo".'),
          ]);
        },
      );
}

class PlanTab extends StatelessWidget {
  final AppState s;
  const PlanTab(this.s, {super.key});

  Future<void> _add(BuildContext c) async {
    final t = TextEditingController();
    final ok = await showDialog<bool>(
      context: c,
      builder: (x) => AlertDialog(
        title: const Text('Naya kaam'),
        content: TextField(controller: t, decoration: const InputDecoration(labelText: 'Kaam')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(x, true), child: const Text('Aage')),
        ],
      ),
    );
    if (ok != true || t.text.trim().isEmpty || !c.mounted) return;
    final d = await showDatePicker(context: c, initialDate: DateTime.now(), firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime.now().add(const Duration(days: 730)));
    if (d == null || !c.mounted) { s.addTask(t.text.trim(), null); return; }
    final tm = await showTimePicker(context: c, initialTime: TimeOfDay.now());
    s.addTask(t.text.trim(), DateTime(d.year, d.month, d.day, tm?.hour ?? 9, tm?.minute ?? 0));
  }

  @override
  Widget build(BuildContext c) => ListenableBuilder(
        listenable: s,
        builder: (c, _) {
          final l = [...s.tasks]..sort((a, b) => (a.at ?? DateTime(2100)).compareTo(b.at ?? DateTime(2100)));
          return Scaffold(
            floatingActionButton: FloatingActionButton(onPressed: () => _add(c), child: const Icon(Icons.add)),
            body: ListView(padding: const EdgeInsets.all(12), children: [
              OutlinedButton(
                onPressed: () {
                  final p = l.where((t) => !t.done).map((t) => '${t.title}${t.at != null ? ' (${t.at})' : ''}').join(', ');
                  s.send('Mere pending kaam: $p. Inse aaj ka simple din ka plan banao.');
                  ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content: Text('Baat tab mein dekho')));
                },
                child: const Text('AI se din ka plan banao'),
              ),
              if (l.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Abhi koi kaam nahi. + dabao ya bolo: "kal 5 baje gym add karo".')),
              for (final t in l)
                CheckboxListTile(
                  value: t.done,
                  onChanged: (_) => s.toggle(t),
                  title: Text(t.title, style: TextStyle(decoration: t.done ? TextDecoration.lineThrough : null)),
                  subtitle: Text(t.at?.toString().substring(0, 16) ?? 'Time nahi'),
                  secondary: IconButton(onPressed: () => s.removeTask(t), icon: const Icon(Icons.delete_outline)),
                ),
            ]),
          );
        },
      );
}

class SetupTab extends StatefulWidget {
  final AppState s;
  const SetupTab(this.s, {super.key});
  @override
  State<SetupTab> createState() => _SetupTabState();
}

class _SetupTabState extends State<SetupTab> {
  AppState get s => widget.s;
  late final Map<String, TextEditingController> k = {for (final p in ['claude', 'gemini', 'openai']) p: TextEditingController(text: s.keys[p] ?? '')};
  late final Map<String, TextEditingController> m = {for (final p in ['claude', 'gemini', 'openai']) p: TextEditingController(text: s.models[p])};

  Widget _f(String l, TextEditingController c, {bool secret = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: TextField(controller: c, obscureText: secret, enableSuggestions: !secret, autocorrect: !secret, decoration: InputDecoration(labelText: l, border: const OutlineInputBorder())),
      );

  Widget _sw(String t, bool v, void Function(bool) f) => SwitchListTile(title: Text(t), value: v, onChanged: (x) => setState(() => f(x)));

  @override
  Widget build(BuildContext c) => ListView(padding: const EdgeInsets.all(12), children: [
        DropdownButtonFormField<String>(
          value: s.prov,
          decoration: const InputDecoration(labelText: 'AI', border: OutlineInputBorder()),
          items: const [DropdownMenuItem(value: 'claude', child: Text('Claude')), DropdownMenuItem(value: 'gemini', child: Text('Gemini')), DropdownMenuItem(value: 'openai', child: Text('ChatGPT'))],
          onChanged: (v) => setState(() => s.prov = v!),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          value: s.lang,
          decoration: const InputDecoration(labelText: 'Bolne ki bhasha', border: OutlineInputBorder()),
          items: const [DropdownMenuItem(value: 'en_IN', child: Text('Hinglish / English (India)')), DropdownMenuItem(value: 'hi_IN', child: Text('Hindi')), DropdownMenuItem(value: 'en_US', child: Text('English (US)'))],
          onChanged: (v) => setState(() => s.lang = v!),
        ),
        const SizedBox(height: 8),
        _f('Claude API key', k['claude']!, secret: true),
        _f('Gemini API key', k['gemini']!, secret: true),
        _f('OpenAI API key', k['openai']!, secret: true),
        _f('Claude model', m['claude']!),
        _f('Gemini model', m['gemini']!),
        _f('OpenAI model', m['openai']!),
        const Divider(),
        const Text('Privacy'),
        _sw('App lock (fingerprint / PIN)', s.lock, (v) => s.lock = v),
        _sw('Chat history save karo (encrypted)', s.saveChats, (v) => s.saveChats = v),
        _sw('Bolna phone par hi samjho (offline language pack chahiye)', s.onDevice, (v) => s.onDevice = v),
        _sw('AI ko mere tasks dikhao', s.shareTasks, (v) => s.shareTasks = v),
        _sw('Jawab ke baad khud sunna shuru karo', s.auto, (v) => s.auto = v),
        FilledButton(
          onPressed: () async {
            for (final p in k.keys) { s.keys[p] = k[p]!.text.trim(); s.models[p] = m[p]!.text.trim().isEmpty ? s.models[p]! : m[p]!.text.trim(); }
            await s.saveCfg();
            if (c.mounted) ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content: Text('Save ho gaya')));
          },
          child: const Text('Save'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(onPressed: s.allowExact, child: const Text('Exact reminders allow karo')),
        OutlinedButton(onPressed: s.wipeChats, child: const Text('Saari chat mitao')),
        OutlinedButton(onPressed: s.wipeCache, child: const Text('Cache saaf karo')),
        const Padding(padding: EdgeInsets.all(12), child: Text('Keys aur chat sirf is phone mein encrypted rehti hain. Jo text AI ko jaata hai wo us company ke server tak jaata hai.')),
      ]);
}
