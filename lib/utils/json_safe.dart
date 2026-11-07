/// Null-safe helpers for decoding extension JavaScript / network payloads.
///
/// Extension scripts run arbitrary JavaScript, and their responses frequently
/// contain null, wrong-typed, or partially malformed fields. These helpers
/// coerce values before the generated `fromJson` implementations cast them,
/// preventing `Null is not a subtype of ...` crashes in the UI.

library;

Map<String, dynamic> safeJsonObject(dynamic value) {
  if (value is Map) {
    return value.map<String, dynamic>(
      (key, value) => MapEntry(key.toString(), value),
    );
  }
  return <String, dynamic>{};
}

List<dynamic> safeJsonList(dynamic value) {
  if (value is List) {
    return value;
  }
  return <dynamic>[];
}

String safeJsonString(dynamic value, {String fallback = ''}) {
  return value?.toString() ?? fallback;
}

Map<String, String>? safeJsonStringMap(dynamic value) {
  if (value is! Map) {
    return null;
  }
  return value.map<String, String>(
    (key, value) => MapEntry(key.toString(), value?.toString() ?? ''),
  );
}

int safeJsonInt(dynamic value, {int fallback = 0}) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  final parsed = int.tryParse(value?.toString() ?? '');
  return parsed ?? fallback;
}

/// Converts a decoded `episodes` field into a list of safe episode-group maps.
///
/// Missing/null/non-list values become an empty list, and every nested title,
/// episode name, and episode url is coerced to a String.
List<Map<String, dynamic>> safeJsonEpisodeGroups(dynamic value) {
  final groups = <Map<String, dynamic>>[];
  for (final rawGroup in safeJsonList(value)) {
    if (rawGroup is! Map) {
      continue;
    }
    final group = safeJsonObject(rawGroup);
    final episodes = <Map<String, dynamic>>[];
    for (final rawEpisode in safeJsonList(group['urls'])) {
      if (rawEpisode is! Map) {
        continue;
      }
      final episode = safeJsonObject(rawEpisode);
      episode['name'] = safeJsonString(episode['name']);
      episode['url'] = safeJsonString(episode['url']);
      episodes.add(episode);
    }
    group['title'] = safeJsonString(group['title']);
    group['urls'] = episodes;
    groups.add(group);
  }
  return groups;
}
