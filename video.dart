import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:path_provider/path_provider.dart';
import 'dart:io';

/// Saari video editing phone par hi hoti hai. Video kahin upload nahi hoti.
/// Args list ban ke jaate hain (shell nahi), aur time values validate hoti hain.
class VideoOps {
  static final _t = RegExp(r'^\d{1,2}(:\d{1,2}){0,2}(\.\d+)?$');
  static const _enc = ['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '23', '-c:a', 'aac'];

  static String _ts(dynamic v) {
    final s = '$v'.trim();
    if (!_t.hasMatch(s)) throw 'Time sahi nahi: $s';
    return s;
  }

  static Future<String> apply(String input, Map<String, dynamic> a) async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/edits');
    await d.create(recursive: true);
    final out = '${d.path}/${DateTime.now().millisecondsSinceEpoch}.mp4';
    late List<String> args;
    switch (a['op']) {
      case 'trim':
        args = ['-y', '-i', input, '-ss', _ts(a['s'] ?? 0), '-to', _ts(a['e']), ..._enc, out];
      case 'speed':
        final f = (double.tryParse('${a['f']}') ?? 1).clamp(0.5, 2.0);
        args = ['-y', '-i', input, '-filter_complex', '[0:v]setpts=PTS/${f}[v];[0:a]atempo=${f}[a]', '-map', '[v]', '-map', '[a]', ..._enc, out];
      case 'mute':
        args = ['-y', '-i', input, '-c:v', 'copy', '-an', out];
      case 'rotate':
        args = ['-y', '-i', input, '-vf', 'transpose=1', ..._enc, out];
      case 'compress':
        args = ['-y', '-i', input, '-vf', 'scale=-2:720', '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '28', '-c:a', 'aac', '-b:a', '96k', out];
      case 'merge':
        const fit = 'scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2,setsar=1';
        args = ['-y', '-i', input, '-i', '${a['with']}', '-filter_complex', '[0:v]$fit[v0];[1:v]$fit[v1];[v0][0:a][v1][1:a]concat=n=2:v=1:a=1[v][a]', '-map', '[v]', '-map', '[a]', ..._enc, out];
      default:
        throw 'Ye edit samajh nahi aaya: ${a['op']}';
    }
    final s = await FFmpegKit.executeWithArguments(args);
    if (!ReturnCode.isSuccess(await s.getReturnCode())) {
      throw 'Edit fail hua. Agar video mein awaaz nahi hai to speed/merge fail ho sakta hai.';
    }
    return out;
  }
}
