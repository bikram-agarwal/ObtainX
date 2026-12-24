import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/pages/update_history.dart';
import 'package:obtainium/providers/apps_provider_import_export.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:obtainium/version/app_version.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  group('classifyUpdateHistoryEventType', () {
    test('returns trackOnly when isTrackOnly is true', () {
      expect(
        classifyUpdateHistoryEventType(
          isTrackOnly: true,
          previousVersion: '1.0.0',
          newVersion: '2.0.0',
        ),
        UpdateHistoryEventType.trackOnly,
      );
    });

    test('returns install when previousVersion is null or empty', () {
      expect(
        classifyUpdateHistoryEventType(
          isTrackOnly: false,
          previousVersion: null,
          newVersion: '1.0.0',
        ),
        UpdateHistoryEventType.install,
      );
      expect(
        classifyUpdateHistoryEventType(
          isTrackOnly: false,
          previousVersion: '  ',
          newVersion: '1.0.0',
        ),
        UpdateHistoryEventType.install,
      );
    });

    test('uses version codes when both are present and differ', () {
      expect(
        classifyUpdateHistoryEventType(
          isTrackOnly: false,
          previousVersion: '1.0.0',
          newVersion: '1.1.0',
          previousVersionCode: 100,
          newVersionCode: 110,
        ),
        UpdateHistoryEventType.update,
      );
      expect(
        classifyUpdateHistoryEventType(
          isTrackOnly: false,
          previousVersion: '1.1.0',
          newVersion: '1.0.0',
          previousVersionCode: 110,
          newVersionCode: 100,
        ),
        UpdateHistoryEventType.downgrade,
      );
    });

    test('falls back to version string comparison', () {
      expect(
        classifyUpdateHistoryEventType(
          isTrackOnly: false,
          previousVersion: '2.0.0',
          newVersion: '1.9.0',
        ),
        UpdateHistoryEventType.downgrade,
      );
      expect(
        classifyUpdateHistoryEventType(
          isTrackOnly: false,
          previousVersion: '1.9.0',
          newVersion: '2.0.0',
        ),
        UpdateHistoryEventType.update,
      );
    });
  });

  group('UpdateHistoryProvider', () {
    late Directory tempDir;
    late UpdateHistoryProvider provider;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('update_history_test_');
      provider = UpdateHistoryProvider(
        dbPath: '${tempDir.path}/update_history.db',
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await provider.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('records, orders newest-first, and deduplicates entries', () async {
      final t1 = DateTime.utc(2026, 5, 1, 10, 0);
      final t2 = DateTime.utc(2026, 5, 2, 12, 30);

      final first = UpdateHistoryEntry(
        packageId: 'com.example.alpha',
        listingKey: 'com.example.alpha',
        appName: 'Alpha',
        previousVersion: null,
        newVersion: '1.0.0',
        newVersionCode: 10,
        eventType: UpdateHistoryEventType.install,
        trigger: UpdateHistoryTrigger.manual,
        installedAt: t1,
      );
      final second = UpdateHistoryEntry(
        packageId: 'com.example.alpha',
        listingKey: 'com.example.alpha',
        appName: 'Alpha',
        previousVersion: '1.0.0',
        newVersion: '1.1.0',
        previousVersionCode: 10,
        newVersionCode: 11,
        eventType: UpdateHistoryEventType.update,
        trigger: UpdateHistoryTrigger.background,
        installedAt: t2,
      );

      expect(await provider.record(first), isTrue);
      expect(await provider.record(second), isTrue);
      // Duplicate of second (same packageId, versionCode, installedAt) ignored.
      expect(await provider.record(second), isFalse);

      final entries = await provider.getEntries();
      expect(entries.length, 2);
      expect(entries.first.newVersion, '1.1.0');
      expect(entries.first.trigger, UpdateHistoryTrigger.background);
      expect(entries.last.newVersion, '1.0.0');
      expect(entries.last.eventType, UpdateHistoryEventType.install);
    });

    test('filters by trigger, eventType, app, and search query', () async {
      await provider.record(
        UpdateHistoryEntry(
          packageId: 'com.example.foo_bar',
          listingKey: 'com.example.foo_bar',
          appName: 'Foo App',
          previousVersion: '1.0.0',
          newVersion: '2.0.0',
          newVersionCode: 20,
          eventType: UpdateHistoryEventType.update,
          trigger: UpdateHistoryTrigger.background,
          installedAt: DateTime.utc(2026, 5, 1, 9, 0),
        ),
      );
      await provider.record(
        UpdateHistoryEntry(
          packageId: 'com.example.baz',
          listingKey: 'com.example.baz@F-Droid',
          appName: 'Baz Tracked',
          previousVersion: '3.0.0',
          newVersion: '3.1.0',
          eventType: UpdateHistoryEventType.trackOnly,
          trigger: UpdateHistoryTrigger.manual,
          installedAt: DateTime.utc(2026, 5, 1, 10, 0),
        ),
      );

      final bgOnly = await provider.getEntries(
        trigger: UpdateHistoryTrigger.background,
      );
      expect(bgOnly.map((e) => e.packageId), ['com.example.foo_bar']);

      final trackOnly = await provider.getEntries(
        eventType: UpdateHistoryEventType.trackOnly,
      );
      expect(trackOnly.map((e) => e.packageId), ['com.example.baz']);

      final byListing = await provider.getEntries(
        listingKey: 'com.example.baz@F-Droid',
      );
      expect(byListing.length, 1);

      // Escaped LIKE wildcard '_' matches literal underscore, not arbitrary char.
      final underscoreSearch = await provider.getEntries(query: 'foo_bar');
      expect(underscoreSearch.map((e) => e.packageId), ['com.example.foo_bar']);

      final versionSearch = await provider.getEntries(query: '3.1.0');
      expect(versionSearch.map((e) => e.packageId), ['com.example.baz']);
    });

    test('exports and merges imported JSON with deduplication', () async {
      final entry = UpdateHistoryEntry(
        packageId: 'com.example.one',
        listingKey: 'com.example.one',
        appName: 'One',
        previousVersion: '1.0',
        newVersion: '2.0',
        previousVersionCode: 1,
        newVersionCode: 2,
        eventType: UpdateHistoryEventType.update,
        trigger: UpdateHistoryTrigger.manual,
        installedAt: DateTime.utc(2026, 6, 1, 8, 15),
      );
      await provider.record(entry);

      final exported = await provider.exportToJson();
      expect(exported.length, 1);

      // Re-importing same entry adds 0; adding a new entry + malformed item adds 1.
      final added = await provider.importFromJson([
        ...exported,
        {'invalid': true},
        UpdateHistoryEntry(
          packageId: 'com.example.two',
          listingKey: 'com.example.two',
          appName: 'Two',
          previousVersion: '2.0',
          newVersion: '1.5',
          previousVersionCode: 20,
          newVersionCode: 15,
          eventType: UpdateHistoryEventType.downgrade,
          trigger: UpdateHistoryTrigger.manual,
          installedAt: DateTime.utc(2026, 6, 2, 14, 0),
        ).toBackupJson(),
      ]);
      expect(added, 1);

      final all = await provider.getEntries();
      expect(all.length, 2);
      expect(all.first.eventType, UpdateHistoryEventType.downgrade);
    });

    test('clears all or per-app entries', () async {
      await provider.record(
        UpdateHistoryEntry(
          packageId: 'com.example.a',
          listingKey: 'com.example.a',
          appName: 'A',
          previousVersion: null,
          newVersion: '1.0',
          newVersionCode: 1,
          eventType: UpdateHistoryEventType.install,
          trigger: UpdateHistoryTrigger.manual,
          installedAt: DateTime.utc(2026, 6, 1, 1, 0),
        ),
      );
      await provider.record(
        UpdateHistoryEntry(
          packageId: 'com.example.b',
          listingKey: 'com.example.b',
          appName: 'B',
          previousVersion: null,
          newVersion: '1.0',
          newVersionCode: 1,
          eventType: UpdateHistoryEventType.install,
          trigger: UpdateHistoryTrigger.manual,
          installedAt: DateTime.utc(2026, 6, 1, 2, 0),
        ),
      );

      expect(await provider.clear(packageId: 'com.example.a'), 1);
      expect((await provider.getEntries()).map((e) => e.packageId), [
        'com.example.b',
      ]);

      expect(await provider.clear(), 1);
      expect(await provider.getEntries(), isEmpty);
    });
  });

  group('InstallReleaseSnapshot & ExportSchema', () {
    test('InstallReleaseSnapshot preserves history context in JSON', () {
      const app = App(
        id: 'com.example.app',
        url: 'https://github.com/example/app',
        author: 'example',
        name: 'Example',
        installedVersion: '1.0.0',
        latestVersion: '1.2.0',
        apkUrls: [MapEntry('app.apk', 'https://example.com/app.apk')],
        preferredApkIndex: 0,
        additionalSettings: {'observedVersionCode': 10},
      );
      final snapshot = InstallReleaseSnapshot.fromApp(app, isBackground: true);
      final decoded = InstallReleaseSnapshot.fromJson(snapshot.toJson());
      expect(decoded, isNotNull);
      expect(decoded!.previousVersion, '1.0.0');
      expect(decoded.previousVersionCode, 10);
      expect(decoded.isBackground, isTrue);
    });

    test('ExportSchema round-trips updateHistory and omits when empty', () {
      final schemaWithHistory = ExportSchema(
        schemaVersion: currentExportSchemaVersion,
        exportedAt: '2026-06-01T00:00:00Z',
        appVersion: '2.37.0',
        apps: const [],
        updateHistory: const [
          {
            'packageId': 'com.example.app',
            'newVersion': '1.0.0',
            'installedAt': 1700000000000,
          },
        ],
      );
      final jsonWith = schemaWithHistory.toJson();
      expect(jsonWith.containsKey('updateHistory'), isTrue);
      final parsedWith = ExportSchema.fromJson(jsonWith);
      expect(parsedWith.updateHistory?.length, 1);

      final schemaWithout = ExportSchema(
        schemaVersion: currentExportSchemaVersion,
        exportedAt: '2026-06-01T00:00:00Z',
        appVersion: '2.37.0',
        apps: const [],
      );
      expect(schemaWithout.toJson().containsKey('updateHistory'), isFalse);
      expect(
        ExportSchema.fromJson(schemaWithout.toJson()).updateHistory,
        isNull,
      );
    });
  });

  group('groupUpdateHistoryByDate', () {
    test('groups newest-first entries by local calendar day', () {
      final entries = [
        UpdateHistoryEntry(
          packageId: 'a',
          listingKey: 'a',
          appName: 'A',
          previousVersion: '1',
          newVersion: '2',
          eventType: UpdateHistoryEventType.update,
          trigger: UpdateHistoryTrigger.manual,
          installedAt: DateTime(2026, 6, 3, 18, 0),
        ),
        UpdateHistoryEntry(
          packageId: 'b',
          listingKey: 'b',
          appName: 'B',
          previousVersion: '1',
          newVersion: '2',
          eventType: UpdateHistoryEventType.update,
          trigger: UpdateHistoryTrigger.manual,
          installedAt: DateTime(2026, 6, 3, 9, 0),
        ),
        UpdateHistoryEntry(
          packageId: 'c',
          listingKey: 'c',
          appName: 'C',
          previousVersion: null,
          newVersion: '1',
          eventType: UpdateHistoryEventType.install,
          trigger: UpdateHistoryTrigger.background,
          installedAt: DateTime(2026, 6, 2, 23, 0),
        ),
      ];
      final groups = groupUpdateHistoryByDate(entries);
      expect(groups.length, 2);
      expect(groups[0].day, DateTime(2026, 6, 3));
      expect(groups[0].entries.length, 2);
      expect(groups[1].day, DateTime(2026, 6, 2));
      expect(groups[1].entries.length, 1);
    });
  });

  group('UpdateHistoryProvider stored changelogs (#464)', () {
    late Directory tempDir;
    late UpdateHistoryProvider provider;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'update_history_changelog_test_',
      );
      provider = UpdateHistoryProvider(
        dbPath: '${tempDir.path}/update_history.db',
        factory: databaseFactoryFfi,
      );
    });

    tearDown(() async {
      await provider.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('stores changelog lazily, projects hasChangeLog in list queries, and omits it from backup JSON', () async {
      final t1 = DateTime.utc(2026, 7, 1, 10, 0);
      final t2 = DateTime.utc(2026, 7, 2, 12, 0);

      await provider.record(
        UpdateHistoryEntry(
          packageId: 'com.example.app',
          listingKey: 'com.example.app',
          appName: 'Example',
          previousVersion: '1.0.0',
          newVersion: '1.1.0',
          eventType: UpdateHistoryEventType.update,
          trigger: UpdateHistoryTrigger.manual,
          installedAt: t1,
          changeLog: '  ## What changed\n- Fixed crash  ',
        ),
      );
      await provider.record(
        UpdateHistoryEntry(
          packageId: 'com.example.app',
          listingKey: 'com.example.app',
          appName: 'Example',
          previousVersion: '1.1.0',
          newVersion: '1.2.0',
          eventType: UpdateHistoryEventType.update,
          trigger: UpdateHistoryTrigger.background,
          installedAt: t2,
          changeLog: '   ',
        ),
      );

      final List<UpdateHistoryEntry> entries = await provider.getEntries();
      expect(entries.length, 2);

      // Newest (1.2.0) had whitespace-only changelog -> stored as null.
      expect(entries[0].newVersion, '1.2.0');
      expect(entries[0].hasChangeLog, isFalse);
      expect(entries[0].changeLog, isNull);
      expect(await provider.getChangeLog(entries[0].id!), isNull);

      // Older (1.1.0) has a stored changelog, omitted from list projection
      // and loaded on demand via getChangeLog.
      expect(entries[1].newVersion, '1.1.0');
      expect(entries[1].hasChangeLog, isTrue);
      expect(entries[1].changeLog, isNull);
      expect(
        await provider.getChangeLog(entries[1].id!),
        '## What changed\n- Fixed crash',
      );

      // Backup JSON must stay small and exclude changelogs.
      final List<Map<String, dynamic>> backup = await provider.exportToJson();
      expect(backup.length, 2);
      for (final Map<String, dynamic> row in backup) {
        expect(row.containsKey('changeLog'), isFalse);
        expect(row.containsKey('change_log'), isFalse);
      }
    });

    test('caps oversized changelogs cleanly', () {
      final String huge = 'a' * (maxStoredUpdateHistoryChangeLogChars + 500);
      final String? normalized = normalizeStoredUpdateHistoryChangeLog(huge);
      expect(normalized, isNotNull);
      expect(normalized!.length, maxStoredUpdateHistoryChangeLogChars + 3);
      expect(normalized.endsWith('...'), isTrue);
    });

    test('migrates v1 database to v2 without losing existing rows', () async {
      final String dbFile = '${tempDir.path}/legacy_v1.db';
      final Database v1Db = await databaseFactoryFfi.openDatabase(
        dbFile,
        options: OpenDatabaseOptions(
          version: 1,
          singleInstance: false,
          onCreate: (Database db, int version) async {
            await db.execute('''
CREATE TABLE $updateHistoryTable (
  _id INTEGER PRIMARY KEY AUTOINCREMENT,
  package_id TEXT NOT NULL,
  listing_key TEXT NOT NULL,
  app_name TEXT NOT NULL,
  previous_version TEXT,
  new_version TEXT NOT NULL,
  previous_version_code INTEGER,
  new_version_code INTEGER,
  event_type TEXT NOT NULL,
  trigger TEXT NOT NULL,
  installed_at INTEGER NOT NULL,
  dedupe_key TEXT NOT NULL UNIQUE
)
''');
            await db.insert(updateHistoryTable, <String, Object?>{
              'package_id': 'com.legacy.app',
              'listing_key': 'com.legacy.app',
              'app_name': 'Legacy',
              'previous_version': '1.0',
              'new_version': '2.0',
              'event_type': 'update',
              'trigger': 'manual',
              'installed_at': DateTime.utc(2026, 1, 1).millisecondsSinceEpoch,
              'dedupe_key': 'com.legacy.app|2.0|update|1767225600000',
            });
          },
        ),
      );
      await v1Db.close();

      final UpdateHistoryProvider migrated = UpdateHistoryProvider(
        dbPath: dbFile,
        factory: databaseFactoryFfi,
      );
      addTearDown(migrated.close);

      final List<UpdateHistoryEntry> before = await migrated.getEntries();
      expect(before.length, 1);
      expect(before.first.hasChangeLog, isFalse);

      await migrated.record(
        UpdateHistoryEntry(
          packageId: 'com.legacy.app',
          listingKey: 'com.legacy.app',
          appName: 'Legacy',
          previousVersion: '2.0',
          newVersion: '3.0',
          eventType: UpdateHistoryEventType.update,
          trigger: UpdateHistoryTrigger.manual,
          installedAt: DateTime.utc(2026, 2, 1),
          changeLog: 'v3 release notes',
        ),
      );

      final List<UpdateHistoryEntry> after = await migrated.getEntries();
      expect(after.length, 2);
      expect(after.first.newVersion, '3.0');
      expect(after.first.hasChangeLog, isTrue);
      expect(await migrated.getChangeLog(after.first.id!), 'v3 release notes');
    });
  });
}
