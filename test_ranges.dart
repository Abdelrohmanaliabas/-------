import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() async {
  final yt = YoutubeExplode();
  final manifest = await yt.videos.streamsClient.getManifest('sSinrYe19YI');
  final stream = manifest.audioOnly.first;
  final url = stream.url;

  for (final r in ['bytes=0-262143', 'bytes=262144-524287', 'bytes=524288-786431', 'bytes=786432-1048575', 'bytes=1048576-1310719']) {
    final req = http.Request('GET', url);
    req.headers['Range'] = r;
    final res = await http.Client().send(req);
    print(r + ' -> ' + res.statusCode.toString());
  }
  yt.close();
}
