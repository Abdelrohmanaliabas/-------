import 'package:material_ui/material_ui.dart';
import 'package:just_audio/just_audio.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../domain/models/song.dart';
import '../../providers/audio_player_provider.dart';
import '../../widgets/artwork_image.dart';

/// The player, as layout only.
///
/// Everything here is driven by [state] and the callbacks, so the same widget the
/// app shows is the one the render harness can photograph. The look is built from
/// the track itself: the backdrop is a darkened gradient taken from the cover's
/// palette, so each song arrives with its own atmosphere instead of the same
/// black screen with a different picture in the middle.
class PlayerView extends StatelessWidget {
  const PlayerView({
    super.key,
    required this.state,
    required this.song,
    required this.isFavorite,
    required this.isDownloaded,
    required this.isVideoMode,
    required this.isLiked,
    required this.isDisliked,
    required this.onClose,
    required this.onToggleMode,
    required this.onMenu,
    required this.onLike,
    required this.onDislike,
    required this.onComments,
    required this.onSave,
    required this.onDownload,
    required this.onQueue,
    required this.onShuffle,
    required this.onPrevious,
    required this.onPlayPause,
    required this.onNext,
    required this.onRepeat,
    required this.onSeek,
    this.dragValue,
    this.onDragChanged,
  });

  final PlayerStateData state;
  final Song song;
  final bool isFavorite;
  final bool isDownloaded;
  final bool isVideoMode;
  final bool isLiked;
  final bool isDisliked;
  final double? dragValue;

  final VoidCallback onClose;
  final ValueChanged<bool> onToggleMode;
  final VoidCallback onMenu;
  final VoidCallback onLike;
  final VoidCallback onDislike;
  final VoidCallback onComments;
  final VoidCallback onSave;
  final VoidCallback onDownload;
  final VoidCallback onQueue;
  final VoidCallback onShuffle;
  final VoidCallback onPrevious;
  final VoidCallback onPlayPause;
  final VoidCallback onNext;
  final VoidCallback onRepeat;
  final ValueChanged<Duration> onSeek;
  final ValueChanged<double>? onDragChanged;

  @override
  Widget build(BuildContext context) {
    final palette = ArtworkImage.paletteFor(song.id.isEmpty ? song.title : song.id);
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width >= 800;
    final artSize = (isWide
            ? (size.height * 0.36).clamp(180.0, 340.0)
            : (size.width * 0.74).clamp(160.0, size.height * 0.36))
        .toDouble();

    final duration = state.duration;
    final maxMs = duration.inMilliseconds.toDouble();
    final currentMs = (dragValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, maxMs > 0 ? maxMs : 1.0);
    final shown = dragValue != null
        ? Duration(milliseconds: dragValue!.round())
        : state.position;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.lerp(palette.first, Colors.black, 0.35)!.withValues(alpha: 0.72),
              Color.lerp(palette.first, Colors.black, 0.55)!.withValues(alpha: 0.34),
              AppColors.background,
            ],
            stops: const [0.0, 0.36, 0.74],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: constraints.maxHeight),
                      child: IntrinsicHeight(
                        child: Column(
                          children: [
                            _topBar(),
                            const Spacer(flex: 2),
                            _artwork(artSize),
                            const Spacer(flex: 2),
                            _titleBlock(),
                            const SizedBox(height: 18),
                            _progress(maxMs, currentMs, shown, duration),
                            const SizedBox(height: 6),
                            _controls(),
                            const SizedBox(height: 10),
                            _actionsRow(),
                            const Spacer(flex: 1),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
            color: Colors.white,
            tooltip: 'إغلاق',
            onPressed: onClose,
          ),
          Container(
            height: 34,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.28),
              borderRadius: BorderRadius.circular(17),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _modeSegment(
                  icon: Icons.play_arrow_rounded,
                  label: 'فيديو',
                  active: isVideoMode,
                  onTap: () => onToggleMode(true),
                ),
                _modeSegment(
                  icon: Icons.headphones_rounded,
                  label: 'صوت',
                  active: !isVideoMode,
                  onTap: () => onToggleMode(false),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.more_vert_rounded, size: 22),
            color: Colors.white,
            tooltip: 'خيارات',
            onPressed: onMenu,
          ),
        ],
      ),
    );
  }

  Widget _modeSegment({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
          color: active ? Colors.white.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: active ? Colors.white : Colors.white54),
            const SizedBox(width: 4),
            Text(
              label,
              style: AppTypography.labelSmall.copyWith(
                color: active ? Colors.white : Colors.white54,
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _artwork(double artSize) {
    final palette = ArtworkImage.paletteFor(song.id.isEmpty ? song.title : song.id);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // The cover's own colour, thrown behind it as a soft glow.
          Container(
            width: artSize * 0.92,
            height: artSize * 0.92,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(artSize * 0.4),
              boxShadow: [
                BoxShadow(
                  color: palette.first.withValues(alpha: 0.55),
                  blurRadius: 60,
                  spreadRadius: 4,
                ),
              ],
            ),
          ),
          Container(
            width: artSize,
            height: artSize,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.55),
                  blurRadius: 30,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: ArtworkImage(song: song, borderRadius: 24),
          ),
        ],
      ),
    );
  }

  Widget _titleBlock() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            song.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.displayMedium.copyWith(fontSize: 24),
          ),
          const SizedBox(height: 4),
          Text(
            song.album.trim().isEmpty ? song.artist : '${song.artist} · ${song.album}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodyLarge.copyWith(
              color: Colors.white.withValues(alpha: 0.66),
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  Widget _progress(double maxMs, double currentMs, Duration shown, Duration duration) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            SliderTheme(
              data: SliderThemeData(
                trackHeight: 4,
                activeTrackColor: Colors.white,
                inactiveTrackColor: Colors.white.withValues(alpha: 0.16),
                thumbColor: Colors.white,
                overlayColor: Colors.white.withValues(alpha: 0.12),
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
                trackShape: const RoundedRectSliderTrackShape(),
              ),
              child: Slider(
                min: 0.0,
                max: maxMs > 0 ? maxMs : 1.0,
                value: currentMs,
                onChanged: onDragChanged,
                onChangeEnd: (value) =>
                    onSeek(Duration(milliseconds: value.round())),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    Formatters.formatDuration(shown),
                    style: AppTypography.labelSmall.copyWith(
                      color: Colors.white.withValues(alpha: 0.55),
                    ),
                  ),
                  Text(
                    Formatters.formatDuration(duration),
                    style: AppTypography.labelSmall.copyWith(
                      color: Colors.white.withValues(alpha: 0.55),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controls() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              iconSize: 22,
              color: state.isShuffleEnabled ? Colors.white : Colors.white.withValues(alpha: 0.45),
              tooltip: 'خلط',
              icon: const Icon(Icons.shuffle_rounded),
              onPressed: onShuffle,
            ),
            IconButton(
              iconSize: 38,
              color: Colors.white,
              tooltip: 'السابق',
              icon: const Icon(Icons.skip_previous_rounded),
              onPressed: onPrevious,
            ),
            GestureDetector(
              onTap: onPlayPause,
              child: Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.35),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (state.isBuffering && !state.isPlaying)
                      const SizedBox(
                        width: 30,
                        height: 30,
                        child: CircularProgressIndicator(color: Colors.black54, strokeWidth: 2.5),
                      )
                    else
                      Icon(
                        state.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        color: Colors.black,
                        size: 42,
                      ),
                  ],
                ),
              ),
            ),
            IconButton(
              iconSize: 38,
              color: Colors.white,
              tooltip: 'التالي',
              icon: const Icon(Icons.skip_next_rounded),
              onPressed: onNext,
            ),
            IconButton(
              iconSize: 22,
              color: state.loopMode == LoopMode.off
                  ? Colors.white.withValues(alpha: 0.45)
                  : Colors.white,
              tooltip: 'تكرار',
              icon: Icon(
                state.loopMode == LoopMode.one
                    ? Icons.repeat_one_rounded
                    : Icons.repeat_rounded,
              ),
              onPressed: onRepeat,
            ),
          ],
        ),
      ),
    );
  }

  Widget _actionsRow() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _action(
              icon: isLiked ? Icons.thumb_up_rounded : Icons.thumb_up_alt_outlined,
              label: 'إعجاب',
              active: isLiked,
              onTap: onLike,
            ),
            _action(
              icon: isDisliked ? Icons.thumb_down_rounded : Icons.thumb_down_alt_outlined,
              label: 'لا يعجبني',
              active: isDisliked,
              onTap: onDislike,
            ),
            _action(
              icon: isFavorite ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
              label: 'حفظ',
              active: isFavorite,
              onTap: onSave,
            ),
            _action(
              icon: isDownloaded ? Icons.download_done_rounded : Icons.download_rounded,
              label: isDownloaded ? 'محفوظة' : 'تنزيل',
              active: isDownloaded,
              onTap: onDownload,
            ),
            _action(
              icon: Icons.queue_music_rounded,
              label: 'الانتظار',
              onTap: onQueue,
            ),
          ],
        ),
      ),
    );
  }

  Widget _action({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool active = false,
  }) {
    final colour = active ? Colors.white : Colors.white.withValues(alpha: 0.55);
    return InkResponse(
      onTap: onTap,
      radius: 28,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 20, color: colour),
            const SizedBox(height: 4),
            Text(label, style: AppTypography.labelSmall.copyWith(color: colour)),
          ],
        ),
      ),
    );
  }
}
