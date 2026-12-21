import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show BhpanItem, BhpanPage;
import 'package:ubaa_app/domain.dart';

DateTime? _time(int? value) => value == null
    ? null
    : DateTime.fromMillisecondsSinceEpoch(value * 1000, isUtc: true);

BhpanItem bhpanItem(rust.BhpanItem i) => BhpanItem(
  handle: i.handle,
  name: i.name,
  kind: i.kind,
  scope: i.scope,
  bytes: i.bytes,
  createdAt: _time(i.createdAt),
  modifiedAt: _time(i.modifiedAt),
);

BhpanPage bhpanPage(rust.BhpanPage p) => BhpanPage(
  items: List.unmodifiable(p.items.map(bhpanItem)),
  range: p.range,
  route: p.route,
  fetchedAt: _time(p.fetchedAt)!,
);
