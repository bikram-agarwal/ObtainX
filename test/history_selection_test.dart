import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory dir;
  late UpdateHistoryProvider db;

  setUp(() async {
    sqfliteFfiInit();
    dir = await Directory.systemTemp.createTemp('selected-history-');
    db = UpdateHistoryProvider(
      dbPath: '${dir.path}/history.db',
      factory: databaseFactoryFfi,
    );
  });

  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  UpdateHistoryEntry entry(DateTime day, {String package = 'a'}) =>
      UpdateHistoryEntry(
        packageId: 'org.example.$package',
        listingKey: package,
        appName: 'App $package',
        previousVersion: '1',
        newVersion: '2',
        eventType: UpdateHistoryEventType.update,
        trigger: UpdateHistoryTrigger.manual,
        installedAt: day,
      );

  test(
    'delete only confirmed ids, preserving other dates, apps and new arrivals',
    () async {
      final date = DateTime(2026, 12, 24);
      await db.record(entry(date));
      await db.record(entry(date, package: 'b'));
      await db.record(entry(DateTime(2026, 12, 25)));
      final matches = await db.getEntries(query: 'App a');
      final ids = {
        for (final row in matches)
          if (row.installedAt == date) row.id!,
      };
      expect(ids, hasLength(1));
      await db.record(entry(DateTime(2026, 12, 24, 20)));
      final before = db.revision;
      expect(await db.deleteEntries({}), 0);
      expect(db.revision, before);
      expect(await db.deleteEntries(ids), 1);
      expect(await db.deleteEntries(ids), 0);
      expect(db.revision, before + 1);
      await db.close();
      final remaining = await db.getEntries();
      expect(remaining, hasLength(3));
      expect(
        remaining.where((row) => row.packageId == 'org.example.b'),
        hasLength(1),
      );
      expect(remaining.any((row) => ids.contains(row.id)), isFalse);
      expect(await db.clear(), 3);
      expect(await db.getEntries(), isEmpty);
    },
  );

  test('a large selection commits once and keeps unselected rows', () async {
    final base = DateTime(2026, 3, 6);
    await db.importFromJson([
      for (var i = 0; i < 1002; i++)
        entry(base.add(Duration(seconds: i))).toBackupJson(),
    ]);
    final rows = await db.getEntries();
    final ids = rows.skip(1).map((row) => row.id!).toSet();
    var notifications = 0;
    db.addListener(() => notifications++);
    expect(await db.deleteEntries(ids), 1001);
    expect(notifications, 1);
    expect((await db.getEntries()).single.id, rows.first.id);
  });
}
