import 'package:flutter/material.dart';

class AiChatTitle extends StatelessWidget {
  const AiChatTitle(this.title, {super.key});
  final String title;

  @override
  Widget build(BuildContext context) =>
      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis);
}
