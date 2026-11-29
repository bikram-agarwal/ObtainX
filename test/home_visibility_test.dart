// Home behaves like a folder: an app that lives in another folder can opt
// itself back onto the main page, and that opt-in survives folder cleanup.

import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/folders/app_folder.dart';
import 'package:obtainium/models/app.dart';
import 'package:obtainium/providers/apps_provider_updates.dart';

// The settings map must stay mutable: helpers write folder membership into it.
// ignore: prefer_const_constructors
App _app() => App(
  id: 'com.example.app',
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
}
