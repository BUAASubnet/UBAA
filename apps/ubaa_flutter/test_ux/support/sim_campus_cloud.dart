import 'dart:convert';

import 'sim_campus_http.dart';
import 'sim_campus_state.dart';

/// 只处理应用交给云盘的字节；密钥、快照格式和冲突合并均由正式客户端负责。
extension CloudRoutes on CampusResources {
  SimHttpReply cloud(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
  ) {
    const login = '/anyshare/oauth2/login';
    const api = '/api/efast/v1';
    if (req.method == 'GET') {
      if (uri.path == login) {
        return SimHttpReply.redirect('$login/callback', finalUrl: req.url);
      }
      if (uri.path == '$login/callback' || uri.path == '$login/refreshToken') {
        return SimHttpReply(
          headers: {
            'Set-Cookie': [
              'client.oauth2_token=pan-${who.tag}; Path=/; Secure',
            ],
          },
        );
      }
    }
    if (req.header('authorization') != 'Bearer pan-${who.tag}') {
      return const SimHttpReply(status: 401);
    }
    final root = 'gns://fixture/${who.tag}';
    final data = state.forStudent(who);
    final entries = [
      for (final item in (data['cloud'] as List? ?? []))
        Map<String, dynamic>.from(item),
    ];
    SimHttpReply save(SimHttpReply reply) =>
        state.save(who, {'cloud': entries}, reply, fault);
    final active = entries.where((row) => row['recycled'] != true);
    bool folder(String? id) =>
        id == root || active.any((r) => r['id'] == id && r['size'] == -1);
    SimHttpReply list(String? id, {bool complete = false}) {
      if (!folder(id)) return SimHttpReply.unsupported(req);
      final children = active.where((r) => r['parent'] == id);
      Map encode(Map r) => complete
          ? {
              for (final k in [
                'id',
                'name',
                'size',
                'rev',
                'created_at',
                'modified_at',
              ])
                k: r[k],
            }
          : {
              'docid': r['id'],
              'name': r['name'],
              'size': r['size'],
              'modified': DateTime.parse(r['modified_at'])
                  .microsecondsSinceEpoch,
            };
      return SimHttpReply.json({
        'dirs': children.where((r) => r['size'] == -1).map(encode).toList(),
        'files': children.where((r) => r['size'] >= 0).map(encode).toList(),
        if (complete) 'next_marker': '',
      });
    }

    if (req.method == 'GET') {
      if (uri.path == '$api/owned-doc-lib') {
        return SimHttpReply.json([
          {'id': root, 'name': '个人'},
        ]);
      }
      final p = uri.pathSegments;
      if (p.length == 6 &&
          uri.path.startsWith('$api/folders/') &&
          p.last == 'sub_objects' &&
          uri.queryParameters['limit'] == '1000') {
        return list(p[4], complete: true);
      }
      return SimHttpReply.unsupported(req);
    }
    if (req.method != 'POST' || req.bodyBytes.isEmpty) {
      return SimHttpReply.unsupported(req);
    }
    final form = jsonDecode(req.bodyText) as Map;
    final id = form['docid'] as String?;
    final item = active.where((r) => r['id'] == id).singleOrNull;
    final name = form['name'] as String?;
    List<String> authorize(String method, Map<String, dynamic> entry) {
      final ticket = '${who.tag}-${DateTime.now().microsecondsSinceEpoch}';
      state.pendingCloud[ticket] = (owner: who, entry: entry, method: method);
      return [
        method,
        'https://dynamic.synthetic.invalid/object?signature=$ticket',
        'Authorization: object-only',
      ];
    }

    switch (uri.path) {
      case '$api/dir/list':
        return list(id);
      case '$api/dir/create':
      case '$api/file/osbeginupload':
        if (!folder(id) || name == null || name.isEmpty || form['ondup'] != 1) {
          return SimHttpReply.unsupported(req);
        }
        if (active.any((r) => r['parent'] == id && r['name'] == name)) {
          return const SimHttpReply(status: 409);
        }
        final dir = uri.path.endsWith('/create');
        final now = DateTime.now().toUtc();
        final rev = 'r${now.microsecondsSinceEpoch}';
        final docid = '$root-$rev';
        final entry = {
          'parent': id,
          'id': docid,
          'name': name,
          'size': dir ? -1 : form['length'],
          'rev': rev,
          'created_at': now.toIso8601String(),
          'modified_at': now.toIso8601String(),
        };
        if (dir) {
          entries.add(entry);
          return save(SimHttpReply.json({'docid': docid}));
        }
        return SimHttpReply.json({
          'docid': docid,
          'rev': rev,
          'authrequest': authorize('PUT', entry),
        });
      case '$api/file/osendupload':
        final key = state.pendingCloud.entries
            .where(
              (it) =>
                  it.value.method == 'PUT' &&
                  it.value.owner == who &&
                  it.value.entry['id'] == id &&
                  it.value.entry['rev'] == form['rev'],
            )
            .singleOrNull;
        if (key == null || !state.blob(who, form['rev']).existsSync()) {
          return SimHttpReply.unsupported(req);
        }
        entries.add(state.pendingCloud.remove(key.key)!.entry);
        return save(SimHttpReply.json({}));
      case '$api/file/metadata':
      case '$api/file/osdownload':
        if (item == null ||
            item['size'] < 0 ||
            form['rev'] != null && form['rev'] != item['rev']) {
          return SimHttpReply.unsupported(req);
        }
        return SimHttpReply.json({
          'docid': id,
          'name': item['name'],
          'size': item['size'],
          'rev': item['rev'],
          if (uri.path.endsWith('/osdownload'))
            'authrequest': authorize('GET', item),
        });
      case '$api/file/delete' when item != null && item['size'] >= 0:
        item['recycled'] = true;
        return save(const SimHttpReply());
    }
    return SimHttpReply.unsupported(req);
  }

  SimHttpReply cloudObject(SimRecordedRequest req, Uri uri, CampusState state) {
    final key = uri.queryParameters['signature'];
    final op = state.pendingCloud[key];
    if (uri.path != '/object' ||
        op == null ||
        req.method != op.method ||
        req.header('authorization') != 'object-only') {
      return SimHttpReply.unsupported(req);
    }
    final file = state.blob(op.owner, op.entry['rev']);
    if (op.method == 'GET') {
      state.pendingCloud.remove(key);
      return SimHttpReply(
        bodyBytes: file.readAsBytesSync(),
        headers: {
          'Content-Length': ['${op.entry['size']}'],
        },
      );
    }
    if (file.existsSync() || req.bodyBytes.length != op.entry['size']) {
      return SimHttpReply.unsupported(req);
    }
    state.blobs.createSync();
    file.writeAsBytesSync(req.bodyBytes);
    return const SimHttpReply(
      headers: {
        'ETag': ['"part-etag"'],
      },
    );
  }
}
