import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android 13+ hides notifications until POST_NOTIFICATIONS has been granted at
/// runtime. The manifest declares it, but a declaration alone shows nothing.
///
/// The ask happens the first time a track starts rather than at launch: a
/// permission dialog on a cold start, before he has played anything, is noise
/// and is the usual way this gets denied for good.
class NotificationPermission {
  NotificationPermission._();

  static const MethodChannel _channel = MethodChannel('mazikty/notifications');
  static bool _requested = false;

  static Future<bool> ensureWhenPlaying() async {
    if (_requested) return true;
    if (kIsWeb || !Platform.isAndroid) return true;
    _requested = true;
    try {
      final granted = await _channel.invokeMethod<bool>('ensurePermission');
      return granted ?? false;
    } catch (e) {
      debugPrint('Notification permission request failed: $e');
      return false;
    }
  }
}
