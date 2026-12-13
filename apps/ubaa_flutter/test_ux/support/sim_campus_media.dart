part of 'sim_campus_server.dart';

Map<String, String> _mediaManifest(Map<String, String> assets) {
  dynamic fixture(String name) =>
      jsonDecode(assets['readonly/spoc_classroom/$name.json']!);
  final videos = fixture('sub-recording')['data']['video_list'] as Map;
  final urls = <String>[
    for (final slide in fixture('ppt')['list'])
      jsonDecode(slide['content'])['pptimgurl'],
    for (final video in videos.values) video['preview_url'],
  ];
  return {for (final url in urls) url: Uri.parse(url).pathSegments.last};
}

extension _Media on SimCampusServer {
  Future<void> _serveMedia(HttpRequest request) async {
    final path = request.uri.path;
    final response = request.response;
    if (path == '/__ubaa_sim/media-manifest') {
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(_media));
      return response.close();
    }
    final name = request.uri.pathSegments.last;
    if (path != '/__ubaa_sim/media/$name' || !_media.containsValue(name)) {
      response.statusCode = HttpStatus.notFound;
      return response.close();
    }
    final bytes = await _loadMedia('readonly/spoc_classroom/$name');
    response.headers.contentType = name.endsWith('.jpg')
        ? ContentType('image', 'jpeg')
        : ContentType('video', 'mp4');
    response.headers.set('Accept-Ranges', 'bytes');
    var start = 0;
    var end = bytes.length - 1;
    final range = request.headers.value('Range');
    if (range != null) {
      final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range);
      start = int.tryParse(m?[1] ?? '') ?? -1;
      end = (int.tryParse(m?[2] ?? '') ?? end).clamp(0, end);
      if (start < 0 || start > end) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set('Content-Range', 'bytes */${bytes.length}');
        return response.close();
      }
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(
        'Content-Range',
        'bytes $start-$end/${bytes.length}',
      );
    }
    response.contentLength = end - start + 1;
    if (request.method == 'GET') response.add(bytes.sublist(start, end + 1));
    return response.close();
  }
}
