import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/installers/installer.dart';
import 'package:obtainium/providers/installer_provider.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/source_provider.dart';

/// Installs by handing the downloaded file to a user-chosen installer app
/// (Settings → Third-Party mode). This delegates to the existing native
/// `launchInstallIntent` bridge via [installApkViaThirdParty] — the exact
/// mechanism fork main uses — rather than reinventing the handoff. The target
/// package + activity are what the settings UI writes
/// (externalInstallerPackage / externalInstallerComponent).
///
/// Intentional divergence — do not "fix": ObtainX never asks the installer for
/// a result (no `Intent.EXTRA_RETURN_RESULT`, no `ExternalInstallResult`).
/// Upstream Obtainium adopted that result-request handoff (#3091); ObtainX
/// removed it (b9228270) because it makes installers close their own Open/Done
/// screen. Completion comes from the native package-broadcast watcher in
/// MainActivity. See localdocs UPSTREAM_SYNC_GUIDE §3.10/§5.
class ExternalInstaller extends Installer {
  ExternalInstaller(super.settingsProvider);

  @override
  String get modeKey => 'external';

  @override
  bool get wantsContainerHandoff => true;

  @override
  Future<bool> canInstallSilently(App app) async {
    unawaited(
      LogsProvider().add(
        'App will not be installed silently: the external installer always '
        'requires user interaction: ${app.id}',
      ),
    );
    return false;
  }

  @override
  Future<bool> checkPermission() async =>
      settingsProvider.externalInstallerPackage != null;

  @override
  Future<void> ensurePermission({ThemeData? toastTheme}) async {
    if (settingsProvider.externalInstallerPackage == null) {
      throw ObtainiumError(
        tr('externalInstallerRequired'),
        fixTarget: AppFixTarget.settingsInstallerSetup,
      );
    }
  }

  @override
  Future<InstallResult> installApk(
    List<String> apkFilePaths, {
    required String appId,
    Map<String, dynamic> installOptions = const {},
  }) async {
    final String? targetPackage = settingsProvider.externalInstallerPackage;
    final String? targetActivity = settingsProvider.externalInstallerComponent;
    if (targetPackage == null ||
        targetActivity == null ||
        apkFilePaths.isEmpty) {
      throw ObtainiumError(
        tr('externalInstallerRequired'),
        fixTarget: AppFixTarget.settingsInstallerSetup,
      );
    }
    // Hand off to the chosen installer via the existing, working native
    // `launchInstallIntent` path. The comma-joined convention lets split /
    // bundle installs be handed off whole (matches fork main).
    final bool ok;
    try {
      ok = await installApkViaThirdParty(
        apkFilePaths.join(','),
        targetPackage: targetPackage,
        targetActivity: targetActivity,
        expectedPackageName: appId,
      );
    } on PlatformException catch (e) {
      if (e.code == 'EXTERNAL_INSTALLER_NOT_FOUND') {
        throw ObtainiumError(
          tr('externalInstallerNotFound', args: [targetPackage]),
          fixTarget: AppFixTarget.settingsInstallerFix,
        );
      }
      rethrow;
    }
    // A false here only means "not confirmed yet" - the installer never reports
    // its own result, and it may still be installing in the background. Treating
    // that as cancelled would drop the pending receipt the package broadcast
    // needs to match against later (#301).
    return ok ? InstallResult.success() : InstallResult.handedOff();
  }
}
