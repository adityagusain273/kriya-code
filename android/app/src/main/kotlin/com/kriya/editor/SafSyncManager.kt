package com.kriya.editor

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.webkit.MimeTypeMap
import java.io.File
import java.util.concurrent.Executors

class SafSyncManager(private val context: Context) {
    private val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun linkFolder(localPath: String, treeUri: Uri) {
        val canonical = canonicalPath(localPath) ?: return
        prefs.edit().putString(canonical, treeUri.toString()).apply()
    }

    fun unlinkFolder(localPath: String) {
        val canonical = canonicalPath(localPath) ?: return
        prefs.edit().remove(canonical).apply()
    }

    fun isLinkedFolder(localPath: String): Boolean = findLink(localPath) != null

    fun runAsync(task: () -> Boolean, onDone: (Boolean) -> Unit) {
        executor.execute {
            val ok = try {
                task()
            } catch (_: Exception) {
                false
            }
            mainHandler.post { onDone(ok) }
        }
    }

    fun syncCreateDirectory(localPath: String): Boolean {
        val link = findLink(localPath) ?: return false
        if (link.relativePath.isEmpty()) return false
        val segments = splitSegments(link.relativePath)
        return ensureDir(link.treeUri, segments) != null
    }

    fun syncWriteFile(localPath: String): Boolean {
        val link = findLink(localPath) ?: return false
        if (link.relativePath.isEmpty()) return false
        val localFile = File(localPath)
        if (!localFile.isFile) return false
        val segments = splitSegments(link.relativePath)
        if (segments.isEmpty()) return false
        val parentSegments = segments.dropLast(1)
        val fileName = segments.last()
        val parentDocUri = ensureDir(link.treeUri, parentSegments) ?: return false
        val parentDocId = DocumentsContract.getDocumentId(parentDocUri)
        val existing = findChild(link.treeUri, parentDocId, fileName)
        val docUri = if (existing != null && existing.second != DocumentsContract.Document.MIME_TYPE_DIR) {
            DocumentsContract.buildDocumentUriUsingTree(link.treeUri, existing.first)
        } else {
            val mime = mimeTypeFor(fileName)
            DocumentsContract.createDocument(context.contentResolver, parentDocUri, mime, fileName)
                ?: return false
        }
        val out = try {
            context.contentResolver.openOutputStream(docUri, "wt")
        } catch (_: Exception) {
            context.contentResolver.openOutputStream(docUri, "w")
        } ?: return false
        out.use { sink ->
            localFile.inputStream().use { source ->
                source.copyTo(sink)
            }
        }
        return true
    }

    fun syncRename(oldPath: String, newPath: String, newName: String): Boolean {
        val link = findLink(oldPath) ?: return false
        if (link.relativePath.isEmpty()) return false
        val found = findDoc(link.treeUri, link.relativePath)
        if (found != null) {
            val renamed = DocumentsContract.renameDocument(context.contentResolver, found.first, newName)
            if (renamed != null) return true
        }
        return syncEntity(File(newPath))
    }

    fun syncMove(fromPath: String, toDirPath: String, newPath: String): Boolean {
        val fromLink = findLink(fromPath)
        val toLink = findLink(toDirPath)
        if (fromLink == null && toLink == null) return false
        if (fromLink != null && toLink != null && fromLink.treeUri == toLink.treeUri) {
            val found = findDoc(fromLink.treeUri, fromLink.relativePath)
            val newParentUri = ensureDir(toLink.treeUri, splitSegments(toLink.relativePath))
            if (found != null && found.second != null && newParentUri != null &&
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.N
            ) {
                try {
                    val moved = DocumentsContract.moveDocument(
                        context.contentResolver,
                        found.first,
                        found.second!!,
                        newParentUri
                    )
                    if (moved != null) return true
                } catch (_: Exception) {
                }
            }
            val synced = syncEntity(File(newPath))
            if (synced && found != null) {
                try {
                    DocumentsContract.deleteDocument(context.contentResolver, found.first)
                } catch (_: Exception) {
                }
            }
            return synced
        }
        var ok = false
        if (fromLink != null) {
            ok = syncDelete(fromPath) || ok
        }
        if (toLink != null) {
            ok = syncEntity(File(newPath)) || ok
        }
        return ok
    }

    fun syncDelete(localPath: String): Boolean {
        val link = findLink(localPath) ?: return false
        if (link.relativePath.isEmpty()) {
            unlinkFolder(link.rootPath)
            return true
        }
        val found = findDoc(link.treeUri, link.relativePath) ?: return false
        return DocumentsContract.deleteDocument(context.contentResolver, found.first)
    }

    private fun syncEntity(entity: File): Boolean {
        if (entity.isDirectory) {
            var ok = syncCreateDirectory(entity.absolutePath)
            entity.listFiles()?.forEach { child ->
                if (!syncEntity(child)) ok = false
            }
            return ok
        }
        if (entity.isFile) {
            return syncWriteFile(entity.absolutePath)
        }
        return false
    }

    private data class LinkMatch(
        val rootPath: String,
        val treeUri: Uri,
        val relativePath: String,
    )

    private fun findLink(localPath: String): LinkMatch? {
        val target = canonicalPath(localPath) ?: return null
        val all = prefs.all
        var bestRoot: String? = null
        var bestUri: String? = null
        for ((root, rawUri) in all) {
            if (rawUri !is String) continue
            if (target == root || target.startsWith(root + File.separator)) {
                if (bestRoot == null || root.length > bestRoot.length) {
                    bestRoot = root
                    bestUri = rawUri
                }
            }
        }
        if (bestRoot == null || bestUri == null) return null
        val relative = if (target == bestRoot) "" else target.substring(bestRoot.length + 1)
        return LinkMatch(bestRoot, Uri.parse(bestUri), relative)
    }

    private fun ensureDir(treeUri: Uri, segments: List<String>): Uri? {
        var currentDocId = DocumentsContract.getTreeDocumentId(treeUri)
        var currentDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, currentDocId)
        for (segment in segments) {
            val existing = findChild(treeUri, currentDocId, segment)
            if (existing != null && existing.second == DocumentsContract.Document.MIME_TYPE_DIR) {
                currentDocId = existing.first
                currentDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, currentDocId)
            } else {
                val created = DocumentsContract.createDocument(
                    context.contentResolver,
                    currentDocUri,
                    DocumentsContract.Document.MIME_TYPE_DIR,
                    segment
                ) ?: return null
                currentDocId = DocumentsContract.getDocumentId(created)
                currentDocUri = created
            }
        }
        return currentDocUri
    }

    private fun findDoc(treeUri: Uri, relativePath: String): Pair<Uri, Uri?>? {
        val segments = splitSegments(relativePath)
        if (segments.isEmpty()) {
            val rootId = DocumentsContract.getTreeDocumentId(treeUri)
            return Pair(DocumentsContract.buildDocumentUriUsingTree(treeUri, rootId), null)
        }
        var currentDocId = DocumentsContract.getTreeDocumentId(treeUri)
        var parentUri: Uri? = null
        for (segment in segments) {
            parentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, currentDocId)
            val child = findChild(treeUri, currentDocId, segment) ?: return null
            currentDocId = child.first
        }
        return Pair(DocumentsContract.buildDocumentUriUsingTree(treeUri, currentDocId), parentUri)
    }

    private fun findChild(treeUri: Uri, parentDocId: String, name: String): Pair<String, String>? {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        context.contentResolver.query(
            childrenUri,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
            ),
            null,
            null,
            null
        )?.use { cursor ->
            val idIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
            if (idIdx < 0 || nameIdx < 0 || mimeIdx < 0) return null
            while (cursor.moveToNext()) {
                val childName = cursor.getString(nameIdx) ?: continue
                if (childName == name) {
                    val childId = cursor.getString(idIdx) ?: continue
                    val mime = cursor.getString(mimeIdx) ?: "application/octet-stream"
                    return Pair(childId, mime)
                }
            }
        }
        return null
    }

    private fun mimeTypeFor(fileName: String): String {
        val ext = fileName.substringAfterLast('.', "").lowercase()
        if (ext.isEmpty()) return "application/octet-stream"
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
            ?: "application/octet-stream"
    }

    private fun splitSegments(relativePath: String): List<String> =
        relativePath.split(File.separatorChar, '/').filter { it.isNotEmpty() && it != "." }

    private fun canonicalPath(path: String): String? = try {
        File(path).canonicalPath
    } catch (_: Exception) {
        null
    }

    companion object {
        private const val PREFS_NAME = "bcode_saf_links"
    }
}
