import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() async {
  final yt = YoutubeExplode();
  final manifest = await yt.videos.streamsClient.getManifest('sSinrYe19YI');
  final stream = manifest.audioOnly.first;

  // Let us call streamsClient.get(stream) and read the first chunk!
  final s = yt.videos.streamsClient.get(stream);
  final first = await s.first;
  print('Success! Read ' + first.length.toString() + ' bytes from streamsClient.get!');
  yt.close();
}
