import 'package:json_annotation/json_annotation.dart';

part 'extension.g.dart';

enum ExtensionType { manga, bangumi, fikushon }

enum ExtensionWatchBangumiType { hls, mp4, torrent }

enum ExtensionLogLevel {
  info,
  error,
}

@JsonSerializable()
class Extension {
  Extension({
    required this.package,
    required this.author,
    required this.version,
    required this.lang,
    required this.license,
    required this.type,
    required this.webSite,
    required this.name,
    this.nsfw = false,
    this.icon,
    this.url,
    this.description,
    this.envPackage,
  });

  final bool nsfw;
  final String package;
  final String author;
  final String version;
  final String lang;
  final String license;
  final ExtensionType type;
  final String webSite;
  final String name;
  String? icon;
  String? url;
  String? description;
  String? envPackage;

  factory Extension.fromJson(Map<String, dynamic> json) =>
      _$ExtensionFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionToJson(this);
}

@JsonSerializable()
class ExtensionFilter {
  ExtensionFilter({
    required this.title,
    required this.min,
    required this.max,
    required this.defaultOption,
    required this.options,
  });
  final String title;
  final int min;
  final int max;
  @JsonKey(name: "default")
  final String defaultOption;
  final Map<String, String> options;

  factory ExtensionFilter.fromJson(Map<String, dynamic> json) =>
      _$ExtensionFilterFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionFilterToJson(this);
}

@JsonSerializable()
class ExtensionListItem {
  ExtensionListItem({
    required this.title,
    required this.url,
    this.cover,
    this.update,
    this.headers,
  });

  final String title;
  final String url;
  final String? cover;
  final String? update;
  late Map<String, String>? headers;

  factory ExtensionListItem.fromJson(Map<String, dynamic> json) =>
      _$ExtensionListItemFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionListItemToJson(this);
}

@JsonSerializable()
class ExtensionDetail {
  ExtensionDetail({
    required this.title,
    this.cover,
    this.desc,
    this.episodes,
    this.headers,
  });

  final String title;
  final String? cover;
  final String? desc;
  final List<ExtensionEpisodeGroup>? episodes;
  late Map<String, String>? headers;

  factory ExtensionDetail.fromJson(Map<String, dynamic> json) =>
      _$ExtensionDetailFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionDetailToJson(this);
}

@JsonSerializable()
class ExtensionEpisodeGroup {
  ExtensionEpisodeGroup({
    required this.title,
    required this.urls,
  });
  final String title;
  final List<ExtensionEpisode> urls;

  factory ExtensionEpisodeGroup.fromJson(Map<String, dynamic> json) =>
      _$ExtensionEpisodeGroupFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionEpisodeGroupToJson(this);
}

@JsonSerializable()
class ExtensionEpisode {
  ExtensionEpisode({
    required this.name,
    required this.url,
  });
  final String name;
  final String url;

  factory ExtensionEpisode.fromJson(Map<String, dynamic> json) =>
      _$ExtensionEpisodeFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionEpisodeToJson(this);
}

@JsonSerializable()
class ExtensionBangumiWatch {
  ExtensionBangumiWatch({
    required this.type,
    required this.url,
    this.subtitles,
    this.headers,
    this.audioTrack,
  });
  final ExtensionWatchBangumiType type;
  final String url;
  final List<ExtensionBangumiWatchSubtitle>? subtitles;
  late Map<String, String>? headers;
  late String? audioTrack;

  factory ExtensionBangumiWatch.fromJson(Map<String, dynamic> json) =>
      _$ExtensionBangumiWatchFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionBangumiWatchToJson(this);
}

@JsonSerializable()
class ExtensionBangumiWatchSubtitle {
  final String? language;
  final String title;
  final String url;
  ExtensionBangumiWatchSubtitle({
    required this.title,
    required this.url,
    this.language,
  });

  factory ExtensionBangumiWatchSubtitle.fromJson(Map<String, dynamic> json) =>
      _$ExtensionBangumiWatchSubtitleFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionBangumiWatchSubtitleToJson(this);
}

@JsonSerializable()
class ExtensionMangaWatch {
  ExtensionMangaWatch({
    required this.urls,
    this.headers,
  });

  final List<String> urls;
  late Map<String, String>? headers;

  factory ExtensionMangaWatch.fromJson(Map<String, dynamic> json) =>
      _$ExtensionMangaWatchFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionMangaWatchToJson(this);
}

enum ContentNodeType { text, image }

class ContentNode {
  final ContentNodeType type;
  final String content;
  final Map<String, String>? headers;

  ContentNode({
    required this.type,
    required this.content,
    this.headers,
  });

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'content': content,
        if (headers != null) 'headers': headers,
      };

  factory ContentNode.fromJson(Map<String, dynamic> json) => ContentNode(
        type: json['type'] == 'image'
            ? ContentNodeType.image
            : ContentNodeType.text,
        content: json['content'] as String? ?? '',
        headers: (json['headers'] as Map?)?.cast<String, String>(),
      );
}

@JsonSerializable()
class ExtensionFikushonWatch {
  static final RegExp _htmlImageRegex = RegExp(
    r'<img[^>]*\bsrc\s*=\s*["\x27]([^"\x27]+)["\x27]',
    caseSensitive: false,
  );
  static final RegExp _markdownImageRegex = RegExp(
    r'!\[[^\]]*\]\(([^)\s]+)\)',
  );
  static final RegExp _standaloneImageUrlRegex = RegExp(
    r'\.(?:png|jpe?g|webp|gif)(?:[?#][^\s]*)?$',
    caseSensitive: false,
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s');

  final List<String> content;
  final String title;
  final String? subtitle;
  late Map<String, String>? headers;
  late List<ContentNode>? rawNodes;
  ExtensionFikushonWatch({
    required this.content,
    required this.title,
    this.subtitle,
    this.headers,
    this.rawNodes,
  });

  factory ExtensionFikushonWatch.fromJson(Map<String, dynamic> json) =>
      _$ExtensionFikushonWatchFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionFikushonWatchToJson(this);

  List<ContentNode> get nodes {
    if (rawNodes != null && rawNodes!.isNotEmpty) {
      return rawNodes!;
    }

    final nodes = <ContentNode>[];
    for (final paragraph in content) {
      final trimmed = paragraph.trim();

      final htmlMatch = _htmlImageRegex.firstMatch(paragraph);
      if (htmlMatch != null) {
        nodes.add(ContentNode(
          type: ContentNodeType.image,
          content: htmlMatch.group(1) ?? '',
          headers: headers,
        ));
        continue;
      }

      final markdownMatch = _markdownImageRegex.firstMatch(paragraph);
      if (markdownMatch != null) {
        nodes.add(ContentNode(
          type: ContentNodeType.image,
          content: markdownMatch.group(1) ?? '',
          headers: headers,
        ));
        continue;
      }

      if (!_whitespaceRegex.hasMatch(trimmed) &&
          _standaloneImageUrlRegex.hasMatch(trimmed)) {
        nodes.add(ContentNode(
          type: ContentNodeType.image,
          content: trimmed,
          headers: headers,
        ));
        continue;
      }

      nodes.add(ContentNode(
        type: ContentNodeType.text,
        content: paragraph,
      ));
    }
    return nodes;
  }
}

@JsonSerializable()
class ExtensionLog {
  ExtensionLog({
    required this.extension,
    required this.content,
    required this.time,
    required this.level,
  });

  final DateTime time;
  final Extension extension;
  final String content;
  final ExtensionLogLevel level;

  factory ExtensionLog.fromJson(Map<String, dynamic> json) =>
      _$ExtensionLogFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionLogToJson(this);
}

@JsonSerializable()
class ExtensionNetworkLog {
  final Extension extension;
  String? responseBody;
  String? requestBody;
  Map<String, dynamic>? requestHeaders;
  Map<String, dynamic>? responseHeaders;
  String url;
  String method;
  int? statusCode;

  ExtensionNetworkLog({
    required this.extension,
    required this.url,
    required this.method,
    this.statusCode,
    this.responseBody,
    this.requestBody,
    this.requestHeaders,
    this.responseHeaders,
  });

  factory ExtensionNetworkLog.fromJson(Map<String, dynamic> json) =>
      _$ExtensionNetworkLogFromJson(json);

  Map<String, dynamic> toJson() => _$ExtensionNetworkLogToJson(this);
}
