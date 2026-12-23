import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mazikty/core/constants/app_colors.dart';
import 'package:mazikty/core/constants/app_typography.dart';
import 'package:mazikty/presentation/providers/audio_player_provider.dart';
import 'package:mazikty/presentation/providers/downloads_provider.dart';
import 'package:mazikty/presentation/providers/favorites_provider.dart';
import 'player_view.dart';
import 'queue_bottom_sheet.dart';

class FullPlayerScreen extends ConsumerStatefulWidget {
  const FullPlayerScreen({super.key});

  @override
  ConsumerState<FullPlayerScreen> createState() => _FullPlayerScreenState();
}

class _FullPlayerScreenState extends ConsumerState<FullPlayerScreen> {
  double? _dragValue;
  bool _isVideoMode = false;
  bool _isLiked = false;
  bool _isDisliked = false;

  @override
  Widget build(BuildContext context) {
    final playerState = ref.watch(audioPlayerProvider);
    final song = playerState.currentSong;

    if (song == null) {
      return Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          leading: IconButton(
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
            color: Colors.white,
            onPressed: () => Navigator.pop(context),
          ),
        ),
        body: Center(
          child: Text('لا توجد أغنية قيد التشغيل حالياً', style: AppTypography.titleMedium),
        ),
      );
    }

    final isFav = ref.watch(favoritesProvider).value?.any((s) => s.id == song.id) ?? song.isFavorite;
    final isDownloaded =
        ref.watch(downloadsProvider).value?.any((s) => s.id == song.id) ?? song.isDownloaded;

    return PlayerView(
      state: playerState,
      song: song,
      isFavorite: isFav,
      isDownloaded: isDownloaded,
      isVideoMode: _isVideoMode,
      isLiked: _isLiked,
      isDisliked: _isDisliked,
      dragValue: _dragValue,
      onDragChanged: (value) => setState(() => _dragValue = value),
      onClose: () => Navigator.pop(context),
      onToggleMode: (video) => setState(() => _isVideoMode = video),
      onMenu: () => _showOptionsMenu(context, ref, song, isFav, isDownloaded),
      onLike: () => setState(() {
        _isLiked = !_isLiked;
        if (_isLiked) _isDisliked = false;
      }),
      onDislike: () => setState(() {
        _isDisliked = !_isDisliked;
        if (_isDisliked) _isLiked = false;
      }),
      onComments: () => _showCommentsBottomSheet(context, song.title),
      onSave: () => ref.read(favoritesProvider.notifier).toggleFavorite(song),
      onDownload: () {
        if (!isDownloaded) {
          ref.read(downloadsProvider.notifier).downloadSong(song);
        }
      },
      onQueue: () => showQueueBottomSheet(context),
      onShuffle: () => ref.read(audioPlayerProvider.notifier).toggleShuffle(),
      onPrevious: () => ref.read(audioPlayerProvider.notifier).previous(),
      onPlayPause: () => ref.read(audioPlayerProvider.notifier).playOrPause(),
      onNext: () => ref.read(audioPlayerProvider.notifier).next(),
      onRepeat: () => ref.read(audioPlayerProvider.notifier).toggleLoopMode(),
      onSeek: (position) {
        ref.read(audioPlayerProvider.notifier).seek(position);
        setState(() => _dragValue = null);
      },
    );
  }

  void _showCommentsBottomSheet(BuildContext context, String songTitle) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white30,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('التعليقات (26 ألف)', style: AppTypography.titleMedium),
              const SizedBox(height: 12),
              Text(
                'أغنية رائعة وتوزيع مذهل! استمتع بسماعها يومياً أثناء التمرين.',
                style: AppTypography.bodyMedium,
              ),
              const SizedBox(height: 16),
            ],
          ),
        );
      },
    );
  }

  void _showOptionsMenu(
    BuildContext context,
    WidgetRef ref,
    dynamic song,
    bool isFav,
    bool isDownloaded,
  ) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(
                  isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  color: isFav ? AppColors.accent : Colors.white,
                ),
                title: Text(isFav ? 'إزالة من المفضلة' : 'إضافة إلى المفضلة'),
                onTap: () {
                  Navigator.pop(context);
                  ref.read(favoritesProvider.notifier).toggleFavorite(song);
                },
              ),
              ListTile(
                leading: Icon(
                  isDownloaded ? Icons.download_done_rounded : Icons.download_rounded,
                  color: Colors.white,
                ),
                title: Text(isDownloaded ? 'محمل بالفعل' : 'تحميل للاستماع بدون إنترنت'),
                onTap: () {
                  Navigator.pop(context);
                  if (!isDownloaded) {
                    ref.read(downloadsProvider.notifier).downloadSong(song);
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.queue_music_rounded, color: Colors.white),
                title: const Text('عرض قائمة الانتظار'),
                onTap: () {
                  Navigator.pop(context);
                  showQueueBottomSheet(context);
                },
              ),
            ],
          ),
        );
      },
    );
  }
}
