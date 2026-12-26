import 'package:flutter/material.dart';
import 'package:ubaa_app/src/ui/theme.dart';

import '../../shared/text.dart' show uiNonBlank;

class CourseworkOverview extends StatelessWidget {
  const CourseworkOverview({super.key, required this.termCode, this.termName});

  final String termCode;
  final String? termName;

  @override
  Widget build(BuildContext context) {
    final name = uiNonBlank(termName);
    final code = uiNonBlank(termCode);
    if (name == null && code == null) return const SizedBox.shrink();
    return Padding(
      padding: UbaaTheme.pageInsets(context, top: 12, bottom: 0),
      child: SizedBox(
        width: double.infinity,
        child: Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              '学期：${name ?? code}${name != null && code != null ? '（$code）' : ''}',
            ),
          ),
        ),
      ),
    );
  }
}
