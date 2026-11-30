// Home behaves like a folder: an app that lives in another folder can opt
// itself back onto the main page, and that opt-in survives folder cleanup.

import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/folders/app_folder.dart';
import 'package:obtainium/models/app.dart';
import 'package:obtainium/providers/apps_provider_updates.dart';

// The settings map must stay mutable: helpers write folder membership into it.
// ignore: prefer_const_constructors
App _app([String id = 'com.example.app']) => App(
  id: id,
  url: 'https://example.com/app',
  author: 'Author',
  name: 'App',
  latestVersion: '1.0',
  preferredApkIndex: 0,
  additionalSettings: <String, dynamic>{},
);

void main() {
  const spreadFolder = 'folder-spread';

  group('appShowsOnMainPage', () {
    test('an app in no folder is always on the main page', () {
      expect(appShowsOnMainPage(_app(), {}), isTrue);
      expect(appShowsOnMainPage(_app(), {spreadFolder}), isTrue);
    });

    test('an app in a folder is hidden until it opts in', () {
      final app = _app();
      addAppToFolder(app, spreadFolder, 'Spread');
      expect(appShowsOnMainPage(app, {spreadFolder}), isFalse);

      setAppShowsOnHome(app, true);
      expect(appOptedIntoHome(app), isTrue);
      expect(appShowsOnMainPage(app, {spreadFolder}), isTrue);

      setAppShowsOnHome(app, false);
      expect(appOptedIntoHome(app), isFalse);
      expect(appShowsOnMainPage(app, {spreadFolder}), isFalse);
    });

    test('a membership pointing at a deleted folder does not hide the app', () {
      final app = _app();
      addAppToFolder(app, spreadFolder, 'Spread');
      // The folder no longer exists, so the stale membership is inert.
      expect(appShowsOnMainPage(app, {}), isTrue);
    });

    test('the home opt-in survives folder cleanup', () {
      final app = _app();
      addAppToFolder(app, spreadFolder, 'Spread');
      setAppShowsOnHome(app, true);

      clearAllFoldersFromApp(app);
      expect(folderIdsForApp(app), isEmpty);
      expect(appOptedIntoHome(app), isTrue, reason: 'opt-in is stored apart');
      expect(appShowsOnMainPage(app, {spreadFolder}), isTrue);
    });

    test('multiple folders: one live membership is enough to hide', () {
      final app = _app();
      addAppToFolder(app, 'folder-a', 'A');
      addAppToFolder(app, 'folder-b', 'B');
      expect(appShowsOnMainPage(app, {'folder-a'}), isFalse);
      expect(appShowsOnMainPage(app, {'folder-a', 'folder-b'}), isFalse);

      setAppShowsOnHome(app, true);
      expect(appShowsOnMainPage(app, {'folder-a', 'folder-b'}), isTrue);
    });
  });

  group('resolveShowOnHomeAfterSave', () {
    test('an untouched box keeps an existing opt-in', () {
      expect(
        resolveShowOnHomeAfterSave(
          touched: false,
          desired: false,
          hasLiveFolder: true,
          current: true,
        ),
        isTrue,
        reason: 'mixed multi-selection must not clear another app flag',
      );
    });

    test('an untouched box drops a flag with no folder left', () {
      expect(
        resolveShowOnHomeAfterSave(
          touched: false,
          desired: true,
          hasLiveFolder: false,
          current: true,
        ),
        isFalse,
      );
    });

    test('a deliberate tick sticks only while a folder remains', () {
      expect(
        resolveShowOnHomeAfterSave(
          touched: true,
          desired: true,
          hasLiveFolder: true,
          current: false,
        ),
        isTrue,
      );
      expect(
        resolveShowOnHomeAfterSave(
          touched: true,
          desired: true,
          hasLiveFolder: false,
          current: false,
        ),
        isFalse,
        reason: 'nothing to keep on Home without a folder',
      );
    });

    test('a deliberate untick clears the flag', () {
      expect(
        resolveShowOnHomeAfterSave(
          touched: true,
          desired: false,
          hasLiveFolder: true,
          current: true,
        ),
        isFalse,
      );
    });
  });

  group('appIdsForManualRefresh', () {
    List<String> idsFor(App app, {bool showFolderedApps = false}) =>
        appIdsForManualRefresh(
          apps: [app],
          onDemandOnlyList: false,
          folderId: null,
          showFolderedAppsOnMainPage: showFolderedApps,
          existingFolderIds: {spreadFolder},
        );

    test('an app opted onto Home is refreshed though it sits in a folder', () {
      final app = _app();
      addAppToFolder(app, spreadFolder, 'Spread');
      expect(idsFor(app), isEmpty);

      setAppShowsOnHome(app, true);
      expect(idsFor(app), [app.listingKey]);
    });

    test('the global switch still lists every foldered app', () {
      final app = _app();
      addAppToFolder(app, spreadFolder, 'Spread');
      expect(idsFor(app, showFolderedApps: true), [app.listingKey]);
    });
  });

  group('appsEligibleForHomeToggle', () {
    test('an unfoldered app is never part of the toggle', () {
      final App foldered = _app('com.example.foldered');
      addAppToFolder(foldered, spreadFolder, 'Spread');
      setAppShowsOnHome(foldered, true);
      final App loose = _app('com.example.loose');

      final List<App> eligible = appsEligibleForHomeToggle(
        [foldered, loose],
        {spreadFolder},
      );
      // Only the foldered app is acted on, so the bulk action neither leaves a
      // stale opt-in on the loose app nor loses the existing one.
      expect(eligible, [foldered]);
      expect(appOptedIntoHome(loose), isFalse);
      expect(appOptedIntoHome(foldered), isTrue);
    });

    test('an app whose folder was deleted is not eligible', () {
      final App app = _app('com.example.orphan');
      addAppToFolder(app, 'folder-deleted', 'Gone');
      expect(appsEligibleForHomeToggle([app], {spreadFolder}), isEmpty);
    });

    test('a folder created while the dialog is open counts', () {
      final App app = _app('com.example.new-folder-app');
      addAppToFolder(app, 'folder-new', 'New');
      // The save handler reads the folder list after "New folder", so an id
      // that only exists by then still makes the app eligible.
      expect(appsEligibleForHomeToggle([app], {'folder-new'}), [app]);
    });
  });
}
