import 'package:just_audio_background/just_audio_background.dart';

import '../../domain/models/song.dart';

/// Builds the metadata the operating system shows on the lock screen and in the
/// notification shade.
///
/// The rules that matter here, and why each one is not cosmetic:
///  * [MediaItem.id] must be stable and non-empty. The system uses it to tell
///    tracks apart, so a blank id makes two songs look like the same one and the
///    controls start driving the wrong track.
///  * [MediaItem.artUri] must be a URI the system can actually load. An empty
///    string parses to a URI with no path, which is how you get a blank square
///    instead of a cover. It is null when there is genuinely nothing to show,
///    and a saved local artwork file is preferred over the network so the cover
///    still appears with no connection.
///  * The duration comes from the track, so the system seek bar knows its range
///    before the stream has reported one.
class MediaItemFactory {
  MediaItemFactory._();

  static MediaItem forSong(Song song, {String? localArtworkPath}) {
    final id = song.id.trim().isNotEmpty ? song.id : '${song.title}|${song.artist}';
    return MediaItem(
      id: id,
      album: song.album,
      title: song.title,
      artist: song.artist,
      duration: song.duration.inSeconds > 0 ? song.duration : null,
      artUri: artworkUri(song, localArtworkPath: localArtworkPath),
      playable: true,
      displayTitle: song.title,
      displaySubtitle: song.artist,
      displayDescription: song.album,
    );
  }

  /// A saved cover wins over the network URL: it is the only one that works
  /// offline, and it is already on the device.
  static Uri? artworkUri(Song song, {String? localArtworkPath}) {
    if (localArtworkPath != null && localArtworkPath.isNotEmpty) {
      return Uri.file(localArtworkPath);
    }
    final url = song.artworkUrl.trim();
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return Uri.parse(url);
    }
    return null;
  }
}
