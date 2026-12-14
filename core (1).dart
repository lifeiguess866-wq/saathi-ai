import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:url_launcher/url_launcher.dart';
import 'video.dart';

// API keys aur encryption key Android Keystore-backed storage mein rehti hain.
const _vault = FlutterSecureStorage(aOptions: AndroidOptions(encryptedSharedPreferences: true));

class Msg {
  final String role, text;
  final List<Map<String, dynamic>> acts;
  Msg(this.role, this.text, [List<Map<String, dynamic>>? acts]) : acts = acts ?? [];
}

class Task {
  int id; String title; DateTime? at; bool done;
  Task(this.id, this.title, this.at, [this.done = false]);
  Map<String, dynamic> toJson() => {'id': id, 't': title, 'at': at?.toIso8601String(), 'd': done};
  factory Task.fromJson(Map j) => Task(j['id'], j['t'], j['at'] == null ? null : DateTime.parse(j['at']), j['d'] == true);
}

class AppState extends ChangeNotifier {
  Map<String, String> keys = {};
  Map<String, String> models = {'claude': 'claude-sonnet-5-5', 'gemini': 'gemini-2.0-flash', 'openai': 'gpt-4o-mini'};
  String prov = 'claude', lang = 'en_IN', status = '';
  bool saveChats = false, lock = false, onDevice = false, auto = false, shareTasks = false, listening = false;
  List<Msg> msgs = [];
  List<Task> tasks = [];
  String? video, videoMsg;
  String boot = '';
  bool _notifReady = false;
  final _stt = SpeechToText();
  final _tts = FlutterTts();
  final _n = FlutterLocalNotificationsPlugin();

  void refresh() => notifyListeners();

  // ---------- storage (AES-256-GCM, key Keystore mein) ----------
  Future<enc.Encrypter> _crypter() async {
    var k = await _vault.read(key: 'vk');
    if (k == null) {
      k = base64Encode(enc.Key.fromSecureRandom(32).bytes);
      await _vault.write(key: 'vk', value: k);
    }
    return enc.Encrypter(enc.AES(enc.Key.fromBase64(k), mode: enc.AESMode.gcm));
  }

  Future<File> _file() async => File('${(await getApplicationSupportDirectory()).path}/vault.enc');

  Future<void> _saveVault() async {
    final iv = enc.IV.fromSecureRandom(12);
    final data = jsonEncode({
      'tasks': tasks.map((t) => t.toJson()).toList(),
      'chats': saveChats ? msgs.map((m) => {'r': m.role, 'c': m.text}).toList() : [],
    });
    final e = (await _crypter()).encrypt(data, iv: iv);
    await (await _file()).writeAsString('${iv.base64}.${e.base64}');
  }

  Future<void> load() async {
    boot = 'Storage khul raha hai...';
    notifyListeners();
    try {
      final c = await _vault.read(key: 'cfg');
      if (c != null) {
        final j = jsonDecode(c);
        keys = Map<String, String>.from(j['keys'] ?? {});
        models = {...models, ...Map<String, String>.from(j['models'] ?? {})};
        prov = j['prov'] ?? prov;
        lang = j['lang'] ?? lang;
        saveChats = j['save'] == true; lock = j['lock'] == true; onDevice = j['dev'] == true;
        auto = j['auto'] == true; shareTasks = j['share'] == true;
      }
      final f = await _file();
      if (await f.exists()) {
        final p = (await f.readAsString()).split('.');
        final d = jsonDecode((await _crypter()).decrypt(enc.Encrypted.fromBase64(p[1]), iv: enc.IV.fromBase64(p[0])));
        tasks = [for (final t in d['tasks']) Task.fromJson(t)];
        msgs = [for (final m in d['chats']) Msg(m['r'], m['c'])];
      }
    } catch (e) {
      status = 'Storage error: $e';
    }
    boot = 'Start ho raha hai...';
    notifyListeners();
    try { _tts.setCompletionHandler(() { if (auto) listen(send); }); } catch (_) {}
    unawaited(_initNotifs()); // peeche chalta hai, startup rokta nahi
  }

  Future<void> _initNotifs() async {
    try {
      tzdata.initializeTimeZones();
      await _n.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher'))).timeout(const Duration(seconds: 10));
      _notifReady = true;
      await _n.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
    } catch (e) {
      status = 'Reminder setup fail: $e';
      notifyListeners();
    }
  }

  Future<void> allowExact() async {
    try { await _n.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestExactAlarmsPermission(); } catch (_) {}
  }

  Future<void> saveCfg() async {
    await _vault.write(key: 'cfg', value: jsonEncode({'keys': keys, 'models': models, 'prov': prov, 'lang': lang, 'save': saveChats, 'lock': lock, 'dev': onDevice, 'auto': auto, 'share': shareTasks}));
    await _saveVault();
    notifyListeners();
  }

  Future<void> wipeChats() async { msgs.clear(); await _saveVault(); notifyListeners(); }

  Future<void> wipeCache() async {
    for (final e in Directory((await getTemporaryDirectory()).path).listSync()) {
      try { e.deleteSync(recursive: true); } catch (_) {}
    }
    status = 'Cache saaf ho gaya'; notifyListeners();
  }

  // ---------- AI connectors (phone se seedha provider, beech mein koi server nahi) ----------
  Future<String> ask(List<Msg> hist, String sys) async {
    final k = keys[prov] ?? '';
    if (k.isEmpty) throw 'Setup mein $prov ki API key daalo.';
    final m = models[prov]!;
    http.Response r;
    String? err(dynamic j) => j is Map ? (j['error'] is Map ? j['error']['message'] : null) : null;
    if (prov == 'claude') {
      r = await http.post(Uri.parse('https://api.anthropic.com/v1/messages'),
          headers: {'content-type': 'application/json', 'x-api-key': k, 'anthropic-version': '2023-06-01'},
          body: jsonEncode({'model': m, 'max_tokens': 1024, 'system': sys, 'messages': [for (final h in hist) {'role': h.role, 'content': h.text}]}));
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      if (r.statusCode != 200) throw err(j) ?? 'Error ${r.statusCode}';
      return j['content'][0]['text'];
    }
    if (prov == 'openai') {
      r = await http.post(Uri.parse('https://api.openai.com/v1/chat/completions'),
          headers: {'content-type': 'application/json', 'authorization': 'Bearer $k'},
          body: jsonEncode({'model': m, 'messages': [{'role': 'system', 'content': sys}, for (final h in hist) {'role': h.role, 'content': h.text}]}));
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      if (r.statusCode != 200) throw err(j) ?? 'Error ${r.statusCode}';
      return j['choices'][0]['message']['content'];
    }
    r = await http.post(Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$m:generateContent'),
        headers: {'content-type': 'application/json', 'x-goog-api-key': k}, // key URL mein nahi
        body: jsonEncode({'systemInstruction': {'parts': [{'text': sys}]}, 'contents': [for (final h in hist) {'role': h.role == 'user' ? 'user' : 'model', 'parts': [{'text': h.text}]}]}));
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode != 200) throw err(j) ?? 'Error ${r.statusCode}';
    return (j['candidates'][0]['content']['parts'] as List).map((p) => p['text']).join();
  }

  String _sys() => '''Tum Saathi ho, ek private voice assistant. User ki bhasha aur script (Hindi, English ya Hinglish) mein hi chhota jawab do: 1-3 vaakya, bina markdown. Abhi: ${DateTime.now()}.
Agar user koi kaam karwana chahe to jawab ke baad alag line mein likho (sirf tabhi): ##{"a":"task","t":"title","at":"YYYY-MM-DD HH:MM"} ##{"a":"open","u":"https://..."} ##{"a":"search","q":"..."} ##{"a":"call","n":"number"} ##{"a":"wa","n":"number","m":"text"} ##{"a":"timer","s":seconds} ##{"a":"video","op":"trim","s":"00:00:05","e":"00:00:15"} (video op: trim, speed (f 0.5-2), mute, rotate, compress). ${video == null ? 'Koi video chuni nahi hai.' : 'Ek video chuni hui hai.'}${shareTasks ? ' User ke tasks: ${jsonEncode(tasks.where((t) => !t.done).map((t) => {'t': t.title, 'at': t.at?.toIso8601String()}).toList())}' : ''}''';

  Future<void> send(String text) async {
    text = text.trim();
    if (text.isEmpty) return;
    msgs.add(Msg('user', text));
    status = 'Soch raha hoon...';
    notifyListeners();
    try {
      var h = msgs.where((m) => m.role != 'err').toList();
      if (h.length > 12) h = h.sublist(h.length - 12);
      while (h.isNotEmpty && h.first.role != 'user') { h.removeAt(0); }
      final raw = await ask(h, _sys());
      final acts = <Map<String, dynamic>>[];
      for (final m in RegExp(r'##(\{.*\})').allMatches(raw)) {
        try { acts.add(Map<String, dynamic>.from(jsonDecode(m.group(1)!))); } catch (_) {}
      }
      final clean = raw.replaceAll(RegExp(r'##\{.*\}'), '').trim();
      final shown = <Map<String, dynamic>>[];
      for (final a in acts) {
        if (a['a'] == 'task') {
          await addTask('${a['t']}', DateTime.tryParse('${a['at']}'.replaceFirst(' ', 'T')));
        } else if (a['a'] == 'timer') {
          await _schedule(DateTime.now().millisecondsSinceEpoch % 2147483647, 'Timer khatam', DateTime.now().add(Duration(seconds: int.tryParse('${a['s']}') ?? 60)));
        } else {
          shown.add(a); // baaki kaam tap karne par hi chalte hain
        }
      }
      msgs.add(Msg('assistant', clean, shown));
      status = '';
      if (saveChats) await _saveVault();
      notifyListeners();
      _speak(clean);
    } catch (e) {
      msgs.removeLast();
      msgs.add(Msg('err', '$e'));
      status = '';
      notifyListeners();
    }
  }

  // ---------- voice ----------
  Future<void> listen(void Function(String) onFinal) async {
    if (listening) { await _stt.stop(); return; }
    final ok = await _stt.initialize(onStatus: (s) { if (s == 'done' || s == 'notListening') { listening = false; notifyListeners(); } });
    if (!ok) { status = 'Mic ki permission do'; notifyListeners(); return; }
    await _tts.stop();
    listening = true;
    notifyListeners();
    await _stt.listen(
      localeId: lang,
      listenOptions: SpeechListenOptions(onDevice: onDevice, partialResults: true),
      onResult: (r) { status = r.recognizedWords; notifyListeners(); if (r.finalResult) onFinal(r.recognizedWords); },
    );
  }

  Future<void> _speak(String t) async {
    if (t.isEmpty) return;
    await _tts.setLanguage(RegExp(r'[\u0900-\u097F]').hasMatch(t) ? 'hi-IN' : (lang == 'en_US' ? 'en-US' : 'en-IN'));
    await _tts.speak(t);
  }

  // ---------- schedule ----------
  Future<void> _schedule(int id, String title, DateTime when) async {
    if (!_notifReady || when.isBefore(DateTime.now())) return;
    try {
      final exact = await _n.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.canScheduleExactNotifications() ?? false;
      await _n.zonedSchedule(id, 'Saathi AI', title, tz.TZDateTime.from(when, tz.UTC),
          const NotificationDetails(android: AndroidNotificationDetails('rem', 'Reminders', importance: Importance.high, priority: Priority.high, visibility: NotificationVisibility.private)),
          androidScheduleMode: exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
    } catch (e) {
      status = 'Reminder set nahi hua: $e';
      notifyListeners();
    }
  }

  Future<void> addTask(String title, DateTime? at) async {
    final t = Task(DateTime.now().millisecondsSinceEpoch % 2147483647, title, at);
    tasks.add(t);
    if (at != null) await _schedule(t.id, title, at);
    await _saveVault();
    notifyListeners();
  }

  Future<void> toggle(Task t) async {
    t.done = !t.done;
    if (t.done) { await _n.cancel(t.id); } else if (t.at != null) { await _schedule(t.id, t.title, t.at!); }
    await _saveVault();
    notifyListeners();
  }

  Future<void> removeTask(Task t) async { await _n.cancel(t.id); tasks.remove(t); await _saveVault(); notifyListeners(); }

  // ---------- actions ----------
  Future<void> run(Map<String, dynamic> a) async {
    try {
      switch (a['a']) {
        case 'open':
          final u = Uri.parse('${a['u']}');
          if (!u.isScheme('https') && !u.isScheme('http')) throw 'Sirf web link khulte hain';
          await _open(u);
        case 'search':
          await _open(Uri.https('www.google.com', '/search', {'q': '${a['q']}'}));
        case 'call':
          await _open(Uri(scheme: 'tel', path: '${a['n']}'));
        case 'wa':
          await _open(Uri.https('wa.me', '/${'${a['n']}'.replaceAll(RegExp(r'\D'), '')}', {'text': '${a['m'] ?? ''}'}));
        case 'video':
          await editVideo(a);
      }
    } catch (e) { status = '$e'; notifyListeners(); }
  }

  Future<void> _open(Uri u) => launchUrl(u, mode: LaunchMode.externalApplication);

  Future<void> editVideo(Map<String, dynamic> a) async {
    if (video == null) { videoMsg = 'Pehle video chuno'; notifyListeners(); return; }
    videoMsg = 'Edit ho raha hai...';
    notifyListeners();
    try {
      video = await VideoOps.apply(video!, Map<String, dynamic>.from(a));
      videoMsg = 'Ho gaya. Gallery mein save kar sakte ho.';
    } catch (e) { videoMsg = '$e'; }
    notifyListeners();
  }
}
