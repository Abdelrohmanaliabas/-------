/// One answer to "can the player actually open this?".
///
/// "No host specified in URI" is what dart:io throws when a relative or empty
/// URL reaches an HTTP client, and it used to appear several layers away from
/// whoever built the URL, which made it impossible to tell which source was at
/// fault. Every network URL in the playback path is checked here first, and the
/// check names the value it rejected.
class AudioUrlGuard {
  AudioUrlGuard._();

  static const Set<String> _networkSchemes = {'http', 'https'};

  /// True when [url] is an absolute http(s) URL with a host, so a client can
  /// open it without throwing.
  static bool isPlayable(String? url) {
    if (url == null) return false;
    final trimmed = url.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    if (!_networkSchemes.contains(uri.scheme.toLowerCase())) return false;
    return uri.host.isNotEmpty;
  }

  /// Returns [url] when it is playable, otherwise throws a [FormatException]
  /// that says which value was rejected and where it came from.
  static String requirePlayable(String? url, {String origin = 'unknown source'}) {
    if (isPlayable(url)) return url!.trim();
    throw FormatException(
      'refusing to play a URL without a host from $origin: '
      '${url == null || url.isEmpty ? '<empty>' : '"$url"'}',
    );
  }

  /// A short description for logs: host and scheme, never the full query string
  /// (stream URLs carry tokens).
  static String describe(String? url) {
    if (url == null || url.trim().isEmpty) return '<empty>';
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return '<unparsable>';
    if (uri.host.isEmpty) return '<no host: ${uri.scheme}:${uri.path}>';
    return '${uri.scheme}://${uri.host}';
  }
}
