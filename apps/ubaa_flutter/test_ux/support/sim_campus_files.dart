import 'dart:convert';

import 'sim_campus_http.dart';
import 'sim_campus_state.dart';

extension FilesRoutes on CampusResources {
  SimHttpReply? spocFiles(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
    CampusFixtures school,
  ) {
    const fs = '/inco-filesystem/fileManagerSystem';
    final data = state.forStudent(who);
    final q = uri.queryParameters;
    final work = data['submission'] as Map?;
    final fileId = work?['scwjid'];
    final name = data['filename'];
    final validCourse =
        q['kcid'] == school.classroomCourseId || q['kcid'] == 'course-1';
    final topic = q['kcid'] == school.classroomCourseId ? 'graph' : 'analysis';
    switch ((req.method, uri.path)) {
      case ('POST', '/spocnewht/kcwj/queryListPageXs')
          when validCourse && q['pid'] == '0':
      case ('POST', '/spocnewht/grwj1/queryKcwjListgr')
          when validCourse && q['pid'] == '$topic-folder':
        final root = q['pid'] == '0';
        return SimHttpReply.json({
          'code': 200,
          'content': {
            'pages': 1,
            'hasNextPage': false,
            'list': [
              if (q['pageNum'] == '1')
                {
                  'id': root ? '$topic-folder' : '$topic-notes',
                  'wjmc': root
                      ? '课堂讲义'
                      : topic == 'graph'
                      ? '握手定理.txt'
                      : '${school.title}练习.txt',
                  'sfwjj': root ? '1' : '0',
                  'sfkxz': '1',
                  if (!root) 'wjhzm': 'txt',
                  'czsj': '${school.day(-1)} 14:00:00',
                },
            ],
          },
        });
      case ('POST', '/spocnewht/grwj1/downLoadFile'):
        if (q['id'] == 'graph-notes') {
          return SimHttpReply.download(
            '握手定理.txt',
            utf8.encode('握手定理：无向图中顶点的度数之和是边数的两倍。'),
          );
        }
        if (q['id'] == 'analysis-notes') {
          return SimHttpReply.download(
            '${school.title}练习.txt',
            utf8.encode('${school.title}：整理课堂例题并写出证明。'),
          );
        }
        return SimHttpReply.unsupported(req);
      case ('GET', '/spocnewht/kczy/queryXsSubmitKczyInfo')
          when const ['a1', 'a2', 'a3'].contains(q['kczyid']):
        return SimHttpReply.json({
          'code': 200,
          'content': q['kczyid'] == 'a3' ? work : null,
        });
      case ('POST', '$fs/queryFileById')
          when fileId != null && q['wjid'] == fileId:
        return SimHttpReply.json({'wjysmc': name});
      case ('GET', '$fs/downLoadFile')
          when fileId != null && q['scjlid'] == fileId:
        return SimHttpReply.download(
          name,
          state.blob(who, fileId).readAsBytesSync(),
        );
      case ('GET', '$fs/uploadFile') when q['identifier'] != null:
        state.uploads[(who, q['identifier']!)] = {};
        return SimHttpReply.json({'mc': false, 'data': null});
      case ('POST', '$fs/uploadFile'):
        return _chunk(req, who, state);
      case ('POST', '$fs/mergeFile'):
        final form = Uri.splitQueryString(req.bodyText);
        final chunks = state.uploads.remove((who, form['identifier'] ?? ''));
        if (chunks == null || chunks.isEmpty || form['filename'] == null) {
          return SimHttpReply.unsupported(req);
        }
        final bytes = <int>[];
        for (var n = 1; n <= chunks.length; n++) {
          final chunk = chunks[n];
          if (chunk == null) return SimHttpReply.unsupported(req);
          bytes.addAll(chunk);
        }
        if ('${bytes.length}' != form['totalSize']) {
          return SimHttpReply.unsupported(req);
        }
        final id = 'assignment-${DateTime.now().microsecondsSinceEpoch}';
        state.blobs.createSync();
        state.blob(who, id).writeAsBytesSync(bytes);
        data['upload'] = id;
        data['uploadName'] = form['filename'];
        return SimHttpReply.json({'id': id});
      case ('POST', '/spocnewht/kczy/submitKcz2'):
        final form = Uri.splitQueryString(req.bodyText);
        if (form['kczyid'] != 'a3' ||
            form['sskcid'] != 'course-1' ||
            form['tjfs'] != '5' ||
            form['scwjid'] == null ||
            form['scwjid'] != data['upload'] ||
            form['scwjid_name'] != data['uploadName']) {
          return SimHttpReply.unsupported(req);
        }
        if (fault == SimFault.business || fault == SimFault.ineligible) {
          return SimHttpReply.json({'code': 1, 'msg': '提交已关闭'});
        }
        final submitted = {
          'scwjid': data.remove('upload'),
          'tjzt': '已提交',
          'tjsj': campusNow()
              .toIso8601String()
              .substring(0, 19)
              .replaceFirst('T', ' '),
        };
        return state.save(
          who,
          {'submission': submitted, 'filename': data.remove('uploadName')},
          SimHttpReply.json({'code': 200, 'msg': '操作成功'}),
          fault,
        );
    }
    if (uri.path == '/spocnewht/inco/ht/queryListByPage' &&
        req.method == 'POST' &&
        work != null) {
      final body = jsonDecode(utf8.decode(school.reply(req)!.bodyBytes));
      for (final row in body['content']['list']) {
        if (row['zyid'] == 'a3') row['tjzt'] = '已提交';
      }
      return SimHttpReply.json(body);
    }
    return null;
  }

  // Core 对每片使用独立 multipart 请求。文件正文按字节还原，不把二进制解释成表单文本。
  SimHttpReply _chunk(
    SimRecordedRequest req,
    SimStudent who,
    CampusState state,
  ) {
    final boundary = req.header('content-type')?.split('boundary=').last;
    if (boundary == null || boundary.isEmpty) {
      return SimHttpReply.unsupported(req);
    }
    final fields = <String, String>{};
    for (final part in latin1.decode(req.bodyBytes).split('--$boundary')) {
      final split = part.indexOf('\r\n\r\n');
      if (split < 0 || !part.endsWith('\r\n')) continue;
      final key = RegExp(r'name="([^"]+)"')
          .firstMatch(part.substring(0, split))?[1];
      if (key != null) fields[key] = part.substring(split + 4, part.length - 2);
    }
    final number = int.tryParse(fields['chunkNumber'] ?? '');
    final chunks = state.uploads[(who, fields['identifier'] ?? '')];
    final file = fields['file'];
    if (number == null ||
        number < 1 ||
        chunks == null ||
        file == null ||
        fields['currentChunkSize'] != '${file.length}') {
      return SimHttpReply.unsupported(req);
    }
    chunks[number] = latin1.encode(file);
    return SimHttpReply.json({'mc': false, 'data': null});
  }
}
