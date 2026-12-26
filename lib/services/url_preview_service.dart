import 'dart:convert';
import '../utils/url_helper.dart';
import 'preview_loader.dart';

class UrlPreviewData {
  final String? title, description, imageUrl, contentType;
  UrlPreviewData(
      {this.title, this.description, this.imageUrl, this.contentType});
}

/// Compatibility API. All response bodies pass through the bounded loader.
class UrlPreviewService {
  static String? extractFirstUrl(String message) {
    final urls = UrlHelper.extractUrls(message);
    return urls.isEmpty ? null : urls.first;
  }

  static Future<UrlPreviewData?> fetchPreview(String url) async {
    final payload = await PreviewLoader.instance.load(url);
    if (payload.data == null) return null;
    final text = utf8.decode(payload.data!, allowMalformed: true);
    String? meta(String name) =>
        RegExp('<meta[^>]+property="og:$name"[^>]+content="([^"]+)"',
                caseSensitive: false)
            .firstMatch(text)
            ?.group(1);
    return UrlPreviewData(
        title: meta('title'),
        description: meta('description'),
        imageUrl: meta('image'),
        contentType: payload.type);
  }

  static Future<String?> fetchContentType(String url) async =>
      (await PreviewLoader.instance.load(url)).type;
}
