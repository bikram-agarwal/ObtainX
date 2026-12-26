import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:obtainium/version/version_strings.dart';
import 'package:sqflite/sqflite.dart';

const String updateHistoryTable = 'update_history';
const String updateHistoryDbName = 'update_history.db';

/// Upper bound on a single stored changelog in `update_history.db` so a huge
/// release note (e.g. a monorepo dump) cannot bloat local SQLite storage.
const int maxStoredUpdateHistoryChangeLogChars = 32 * 1024;

/// Normalizes a changelog string before persisting it to `update_history.db`:
/// trims whitespace, collapses blanks to `null`, and caps length at
/// [maxStoredUpdateHistoryChangeLogChars].
String? normalizeStoredUpdateHistoryChangeLog(String? raw) {
  final String? trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  if (trimmed.length <= maxStoredUpdateHistoryChangeLogChars) {
    return trimmed;
  }
  return '${trimmed.substring(0, maxStoredUpdateHistoryChangeLogChars)}...';
}

enum UpdateHistoryEventType {
  install,
  update,
  downgrade,
  trackOnly;

  static UpdateHistoryEventType fromName(String? raw) {
    for (final value in UpdateHistoryEventType.values) {
      if (value.name == raw) return value;
    }
    return UpdateHistoryEventType.update;
  }
}

enum UpdateHistoryTrigger {
  manual,
  background;

  static UpdateHistoryTrigger fromName(String? raw) {
    for (final value in UpdateHistoryTrigger.values) {
      if (value.name == raw) return value;
    }
    return UpdateHistoryTrigger.manual;
  }
}

/// Classifies an installation event into install, update, downgrade, or
/// track-only using OS version codes first and version-string comparison as a
/// fallback.
UpdateHistoryEventType classifyUpdateHistoryEventType({
  required bool isTrackOnly,
  required String? previousVersion,
  required String newVersion,
  int? previousVersionCode,
  int? newVersionCode,
}) {
  if (isTrackOnly) {
    return UpdateHistoryEventType.trackOnly;
  }
  final String? trimmedPrev = previousVersion?.trim();
  if (trimmedPrev == null || trimmedPrev.isEmpty) {
    return UpdateHistoryEventType.install;
  }
  if (previousVersionCode != null &&
      newVersionCode != null &&
      previousVersionCode != newVersionCode) {
    return newVersionCode < previousVersionCode
        ? UpdateHistoryEventType.downgrade
        : UpdateHistoryEventType.update;
  }
  final VersionDecision comparison = compareVersionStrings(
    trimmedPrev,
    newVersion,
  );
  if (comparison.relation == VersionRelation.newer) {
    return UpdateHistoryEventType.downgrade;
  }
  return UpdateHistoryEventType.update;
}

/// Uses Android's [PackageInfo.lastUpdateTime] when valid, falling back to
/// [fallback] (or now).
DateTime resolveInstallTimestamp(
  int? packageLastUpdateTimeMs, {
  DateTime? fallback,
}) {
  if (packageLastUpdateTimeMs != null && packageLastUpdateTimeMs > 0) {
    return DateTime.fromMillisecondsSinceEpoch(packageLastUpdateTimeMs);
  }
  return fallback ?? DateTime.now();
}

class UpdateHistoryEntry {
  final int? id;
  final String packageId;
  final String listingKey;
  final String appName;
  final String? previousVersion;
  final String newVersion;
  final int? previousVersionCode;
  final int? newVersionCode;
  final UpdateHistoryEventType eventType;
  final UpdateHistoryTrigger trigger;
  final DateTime installedAt;

  /// Stored release notes for [newVersion], populated when recording an entry.
  /// Intentionally omitted from [getEntries] list queries (which project only
  /// [hasChangeLog]) and from [toBackupJson] so list loads and auto-export
  /// backups stay small and fast (#464).
  final String? changeLog;

  /// Whether this entry has a stored changelog available via
  /// [UpdateHistoryProvider.getChangeLog].
  final bool hasChangeLog;

  UpdateHistoryEntry({
    this.id,
    required this.packageId,
    required this.listingKey,
    required this.appName,
    required this.previousVersion,
    required this.newVersion,
    this.previousVersionCode,
    this.newVersionCode,
    required this.eventType,
    required this.trigger,
    required this.installedAt,
    this.changeLog,
    bool? hasChangeLog,
  }) : hasChangeLog =
           hasChangeLog ?? (changeLog != null && changeLog.trim().isNotEmpty);

  /// Deterministic uniqueness key so concurrent confirmation paths (direct
  /// poll, third-party broadcast, lifecycle reconciliation) and backup merges
  /// never create duplicate rows for the same installation.
  String get dedupeKey {
    final int epochMs = installedAt.millisecondsSinceEpoch;
    if (eventType != UpdateHistoryEventType.trackOnly &&
        newVersionCode != null) {
      return '$packageId|$newVersionCode|$epochMs';
    }
    return '$packageId|$newVersion|${eventType.name}|$epochMs';
  }

  Map<String, Object?> toDbMap() {
    return <String, Object?>{
      if (id != null) '_id': id,
      'package_id': packageId,
      'listing_key': listingKey,
      'app_name': appName,
      'previous_version': previousVersion,
      'new_version': newVersion,
      'previous_version_code': previousVersionCode,
      'new_version_code': newVersionCode,
      'event_type': eventType.name,
      'trigger': trigger.name,
      'installed_at': installedAt.millisecondsSinceEpoch,
      'dedupe_key': dedupeKey,
      'change_log': normalizeStoredUpdateHistoryChangeLog(changeLog),
    };
  }

  factory UpdateHistoryEntry.fromDbMap(Map<String, Object?> map) {
    final Object? rawTimestamp = map['installed_at'];
    final String? storedChangeLog = map['change_log'] as String?;
    final Object? rawHasChangeLog = map['has_changelog'];
    final bool hasChangeLog = rawHasChangeLog != null
        ? (rawHasChangeLog is int
              ? rawHasChangeLog != 0
              : rawHasChangeLog == true)
        : (storedChangeLog != null && storedChangeLog.trim().isNotEmpty);
    return UpdateHistoryEntry(
      id: map['_id'] as int?,
      packageId: map['package_id']?.toString() ?? '',
      listingKey:
          map['listing_key']?.toString() ?? map['package_id']?.toString() ?? '',
      appName: map['app_name']?.toString() ?? '',
      previousVersion: map['previous_version'] as String?,
      newVersion: map['new_version']?.toString() ?? '',
      previousVersionCode: map['previous_version_code'] as int?,
      newVersionCode: map['new_version_code'] as int?,
      eventType: UpdateHistoryEventType.fromName(map['event_type']?.toString()),
      trigger: UpdateHistoryTrigger.fromName(map['trigger']?.toString()),
      installedAt: DateTime.fromMillisecondsSinceEpoch(
        rawTimestamp is int ? rawTimestamp : 0,
      ),
      changeLog: storedChangeLog,
      hasChangeLog: hasChangeLog,
    );
  }

  Map<String, dynamic> toBackupJson() {
    return <String, dynamic>{
      'packageId': packageId,
      'listingKey': listingKey,
      'appName': appName,
      if (previousVersion != null) 'previousVersion': previousVersion,
      'newVersion': newVersion,
      if (previousVersionCode != null)
        'previousVersionCode': previousVersionCode,
      if (newVersionCode != null) 'newVersionCode': newVersionCode,
      'eventType': eventType.name,
      'trigger': trigger.name,
      'installedAt': installedAt.millisecondsSinceEpoch,
    };
  }

  static UpdateHistoryEntry? fromBackupJson(Object? raw) {
    if (raw is! Map) return null;
    final String? packageId = raw['packageId'] is String
        ? (raw['packageId'] as String).trim()
        : null;
    final String? newVersion = raw['newVersion'] is String
        ? (raw['newVersion'] as String).trim()
        : null;
    final Object? rawInstalledAt = raw['installedAt'];
    final int? installedAtMs = rawInstalledAt is int
        ? rawInstalledAt
        : int.tryParse(rawInstalledAt?.toString() ?? '');
    if (packageId == null ||
        packageId.isEmpty ||
        newVersion == null ||
        newVersion.isEmpty ||
        installedAtMs == null ||
        installedAtMs <= 0) {
      return null;
    }
    final String rawListingKey = raw['listingKey'] is String
        ? (raw['listingKey'] as String).trim()
        : '';
    final String rawAppName = raw['appName'] is String
        ? (raw['appName'] as String).trim()
        : '';
    final String? prevVersion =
        raw['previousVersion'] is String &&
            (raw['previousVersion'] as String).trim().isNotEmpty
        ? (raw['previousVersion'] as String).trim()
        : null;
    return UpdateHistoryEntry(
      packageId: packageId,
      listingKey: rawListingKey.isNotEmpty ? rawListingKey : packageId,
      appName: rawAppName.isNotEmpty ? rawAppName : packageId,
      previousVersion: prevVersion,
      newVersion: newVersion,
      previousVersionCode: raw['previousVersionCode'] is int
          ? raw['previousVersionCode'] as int
          : int.tryParse(raw['previousVersionCode']?.toString() ?? ''),
      newVersionCode: raw['newVersionCode'] is int
          ? raw['newVersionCode'] as int
          : int.tryParse(raw['newVersionCode']?.toString() ?? ''),
      eventType: UpdateHistoryEventType.fromName(raw['eventType']?.toString()),
      trigger: UpdateHistoryTrigger.fromName(raw['trigger']?.toString()),
      installedAt: DateTime.fromMillisecondsSinceEpoch(installedAtMs),
    );
  }
}

/// SQLite-backed store of successful app installs, updates, downgrades, and
/// track-only marks performed through ObtainX.
///
/// Opens its own connection (`singleInstance: false`) with WAL mode and a busy
/// timeout so foreground UI and background WorkManager isolates can write
/// concurrently without closing or stalling each other.
class UpdateHistoryProvider extends ChangeNotifier {
  final String dbPath;
  final DatabaseFactory? factory;
  Future<Database>? _dbFuture;
  int _revision = 0;

  UpdateHistoryProvider({this.dbPath = updateHistoryDbName, this.factory});

  /// Increments whenever entries are added, imported, or cleared.
  int get revision => _revision;

  Future<Database> _getDb() {
    return _dbFuture ??= _openDb();
  }

  Future<Database> _openDb() async {
    final DatabaseFactory dbFactory = factory ?? databaseFactory;
    try {
      return await dbFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 2,
          singleInstance: false,
          onConfigure: (Database db) async {
            await db.rawQuery('PRAGMA journal_mode=WAL');
            await db.rawQuery('PRAGMA busy_timeout=3000');
          },
          onCreate: (Database db, int version) async {
            await db.execute('''
CREATE TABLE IF NOT EXISTS $updateHistoryTable (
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
  dedupe_key TEXT NOT NULL UNIQUE,
  change_log TEXT
)
''');
            await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_update_history_installed_at '
              'ON $updateHistoryTable (installed_at DESC)',
            );
            await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_update_history_package_id '
              'ON $updateHistoryTable (package_id)',
            );
            await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_update_history_listing_key '
              'ON $updateHistoryTable (listing_key)',
            );
          },
          onUpgrade: (Database db, int oldVersion, int newVersion) async {
            if (oldVersion < 2) {
              await db.execute(
                'ALTER TABLE $updateHistoryTable ADD COLUMN change_log TEXT',
              );
            }
          },
        ),
      );
    } catch (e) {
      _dbFuture = null;
      rethrow;
    }
  }

  Future<T> _runWithReconnect<T>(Future<T> Function(Database db) action) async {
    for (var reopened = false; ; reopened = true) {
      final Future<Database> connection = _getDb();
      final Database db = await connection;
      try {
        return await action(db);
      } on DatabaseException catch (error) {
        if (reopened || !error.isDatabaseClosedError()) rethrow;
        if (identical(_dbFuture, connection)) {
          _dbFuture = null;
        }
      }
    }
  }

  /// Records [entry] if not already present. Never throws — history recording
  /// must not fail an app installation.
  Future<bool> record(UpdateHistoryEntry entry) async {
    try {
      final int rowId = await _runWithReconnect(
        (Database db) => db.insert(
          updateHistoryTable,
          entry.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        ),
      );
      if (rowId > 0) {
        _revision++;
        notifyListeners();
        return true;
      }
      return false;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Failed to record update history entry: $e');
      }
      return false;
    }
  }

  /// Returns true when at least one history entry exists (optionally filtered
  /// to [listingKey] / [packageId]).
  Future<bool> hasEntries({String? packageId, String? listingKey}) async {
    final List<UpdateHistoryEntry> rows = await getEntries(
      packageId: packageId,
      listingKey: listingKey,
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Queries history entries ordered newest-first.
  Future<List<UpdateHistoryEntry>> getEntries({
    String? query,
    String? packageId,
    String? listingKey,
    UpdateHistoryTrigger? trigger,
    UpdateHistoryEventType? eventType,
    int? limit,
  }) async {
    final List<String> where = <String>[];
    final List<Object?> whereArgs = <Object?>[];

    if (listingKey != null && listingKey.isNotEmpty) {
      if (packageId != null && packageId.isNotEmpty) {
        where.add('(listing_key = ? OR package_id = ?)');
        whereArgs
          ..add(listingKey)
          ..add(packageId);
      } else {
        where.add('listing_key = ?');
        whereArgs.add(listingKey);
      }
    } else if (packageId != null && packageId.isNotEmpty) {
      where.add('package_id = ?');
      whereArgs.add(packageId);
    }

    if (trigger != null) {
      where.add('trigger = ?');
      whereArgs.add(trigger.name);
    }

    if (eventType != null) {
      where.add('event_type = ?');
      whereArgs.add(eventType.name);
    }

    final String trimmedQuery = query?.trim() ?? '';
    if (trimmedQuery.isNotEmpty) {
      final String escaped = trimmedQuery
          .replaceAll(r'\', r'\\')
          .replaceAll('%', r'\%')
          .replaceAll('_', r'\_');
      final String pattern = '%$escaped%';
      where.add(
        "(app_name LIKE ? ESCAPE '\\' "
        "OR package_id LIKE ? ESCAPE '\\' "
        "OR new_version LIKE ? ESCAPE '\\' "
        "OR previous_version LIKE ? ESCAPE '\\')",
      );
      whereArgs.addAll(<String>[pattern, pattern, pattern, pattern]);
    }

    try {
      final List<Map<String, Object?>> rows = await _runWithReconnect(
        (Database db) => db.query(
          updateHistoryTable,
          columns: const <String>[
            '_id',
            'package_id',
            'listing_key',
            'app_name',
            'previous_version',
            'new_version',
            'previous_version_code',
            'new_version_code',
            'event_type',
            'trigger',
            'installed_at',
            "(change_log IS NOT NULL AND change_log != '') AS has_changelog",
          ],
          where: where.isEmpty ? null : where.join(' AND '),
          whereArgs: whereArgs.isEmpty ? null : whereArgs,
          orderBy: 'installed_at DESC, _id DESC',
          limit: limit,
        ),
      );
      return rows.map(UpdateHistoryEntry.fromDbMap).toList();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Failed to read update history: $e');
      }
      return const <UpdateHistoryEntry>[];
    }
  }

  /// Lazily loads the stored changelog for history row [id], or `null` if none
  /// was recorded.
  Future<String?> getChangeLog(int id) async {
    try {
      final List<Map<String, Object?>> rows = await _runWithReconnect(
        (Database db) => db.query(
          updateHistoryTable,
          columns: const <String>['change_log'],
          where: '_id = ?',
          whereArgs: <Object?>[id],
          limit: 1,
        ),
      );
      if (rows.isEmpty) return null;
      final String? raw = rows.first['change_log'] as String?;
      return (raw == null || raw.trim().isEmpty) ? null : raw;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Failed to read update history changelog for $id: $e');
      }
      return null;
    }
  }

  /// Exports all history rows as JSON-serializable maps for ObtainX backups.
  Future<List<Map<String, dynamic>>> exportToJson() async {
    final List<UpdateHistoryEntry> entries = await getEntries();
    return entries.map((UpdateHistoryEntry e) => e.toBackupJson()).toList();
  }

  /// Merges [rawEntries] from a backup into the local history, ignoring
  /// duplicates and malformed entries. Returns the number of newly added rows.
  Future<int> importFromJson(List<dynamic> rawEntries) async {
    final List<UpdateHistoryEntry> parsed = <UpdateHistoryEntry>[];
    for (final Object? item in rawEntries) {
      final UpdateHistoryEntry? entry = UpdateHistoryEntry.fromBackupJson(item);
      if (entry != null) {
        parsed.add(entry);
      }
    }
    if (parsed.isEmpty) return 0;

    try {
      final int inserted = await _runWithReconnect((Database db) async {
        return db.transaction<int>((Transaction txn) async {
          int count = 0;
          for (final UpdateHistoryEntry entry in parsed) {
            final int rowId = await txn.insert(
              updateHistoryTable,
              entry.toDbMap(),
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
            if (rowId > 0) count++;
          }
          return count;
        });
      });
      if (inserted > 0) {
        _revision++;
        notifyListeners();
      }
      return inserted;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Failed to import update history: $e');
      }
      return 0;
    }
  }

  /// Deletes only the records the user confirmed. AUTOINCREMENT ids keep
  /// later arrivals out of the selection, even on the same calendar day.
  Future<int> deleteEntries(Set<int> ids) async {
    if (ids.isEmpty) return 0;
    final selected = ids.toList(growable: false);
    try {
      final deleted = await _runWithReconnect((db) {
        return db.transaction<int>((txn) async {
          var total = 0;
          // Stay below SQLite's bind parameter limit, in one transaction.
          const batchSize = 500;
          for (var i = 0; i < selected.length; i += batchSize) {
            final end = i + batchSize;
            final batch = selected.sublist(
              i,
              end < selected.length ? end : null,
            );
            final marks = List.filled(batch.length, '?').join(',');
            total += await txn.delete(
              updateHistoryTable,
              where: '_id IN ($marks)',
              whereArgs: batch,
            );
          }
          return total;
        });
      });
      if (deleted > 0) {
        _revision++;
        notifyListeners();
      }
      return deleted;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Failed to delete selected history: $e');
      }
      return 0;
    }
  }

  /// Clears all history rows, or only those matching [listingKey]/[packageId].
  Future<int> clear({String? packageId, String? listingKey}) async {
    final List<String> where = <String>[];
    final List<Object?> whereArgs = <Object?>[];

    if (listingKey != null && listingKey.isNotEmpty) {
      if (packageId != null && packageId.isNotEmpty) {
        where.add('(listing_key = ? OR package_id = ?)');
        whereArgs
          ..add(listingKey)
          ..add(packageId);
      } else {
        where.add('listing_key = ?');
        whereArgs.add(listingKey);
      }
    } else if (packageId != null && packageId.isNotEmpty) {
      where.add('package_id = ?');
      whereArgs.add(packageId);
    }

    try {
      final int deleted = await _runWithReconnect((Database db) async {
        final int count = await db.delete(
          updateHistoryTable,
          where: where.isEmpty ? null : where.join(' AND '),
          whereArgs: whereArgs.isEmpty ? null : whereArgs,
        );
        if (count >= 100) {
          try {
            await db.execute('VACUUM');
          } catch (_) {
            // VACUUM is best-effort.
          }
        }
        return count;
      });
      if (deleted > 0) {
        _revision++;
        notifyListeners();
      }
      return deleted;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Failed to clear update history: $e');
      }
      return 0;
    }
  }

  Future<void> close() async {
    final Future<Database>? current = _dbFuture;
    _dbFuture = null;
    if (current == null) return;
    try {
      final Database db = await current;
      await db.close();
    } catch (_) {
      // Ignore close errors during teardown.
    }
  }
}
