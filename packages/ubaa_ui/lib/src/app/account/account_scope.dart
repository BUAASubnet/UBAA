import 'package:flutter/widgets.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

@immutable
class AccountScopeControls {
  const AccountScopeControls({
    required this.scope,
    this.onCampusPreferenceChanged,
  });

  final AccountScope scope;
  final Future<void> Function(CampusPreference)? onCampusPreferenceChanged;

  @override
  bool operator ==(Object other) =>
      other is AccountScopeControls &&
      other.scope == scope &&
      other.onCampusPreferenceChanged == onCampusPreferenceChanged;

  @override
  int get hashCode => Object.hash(scope, onCampusPreferenceChanged);
}

class AccountScopeScope extends InheritedWidget {
  const AccountScopeScope({
    required this.controls,
    required super.child,
    super.key,
  });

  final AccountScopeControls controls;

  static AccountScopeControls? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AccountScopeScope>()?.controls;

  static AccountScope effectiveScopeOf(BuildContext context) =>
      maybeOf(context)?.scope ?? AccountScope.initial;

  @override
  bool updateShouldNotify(AccountScopeScope oldWidget) =>
      controls != oldWidget.controls;
}
