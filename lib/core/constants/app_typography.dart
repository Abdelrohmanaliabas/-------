import 'package:material_ui/material_ui.dart';

import 'app_colors.dart';

class AppTypography {
  AppTypography._();

  /// Cairo, bundled with the app (assets/fonts) so Arabic text renders the same
  /// with or without a network.
  static const String family = 'Cairo';

  static TextStyle _cairo({
    required double size,
    required FontWeight weight,
    required Color color,
    double height = 1.4,
  }) {
    return TextStyle(
      fontFamily: family,
      fontSize: size,
      fontWeight: weight,
      color: color,
      height: height,
      letterSpacing: 0,
    );
  }

  static TextStyle get displayLarge => _cairo(
        size: 32,
        weight: FontWeight.bold,
        color: AppColors.textPrimary,
        height: 1.3,
      );

  static TextStyle get displayMedium => _cairo(
        size: 26,
        weight: FontWeight.bold,
        color: AppColors.textPrimary,
        height: 1.3,
      );

  static TextStyle get titleLarge => _cairo(
        size: 20,
        weight: FontWeight.w700,
        color: AppColors.textPrimary,
        height: 1.35,
      );

  static TextStyle get titleMedium => _cairo(
        size: 17,
        weight: FontWeight.w600,
        color: AppColors.textPrimary,
        height: 1.35,
      );

  static TextStyle get titleSmall => _cairo(
        size: 15,
        weight: FontWeight.w600,
        color: AppColors.textPrimary,
        height: 1.35,
      );

  static TextStyle get bodyLarge => _cairo(
        size: 15,
        weight: FontWeight.normal,
        color: AppColors.textSecondary,
        height: 1.4,
      );

  static TextStyle get bodyMedium => _cairo(
        size: 13,
        weight: FontWeight.normal,
        color: AppColors.textSecondary,
        height: 1.4,
      );

  static TextStyle get bodySmall => _cairo(
        size: 11,
        weight: FontWeight.normal,
        color: AppColors.textMuted,
        height: 1.4,
      );

  static TextStyle get labelLarge => _cairo(
        size: 14,
        weight: FontWeight.w700,
        color: AppColors.textPrimary,
      );

  static TextStyle get labelMedium => _cairo(
        size: 12,
        weight: FontWeight.w600,
        color: AppColors.textSecondary,
      );

  static TextStyle get labelSmall => _cairo(
        size: 10,
        weight: FontWeight.w600,
        color: AppColors.textMuted,
      );
}
