import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:shared_storage/shared_storage.dart' as saf;

/// A file as the export folder lists it: its URI ends in the document ID.
saf.DocumentFile _listed(String documentId, {String? name}) =>
    saf.DocumentFile.fromMap({
      'uri':
          'content://com.android.externalstorage.documents/tree/'
          'primary%3ABackups/document/${Uri.encodeComponent(documentId)}',
      'name': name,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an earlier auto-export is matched by its name (D21a)', () {
    expect(
      isReplacedAutoExport(
        _listed('primary:Backups/obtainx.json', name: 'obtainx.json'),
        'obtainx',
      ),
      isTrue,
    );
    // Without a display name: the last part of the document ID.
    expect(
      isReplacedAutoExport(_listed('primary:Backups/obtainx.json'), 'obtainx'),
      isTrue,
    );
    expect(
      isReplacedAutoExport(
        _listed(
          'primary:Backups/obtainx-export-2026-10-04T10-00-00-auto.json',
          name: 'obtainx-export-2026-10-04T10-00-00-auto.json',
        ),
        null,
      ),
      isTrue,
    );
    expect(
      isReplacedAutoExport(
        _listed('primary:Backups/obtainx.json', name: 'obtainx.json'),
        null,
      ),
      isFalse,
    );
    expect(
      isReplacedAutoExport(
        _listed('primary:Backups/notes.json', name: 'notes.json'),
        'obtainx',
      ),
      isFalse,
    );
  });

  group('NativeFeatures.deleteDocument (#446)', () {
    const MethodChannel storageChannel = MethodChannel(
      'dev.imranr.obtainium/storage',
    );
    const MethodChannel sharedStorageChannel = MethodChannel(
      'io.alexrintt.plugins/sharedstorage/documentfile',
    );

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(storageChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(sharedStorageChannel, null);
    });

    test('returns false without falling back to main-thread shared_storage delete when channel is missing', () async {
      bool sharedStorageCalled = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(sharedStorageChannel, (call) async {
            sharedStorageCalled = true;
            return true;
          });

      final bool deleted = await NativeFeatures.deleteDocument(
        Uri.parse('content://example/tree/primary%3ABackups/document/old'),
      );

      expect(deleted, isFalse);
      expect(sharedStorageCalled, isFalse);
    });

    test('falls back to shared_storage delete when channel is missing and allowPluginFallback is true (#465)', () async {
      bool sharedStorageCalled = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(sharedStorageChannel, (call) async {
            if (call.method == 'delete') {
              sharedStorageCalled = true;
              return true;
            }
            return null;
          });

      final bool deleted = await NativeFeatures.deleteDocument(
        Uri.parse('content://example/tree/primary%3ABackups/document/old'),
        allowPluginFallback: true,
      );

      expect(deleted, isTrue);
      expect(sharedStorageCalled, isTrue);
    });

    test('uses off-main-thread storage channel when attached', () async {
      String? deletedUri;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(storageChannel, (call) async {
            if (call.method == 'deleteDocument') {
              deletedUri = (call.arguments as Map)['uri'] as String?;
              return true;
            }
            return null;
          });

      final Uri target = Uri.parse(
        'content://example/tree/primary%3ABackups/document/old',
      );
      final bool deleted = await NativeFeatures.deleteDocument(target);

      expect(deleted, isTrue);
      expect(deletedUri, target.toString());
    });
  });

  test(
    'tryRunWithAutoExportLock serializes concurrent auto-exports (#446)',
    () async {
      final Directory tempDir = Directory.systemTemp.createTempSync(
        'auto_export_lock_test_',
      );
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final Completer<void> entered = Completer<void>();
      final Completer<void> release = Completer<void>();
      int secondRuns = 0;

      final Future<bool> first = tryRunWithAutoExportLock(
        lockDirectory: tempDir,
        action: () async {
          entered.complete();
          await release.future;
        },
      );
      await entered.future;

      final bool secondRan = await tryRunWithAutoExportLock(
        lockDirectory: tempDir,
        action: () async {
          secondRuns++;
        },
      );
      expect(secondRan, isFalse);
      expect(secondRuns, 0);

      release.complete();
      expect(await first, isTrue);

      final bool thirdRan = await tryRunWithAutoExportLock(
        lockDirectory: tempDir,
        action: () async {
          secondRuns++;
        },
      );
      expect(thirdRan, isTrue);
      expect(secondRuns, 1);
    },
  );
}
