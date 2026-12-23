import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/song.dart';

/// A cover image that always has something to show.
///
/// Album art arrives over the network, so there is a real stretch of time - and
/// a real set of cases, offline being the obvious one - where there is nothing
/// to draw. A flat grey box in the middle of the player is the worst possible
/// answer for an app that is meant to look considered. Instead every track gets
/// a stable two-colour gradient derived from its own id, so the screen has a
/// composition while the image loads, when it fails, and when he is offline.
class ArtworkImage extends StatelessWidget {
  const ArtworkImage({
    super.key,
    required this.song,
    this.borderRadius = 16,
    this.fit = BoxFit.cover,
    this.showNote = true,
  });

  final Song song;
  final double borderRadius;
  final BoxFit fit;
  final bool showNote;

  /// Stable colours for a track: hue from the id, held dark and low-saturation
  /// so it reads as part of the theme rather than as a random colour.
  static List<Color> paletteFor(String seed) {
    var hash = 7;
    for (final unit in seed.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    final hue = (hash % 360).toDouble();
    final second = (hue + 26) % 360;
    return [
      HSLColor.fromAHSL(1.0, hue, 0.34, 0.24).toColor(),
      HSLColor.fromAHSL(1.0, second, 0.40, 0.11).toColor(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final colours = paletteFor(song.id.isEmpty ? song.title : song.id);
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: colours,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: showNote
          ? Center(
              child: Icon(
                Icons.music_note_rounded,
                size: 44,
                color: Colors.white.withValues(alpha: 0.14),
              ),
            )
          : null,
    );

    final hasUrl = song.artworkUrl.startsWith('http');
    if (!hasUrl) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: placeholder,
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: CachedNetworkImage(
        imageUrl: song.artworkUrl,
        fit: fit,
        fadeInDuration: const Duration(milliseconds: 180),
        placeholder: (context, url) => placeholder,
        errorWidget: (context, url, error) => placeholder,
      ),
    );
  }
}
