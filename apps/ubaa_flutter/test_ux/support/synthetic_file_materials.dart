import 'dart:convert';
import 'dart:io';

import 'package:ubaa_platform/shared_accounts.dart';

final class SyntheticFileMaterials implements SecureMaterialTransport {
  SyntheticFileMaterials(Directory root)
    : file = File('${root.path}/synthetic_materials.dat');
  final File file;

  Future<Map<String, dynamic>> _load() async {
    if (!await file.exists()) return {};
    final bytes = await file.readAsBytes();
    if (bytes.first != 1) throw const FormatException('合成格式');
    return jsonDecode(utf8.decode(bytes.sublist(1))) as Map<String, dynamic>;
  }

  @override
  Future<String?> read(String key) async => (await _load())[key] as String?;
  @override
  Future<void> write(String key, String value) async => _save(
    await _load()
      ..[key] = value,
  );
  @override
  Future<void> delete(String key) async => _save(
    await _load()
      ..remove(key),
  );

  Future<void> _save(Map<String, dynamic> values) async {
    final pending = File('${file.path}.$pid.pending');
    await pending.writeAsBytes([
      1,
      ...utf8.encode(jsonEncode(values)),
    ], flush: true);
    await pending.rename(file.path);
  }
}
