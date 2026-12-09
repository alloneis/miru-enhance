/// Defensive input extraction and URL validation helpers for JS bridge calls.
abstract final class BridgeGuard {
  static String? argString(dynamic args, int index) {
    if (args is! List || index < 0 || index >= args.length) return null;
    final v = args[index];
    if (v == null) return null;
    return v.toString();
  }

  static Map<String, dynamic> argMap(dynamic args, int index) {
    if (args is! List || index < 0 || index >= args.length) {
      return <String, dynamic>{};
    }
    final v = args[index];
    if (v is Map) {
      return v.map((k, val) => MapEntry(k.toString(), val));
    }
    return <String, dynamic>{};
  }

  static Uri? safeHttpUri(dynamic raw) {
    if (raw == null) return null;
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    final uri = Uri.tryParse(text);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    return uri;
  }
}
