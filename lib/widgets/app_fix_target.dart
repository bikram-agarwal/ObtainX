import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Destinations in ObtainX where a user can resolve a configuration, folder,
/// installer, or credential issue surfaced by a warning or error.
enum AppFixTarget {
  /// Backup tab → ObtainX backup folder row.
  backupExportFolder,

  /// Backup tab → Update assets backup (APK save) folder row.
  backupApkSaveFolder,

  /// Settings → Integrations → Installer row (broken/unavailable installer).
  settingsInstallerFix,

  /// Settings → Integrations → Installer row (installer not yet configured).
  settingsInstallerSetup,

  /// Settings → Source-specific → Access tokens row.
  settingsAccessTokens,
}

extension AppFixTargetAction on AppFixTarget {
  /// Short, context-specific action label for SnackBars, dialogs, and banners.
  String get actionLabel => switch (this) {
    AppFixTarget.backupExportFolder ||
    AppFixTarget.backupApkSaveFolder ||
    AppFixTarget.settingsInstallerFix => tr('fixActionFix'),
    AppFixTarget.settingsInstallerSetup => tr('fixActionSetUp'),
    AppFixTarget.settingsAccessTokens => tr('fixActionAddToken'),
  };
}

/// Signal emitted when a page should scroll to and briefly highlight [target].
/// [nonce] distinguishes repeated navigations to the same target.
@immutable
class AppFixHighlightSignal {
  const AppFixHighlightSignal({required this.target, required this.nonce});

  final AppFixTarget target;
  final int nonce;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppFixHighlightSignal &&
          other.target == target &&
          other.nonce == nonce;

  @override
  int get hashCode => Object.hash(target, nonce);
}

typedef AppFixTargetNavigator = Future<void> Function(AppFixTarget target);

/// Registered by [HomePageState] so snackbars, dialogs, and providers can jump
/// directly to a fix target without importing the page tree.
AppFixTargetNavigator? appFixTargetNavigator;

/// Navigates to [target] if a navigator handler is registered.
void triggerAppFixTarget(AppFixTarget target) {
  final AppFixTargetNavigator? handler = appFixTargetNavigator;
  if (handler == null) return;
  unawaited(handler(target));
}

/// Briefly tints its [child] with a Material 3 Expressive tonal highlight
/// whenever [signal] fires for one of [targets].
///
/// Designed to sit directly inside an [M3eExpressiveSettingsCard] item so the
/// card's clipped [Material] automatically provides matching corner radii.
class AppFixHighlight extends StatefulWidget {
  const AppFixHighlight({
    super.key,
    required this.targets,
    required this.signal,
    required this.child,
  });

  final Set<AppFixTarget> targets;
  final ValueListenable<AppFixHighlightSignal?> signal;
  final Widget child;

  @override
  State<AppFixHighlight> createState() => _AppFixHighlightState();
}

class _AppFixHighlightState extends State<AppFixHighlight> {
  static const Duration _highlightHoldDuration = Duration(milliseconds: 1200);
  static const Duration _highlightFadeInDuration = Duration(milliseconds: 280);
  static const Duration _highlightFadeOutDuration = Duration(milliseconds: 450);

  bool _highlighted = false;
  Timer? _fadeOutTimer;
  int? _lastHandledNonce;

  @override
  void initState() {
    super.initState();
    widget.signal.addListener(_onSignalChanged);
    _checkCurrentSignal();
  }

  @override
  void didUpdateWidget(covariant AppFixHighlight oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.signal != widget.signal) {
      oldWidget.signal.removeListener(_onSignalChanged);
      widget.signal.addListener(_onSignalChanged);
      _checkCurrentSignal();
    }
  }

  void _onSignalChanged() {
    _checkCurrentSignal();
  }

  void _checkCurrentSignal() {
    final AppFixHighlightSignal? current = widget.signal.value;
    if (current == null ||
        !widget.targets.contains(current.target) ||
        current.nonce == _lastHandledNonce) {
      return;
    }
    _lastHandledNonce = current.nonce;
    _fadeOutTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _highlighted = true;
    });
    _fadeOutTimer = Timer(_highlightHoldDuration, () {
      if (!mounted) return;
      setState(() {
        _highlighted = false;
      });
    });
  }

  @override
  void dispose() {
    _fadeOutTimer?.cancel();
    widget.signal.removeListener(_onSignalChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: _highlighted
          ? _highlightFadeInDuration
          : _highlightFadeOutDuration,
      curve: Curves.easeInOutCubicEmphasized,
      color: _highlighted
          ? colorScheme.primary.withValues(alpha: 0.18)
          : Colors.transparent,
      child: widget.child,
    );
  }
}
