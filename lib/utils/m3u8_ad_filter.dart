import 'package:miru_app/utils/m3u8_parser.dart';

class M3u8AdFilter {
  /// Filter ad segments from a media playlist.
  ///
  /// Mimics FFmpeg hls_ad_filter behavior using discontinuity groups.
  static List<M3u8Segment> filterAds(List<M3u8Segment> segments) {
    if (segments.isEmpty) return segments;

    // Group segments by discontinuityGroup.
    final groups = <int, List<M3u8Segment>>{};
    for (final seg in segments) {
      groups.putIfAbsent(seg.discontinuityGroup, () => []);
      groups[seg.discontinuityGroup]!.add(seg);
    }

    // A single group means there are no ads to detect.
    if (groups.length <= 1) return segments;

    // Calculate total duration per group.
    final groupDurations = <int, double>{};
    for (final entry in groups.entries) {
      groupDurations[entry.key] = entry.value.fold<double>(
        0.0,
        (sum, seg) => sum + seg.duration,
      );
    }

    // Use the longest group as the "main content" reference.
    var maxDuration = 0.0;
    for (final d in groupDurations.values) {
      if (d > maxDuration) maxDuration = d;
    }

    // Identify ad groups.
    final adGroups = <int>{};
    final sortedKeys = groups.keys.toList()..sort();

    for (final groupId in sortedKeys) {
      final groupDuration = groupDurations[groupId]!;

      // Skip the main content group.
      if (groupDuration == maxDuration) continue;

      var isAd = false;

      // Short groups relative to the main content (< 30%).
      if (groupDuration < maxDuration * 0.3) {
        isAd = true;
      }

      // First or last group with short duration (< 30s).
      if ((groupId == sortedKeys.first || groupId == sortedKeys.last) &&
          groupDuration < 30.0) {
        isAd = true;
      }

      // Very short groups (< 10s) are almost certainly ads.
      if (groupDuration < 10.0) {
        isAd = true;
      }

      if (isAd) {
        adGroups.add(groupId);
      }
    }

    if (adGroups.isEmpty) return segments;

    // Remove ad segments.
    return segments
        .where((seg) => !adGroups.contains(seg.discontinuityGroup))
        .toList();
  }

  /// Calculate the new target duration after filtering.
  static double calculateTargetDuration(List<M3u8Segment> segments) {
    if (segments.isEmpty) return 0;
    var maxSegDuration = 0.0;
    for (final seg in segments) {
      if (seg.duration > maxSegDuration) {
        maxSegDuration = seg.duration;
      }
    }
    return maxSegDuration;
  }
}
