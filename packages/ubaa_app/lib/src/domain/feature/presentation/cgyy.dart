part of '../presentation.dart';

final class CgyyPurposePresentation extends FeaturePresentation {
  const CgyyPurposePresentation({
    required this.key,
    required this.name,
    required this.isStaticFallback,
  });
  final int key;
  final String name;
  final bool isStaticFallback;
}

final class CgyyLockPresentation extends FeaturePresentation {
  const CgyyLockPresentation({required this.available});
  final bool available;
}
