import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mazikty/core/constants/app_colors.dart';
import 'package:mazikty/core/constants/app_typography.dart';
import 'package:mazikty/presentation/providers/audio_player_provider.dart';
import 'package:mazikty/presentation/providers/downloads_provider.dart';
import 'package:mazikty/presentation/providers/service_providers.dart';
import 'package:mazikty/presentation/widgets/empty_state_view.dart';
import 'package:mazikty/presentation/widgets/song_tile.dart';

class DownloadsScreen extends ConsumerWidget {
  const DownloadsScreen({super.key});

  static String _size(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} جيجا';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} ميجا';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} كيلو';
  }

  /// How much of the offline budget is in use. The store evicts the least
  /// recently played track when this fills up, so he can see it coming.
  Widget _storageCard(BuildContext context, WidgetRef ref, int count) {
    final service = ref.watch(downloadServiceProvider);
    return FutureBuilder<int>(
      future: service.totalBytes(),
      builder: (context, snapshot) {
        final used = snapshot.data ?? 0;
        final quota = service.quotaBytes;
        final ratio = quota == 0 ? 0.0 : (used / quota).clamp(0.0, 1.0);
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.divider),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'المساحة المحفوظة',
                      style: AppTypography.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${_size(used)} من ${_size(quota)}',
                    style: AppTypography.labelMedium,
                    maxLines: 1,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 5,
                  backgroundColor: AppColors.surfaceCard,
                  valueColor: const AlwaysStoppedAnimation(AppColors.primary),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                count == 0
                    ? 'أي أغنية تشغّلها تُحفظ هنا تلقائيًا وتعمل بدون إنترنت'
                    : 'يُحفظ كل ما تشغّله تلقائيًا، ويُحذف الأقدم أولًا عند امتلاء المساحة',
                style: AppTypography.bodySmall,
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final downloadsAsync = ref.watch(downloadsProvider);
    final activeDownloads = ref.watch(downloadProgressStreamProvider).value ?? {};

    return Scaffold(
      appBar: AppBar(
        title: Text('الموسيقى المحملة', style: AppTypography.titleLarge),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () {
              ref.read(downloadsProvider.notifier).loadDownloads();
            },
          ),
        ],
      ),
      body: downloadsAsync.when(
        data: (songs) {
          if (songs.isEmpty && activeDownloads.isEmpty) {
            return const EmptyStateView(
              icon: Icons.download_done_rounded,
              title: 'لا توجد أغانٍ محملة',
              message:
                  'يمكنك تنزيل الأغاني المصرح بها للاستماع إليها دون الحاجة للاتصال بالإنترنت من خلال النقر على أيقونة التنزيل بجانب الأغنية.',
            );
          }

          return ListView(
            padding: const EdgeInsets.only(bottom: 100),
            children: [
              _storageCard(context, ref, songs.length),
              // Active download progress indicators
              if (activeDownloads.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceLight,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.primary.withAlpha(80)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.primary,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text('جاري تنزيل الأغاني...', style: AppTypography.titleSmall),
                          ],
                        ),
                        const SizedBox(height: 10),
                        ...activeDownloads.entries.map((entry) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text('معرف الأغنية: ${entry.key}', style: AppTypography.bodySmall),
                                    Text('${(entry.value * 100).toInt()}%', style: AppTypography.labelSmall),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                LinearProgressIndicator(
                                  value: entry.value,
                                  backgroundColor: AppColors.surfaceCard,
                                  valueColor: const AlwaysStoppedAnimation(AppColors.primary),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              ],
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                ),
              ],

              // Header summary
              if (songs.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('${songs.length} أغنية متوفرة أوفلاين', style: AppTypography.bodyMedium),
                      ElevatedButton.icon(
                        onPressed: () {
                          ref.read(audioPlayerProvider.notifier).playPlaylist(songs);
                        },
                        icon: const Icon(Icons.play_arrow_rounded, color: Colors.black, size: 20),
                        label: Text('تشغيل الكل', style: AppTypography.labelMedium.copyWith(color: Colors.black)),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ],
                  ),
                ),

              ...songs.map((song) {
                return SongTile(
                  song: song,
                  playlist: songs,
                  onRemove: () async {
                    await ref.read(downloadsProvider.notifier).deleteDownload(song.id);
                  },
                );
              }),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Text('فشل تحميل القائمة: $err', style: AppTypography.bodyMedium),
        ),
      ),
    );
  }
}
