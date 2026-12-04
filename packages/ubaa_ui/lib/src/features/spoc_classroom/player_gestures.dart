import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart' show ClassroomPlaybackSource;

import 'classroom_format.dart' show mediaClock;

typedef ClassroomSourceControl = ({
  List<ClassroomPlaybackSource> sources,
  ClassroomPlaybackSource? current,
  void Function(ClassroomPlaybackSource) onSwitch,
});

/// 播放器触摸手势所需的宿主状态调节回调（亮度、音量与长按临时倍速）。
class ClassroomPlayerGestures {
  const ClassroomPlayerGestures({
    required this.brightness,
    required this.onBrightness,
    required this.onVolume,
    required this.onTemporaryRate,
  });

  final ValueListenable<double> brightness;
  final ValueChanged<double> onBrightness;
  final ValueChanged<double> onVolume;
  final ValueChanged<double?> onTemporaryRate;
}

enum PlayerDragKind { brightness, volume }

double computeBoostRate(double currentRate, List<double> rates) {
  if (rates.isEmpty) return currentRate;
  if (currentRate < 2.0) {
    if (rates.contains(2.0)) return 2.0;
    final upToTwo = rates.where((r) => r > currentRate && r <= 2.0);
    if (upToTwo.isNotEmpty) return upToTwo.reduce(math.max);
    return rates.reduce(math.max);
  }
  final higher = rates.where((r) => r > currentRate);
  return higher.isEmpty ? currentRate : higher.reduce(math.min);
}

class PlayerMeterHud extends StatelessWidget {
  const PlayerMeterHud({super.key, required this.kind, required this.value});

  final PlayerDragKind kind;
  final double value;

  @override
  Widget build(BuildContext context) {
    final v = value.clamp(0.0, 1.0).toDouble();
    final icon = switch (kind) {
      PlayerDragKind.brightness => Icons.brightness_6_rounded,
      PlayerDragKind.volume when v <= 0.001 => Icons.volume_off_rounded,
      PlayerDragKind.volume when v < 0.5 => Icons.volume_down_rounded,
      PlayerDragKind.volume => Icons.volume_up_rounded,
    };
    final label = switch (kind) {
      PlayerDragKind.brightness => '亮度 ${(v * 100).round()}%',
      PlayerDragKind.volume => '音量 ${(v * 100).round()}%',
    };
    return IgnorePointer(
      child: Center(
        child: Container(
          width: 156,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xCC000000),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, color: Colors.white, size: 22),
                  const SizedBox(width: 8),
                  Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: v,
                  minHeight: 4,
                  backgroundColor: Colors.white24,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class PlayerSeekHud extends StatelessWidget {
  const PlayerSeekHud({
    super.key,
    required this.target,
    required this.duration,
    required this.delta,
  });

  final Duration target;
  final Duration duration;
  final Duration delta;

  @override
  Widget build(BuildContext context) {
    final secs = delta.inSeconds;
    final deltaText = secs >= 0 ? '+${secs}s' : '${secs}s';
    final ratio = duration.inMilliseconds > 0
        ? (target.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    return IgnorePointer(
      child: Center(
        child: Container(
          width: 176,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xCC000000),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${mediaClock(target)} / ${mediaClock(duration)}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                deltaText,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 13,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: ratio.toDouble(),
                  minHeight: 4,
                  backgroundColor: Colors.white24,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class PlayerBoostHud extends StatelessWidget {
  const PlayerBoostHud({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Align(
      alignment: Alignment.topCenter,
      child: Container(
        margin: const EdgeInsets.only(top: 16),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xCC000000),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.fast_forward_rounded,
              color: Colors.white,
              size: 18,
            ),
            const SizedBox(width: 6),
            Text(
              '$label 倍速播放中',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
