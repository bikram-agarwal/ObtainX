package dev.imranr.obtainium

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Shared off-main-thread handler for `dev.imranr.obtainium/storage` SAF
 * operations (#379, #446).
 *
 * Attached to both `MainActivity`'s engine and the background foreground
 * service engine so SAF deletes/lookups/copies never fall back to synchronous
 * main-thread `shared_storage` calls that can stall UI input dispatch.
 */
object SafStorageChannel {
    const val CHANNEL_NAME = "dev.imranr.obtainium/storage"

    // Shared single-thread executor across all engines in this process so slow
    // MediaProvider / DocumentsProvider IPC never blocks the Android main
    // looper and concurrent SAF writes serialize cleanly.
    private val storageExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun attach(
        context: Context,
        flutterEngine: FlutterEngine,
        openPersistedDocumentTree: ((String?, MethodChannel.Result) -> Unit)? = null,
    ): MethodChannel {
        val appContext = context.applicationContext
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME,
        )
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "openPersistedDocumentTree" -> {
                    if (openPersistedDocumentTree != null) {
                        openPersistedDocumentTree(call.argument<String>("initialUri"), result)
                    } else {
                        result.notImplemented()
                    }
                }
                "hasPersistedDocumentTreePermission" -> {
                    result.success(
                        hasPersistedDocumentTreePermission(
                            appContext,
                            call.argument<String>("uri"),
                        ),
                    )
                }
                "deleteDocument" -> {
                    val uriString = call.argument<String>("uri")
                    if (uriString.isNullOrBlank()) {
                        result.success(false)
                    } else {
                        storageExecutor.execute {
                            val deleted = try {
                                DocumentsContract.deleteDocument(
                                    appContext.contentResolver,
                                    Uri.parse(uriString),
                                )
                            } catch (_: Exception) {
                                false
                            }
                            mainHandler.post { result.success(deleted) }
                        }
                    }
                }
                "findDocument" -> {
                    val treeUri = call.argument<String>("treeUri")
                    val displayName = call.argument<String>("displayName")
                    if (treeUri.isNullOrBlank() || displayName.isNullOrEmpty()) {
                        result.success(null)
                    } else {
                        storageExecutor.execute {
                            try {
                                val found = findChildDocument(
                                    appContext,
                                    Uri.parse(treeUri),
                                    displayName,
                                )
                                mainHandler.post { result.success(found?.toString()) }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    result.error(
                                        "FIND_DOCUMENT_FAILED",
                                        e.message ?: e.javaClass.name,
                                        null,
                                    )
                                }
                            }
                        }
                    }
                }
                "copyFileToDocument" -> {
                    val path = call.argument<String>("path")
                    val treeUri = call.argument<String>("treeUri")
                    val displayName = call.argument<String>("displayName")
                    val mimeType = call.argument<String>("mimeType")
                    if (path.isNullOrBlank() || treeUri.isNullOrBlank() ||
                        displayName.isNullOrEmpty() || mimeType.isNullOrBlank()
                    ) {
                        result.success(false)
                    } else {
                        storageExecutor.execute {
                            try {
                                val copied = copyFileToDocument(
                                    appContext,
                                    File(path),
                                    Uri.parse(treeUri),
                                    displayName,
                                    mimeType,
                                )
                                mainHandler.post { result.success(copied) }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    result.error(
                                        "COPY_TO_DOCUMENT_FAILED",
                                        e.message ?: e.javaClass.name,
                                        null,
                                    )
                                }
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        return channel
    }

    /// The ID of the folder [treeUri] names: the tree's root, or, for a
    /// document URI inside the tree, that document (as DocumentFile.fromTreeUri
    /// reads it).
    private fun treeFolderDocumentId(context: Context, treeUri: Uri): String =
        if (DocumentsContract.isDocumentUri(context, treeUri)) {
            DocumentsContract.getDocumentId(treeUri)
        } else {
            DocumentsContract.getTreeDocumentId(treeUri)
        }

    /// The child named [displayName] of the folder [treeUri] names, or null.
    /// One query: DocumentFile.findFile makes one more for each child's name.
    /// Runs on [storageExecutor].
    private fun findChildDocument(
        context: Context,
        treeUri: Uri,
        displayName: String,
    ): Uri? {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            treeFolderDocumentId(context, treeUri),
        )
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
        )
        context.contentResolver.query(children, projection, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                if (cursor.getString(1) == displayName) {
                    return DocumentsContract.buildDocumentUriUsingTree(
                        treeUri,
                        cursor.getString(0),
                    )
                }
            }
        }
        return null
    }

    /// Copies [source] into the folder [treeUri] names as [displayName],
    /// replacing a document of that name. False when the provider creates no
    /// document; throws when the copy fails, after deleting what it wrote.
    /// Runs on [storageExecutor].
    private fun copyFileToDocument(
        context: Context,
        source: File,
        treeUri: Uri,
        displayName: String,
        mimeType: String,
    ): Boolean {
        val resolver = context.contentResolver
        findChildDocument(context, treeUri, displayName)?.let { existing ->
            // As before: a document that won't go leaves the new one to take
            // a numbered name.
            try {
                DocumentsContract.deleteDocument(resolver, existing)
            } catch (_: Exception) {
            }
        }
        val folder = DocumentsContract.buildDocumentUriUsingTree(
            treeUri,
            treeFolderDocumentId(context, treeUri),
        )
        val created = DocumentsContract.createDocument(
            resolver,
            folder,
            mimeType,
            displayName,
        ) ?: return false
        try {
            val output = resolver.openOutputStream(created, "w")
                ?: throw IOException("No output stream for $created")
            output.use { out -> source.inputStream().use { it.copyTo(out) } }
        } catch (e: Exception) {
            try {
                DocumentsContract.deleteDocument(resolver, created)
            } catch (_: Exception) {
            }
            throw e
        }
        return true
    }

    private fun hasPersistedDocumentTreePermission(
        context: Context,
        uriString: String?,
    ): Boolean {
        if (uriString.isNullOrBlank()) {
            return false
        }
        val uri = Uri.parse(uriString)
        return context.contentResolver.persistedUriPermissions.any { persistedPermission ->
            persistedPermission.uri == uri &&
                persistedPermission.isReadPermission &&
                persistedPermission.isWritePermission
        }
    }
}
