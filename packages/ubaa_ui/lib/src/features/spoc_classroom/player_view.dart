part of 'player_page.dart';

class _PlaybackView extends StatefulWidget {
  _PlaybackView({
    required this.playback,
    required this.controls,
    required this.onAttach,
    required this.onDetach,
  }) : super(key: ObjectKey(playback));
  final ClassroomPlayer playback;
  final Widget controls;
  final ValueChanged<ClassroomPlayer> onAttach, onDetach;

  @override
  State<_PlaybackView> createState() => _PlaybackViewState();
}

class _PlaybackViewState extends State<_PlaybackView> {
  @override
  void initState() {
    super.initState();
    widget.onAttach(widget.playback);
  }

  @override
  void dispose() {
    widget.onDetach(widget.playback);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Center(
        child: ValueListenableBuilder<VideoPlaybackState>(
          valueListenable: widget.playback.state,
          builder: (context, state, _) => AspectRatio(
            aspectRatio: switch (state.aspectRatio) {
              final r? when r > 0 => r,
              _ => 16 / 9,
            },
            child: widget.playback.buildView(),
          ),
        ),
      ),
      widget.controls,
    ],
  );
}

class _VideoMessage extends StatelessWidget {
  const _VideoMessage({
    required this.icon,
    required this.title,
    required this.detail,
    required this.primary,
    this.alternatives = const [],
  });
  final IconData icon;
  final String title, detail;
  final (String, VoidCallback) primary;
  final List<(String, VoidCallback)> alternatives;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white70, size: 36),
            const SizedBox(height: 8),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(color: Colors.white),
            ),
            const SizedBox(height: 4),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton(onPressed: primary.$2, child: Text(primary.$1)),
                for (final (label, action) in alternatives)
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white54),
                    ),
                    onPressed: action,
                    child: Text(label),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
