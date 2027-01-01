package io.github.knaka94.tachyon

import android.content.ClipData
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.graphics.pdf.PdfRenderer
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.text.format.DateUtils
import android.util.Size
import android.webkit.MimeTypeMap
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors
import kotlin.math.max

/** What the big preview shows about a file. */
class Details(val picture: Bitmap?, val text: String?, val line: String, val place: String)

/**
 * Everything that touches files. Android only lends an app what the person picks, so picked things
 * are copied in before they are sent, and received things are moved out to Downloads.
 */
class Files(private val context: Context) {
    private val resolver: ContentResolver = context.contentResolver
    private val main = Handler(Looper.getMainLooper())
    private val work = Executors.newSingleThreadExecutor()
    private val looks = Executors.newFixedThreadPool(2)
    private val outbox = File(context.cacheDir, "outbox")
    val inbox = File(context.filesDir, "inbox")
    private val thumbs = HashMap<String, Bitmap?>()
    private val asked = HashSet<String>()

    init {
        // Nothing is being sent when the app has only just started.
        outbox.deleteRecursively()
        outbox.mkdirs()
        inbox.mkdirs()
    }

    // Taking things in

    private fun fresh(name: String): File {
        val plain = name.replace(Regex("[/\\x00-\\x1f]"), "_").trim().ifEmpty { "File" }.let { if (it == "." || it == "..") "_" else it }
        // Each in its own folder, so names stay as they were.
        for (n in 1..Int.MAX_VALUE) {
            val room = File(outbox, n.toString())
            if (room.mkdir()) return File(room, plain)
        }
        throw IOException("no room")
    }

    private fun describe(file: File, words: String = "", uri: Uri? = null, folder: Boolean = file.isDirectory): Item {
        val ending = file.extension.take(5).uppercase()
        val type = if (folder) "" else MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: ""
        val group = when {
            folder -> "folder"
            words.isNotEmpty() -> "text"
            type.startsWith("image/") -> "photo"
            type.startsWith("video/") -> "video"
            ending.isEmpty() -> "other"
            else -> ending
        }
        return Item(file.path, file.name, group, if (folder) "Folder" else ending.ifEmpty { "File" }, words, uri)
    }

    private fun nameOf(uri: Uri): String {
        val name = try {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
        } catch (_: Exception) { null } ?: uri.lastPathSegment?.substringAfterLast('/') ?: "File"
        if ('.' in name) return name
        val ending = resolver.getType(uri)?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
        return if (ending == null) name else "$name.$ending"
    }

    /** Only content that another app has lent us. A file path could point back into this app's own storage. */
    private fun lent(uri: Uri) = uri.scheme == ContentResolver.SCHEME_CONTENT && uri.authority?.startsWith(context.packageName) != true

    private fun copy(uri: Uri, to: File) {
        (resolver.openInputStream(uri) ?: throw IOException("nothing there")).use { from -> to.outputStream().use { from.copyTo(it, 1 shl 20) } }
        try {
            resolver.query(uri, arrayOf(Document.COLUMN_LAST_MODIFIED), null, null, null)?.use { if (it.moveToFirst() && it.getLong(0) > 0) to.setLastModified(it.getLong(0)) }
        } catch (_: Exception) { /* Some apps don't say. */ }
    }

    private fun tree(root: Uri, id: String, to: File) {
        to.mkdirs()
        val columns = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE)
        val inside = mutableListOf<Triple<String, String, String>>()
        resolver.query(DocumentsContract.buildChildDocumentsUriUsingTree(root, id), columns, null, null, null)?.use {
            while (it.moveToNext()) inside += Triple(it.getString(0), it.getString(1) ?: "File", it.getString(2) ?: "")
        }
        for ((child, name, type) in inside) {
            val at = File(to, name.replace('/', '_'))
            if (at.name == "." || at.name == "..") continue
            if (type == Document.MIME_TYPE_DIR) tree(root, child, at) else copy(DocumentsContract.buildDocumentUriUsingTree(root, child), at)
        }
    }

    private fun later(done: (List<Item>, Int) -> Unit, job: (MutableList<Item>) -> Int) = work.execute {
        val items = mutableListOf<Item>()
        val failed = try { job(items) } catch (_: Exception) { 1 }
        main.post { done(items, failed) }
    }

    private fun takeIn(uris: List<Uri>, items: MutableList<Item>): Int {
        var failed = 0
        for (uri in uris) {
            try {
                if (!lent(uri)) throw IOException("not lent")
                val file = fresh(nameOf(uri))
                copy(uri, file)
                items += describe(file)
            } catch (_: Exception) { failed++ }
        }
        return failed
    }

    /** Calls back with what came in and how many could not be read. */
    fun take(uris: List<Uri>, done: (List<Item>, Int) -> Unit) = later(done) { takeIn(uris, it) }

    fun takeFolder(root: Uri, done: (List<Item>, Int) -> Unit) = later(done) { items ->
        val id = DocumentsContract.getTreeDocumentId(root)
        val folder = fresh(nameOf(DocumentsContract.buildDocumentUriUsingTree(root, id)))
        tree(root, id, folder)
        items += describe(folder)
        0
    }

    private fun note(text: String): Item = fresh("Note.txt").let { it.writeText(text); describe(it, text.trim().take(240)) }

    fun take(clip: ClipData, done: (List<Item>, Int) -> Unit) = later(done) { items ->
        val uris = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
        if (uris.any(::lent)) takeIn(uris, items)
        else {
            val text = (0 until clip.itemCount).joinToString("\n") { clip.getItemAt(it).coerceToText(context) }
            if (text.isNotBlank()) items += note(text)
            0
        }
    }

    fun take(text: String, done: (List<Item>, Int) -> Unit) = later(done) { if (text.isNotBlank()) it += note(text); 0 }

    /** Deletes the copies of everything that is no longer waiting to be sent. */
    fun tidy(keep: List<String>) {
        val rooms = keep.mapNotNull { File(it).parentFile?.name }.toSet()
        val now = outbox.list()?.toList() ?: return
        work.execute { for (room in now) if (room !in rooms) File(outbox, room).deleteRecursively() }
        thumbs.keys.retainAll(keep.toSet())
        asked.retainAll(keep.toSet())
    }

    // Moving received things to Downloads

    private val downloads = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)

    private fun moveOut(file: File, place: String): Uri {
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"
        val about = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
            put(MediaStore.MediaColumns.MIME_TYPE, type)
            put(MediaStore.MediaColumns.RELATIVE_PATH, place)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(downloads, about) ?: throw IOException("Downloads took nothing")
        try {
            (resolver.openFileDescriptor(uri, "w") ?: throw IOException("Downloads took nothing")).use { out ->
                ParcelFileDescriptor.AutoCloseOutputStream(out).use { to ->
                    file.inputStream().use { it.copyTo(to, 1 shl 20) }
                    to.fd.sync()
                }
            }
            resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
        file.delete()
        return uri
    }

    private fun moveFolder(folder: File, place: String): Boolean {
        var fine = true
        for (file in folder.listFiles() ?: return false) {
            if (file.isDirectory) fine = moveFolder(file, "$place/${file.name}") && fine
            else try { moveOut(file, place) } catch (_: Exception) { fine = false }
        }
        if (fine) folder.delete()
        return fine
    }

    private fun moveAll(places: List<File>): Pair<List<Item>, Boolean> {
        val home = Environment.DIRECTORY_DOWNLOADS + "/Tachyon"
        val items = mutableListOf<Item>()
        var fine = true
        for (file in places) {
            try {
                if (file.isDirectory) { val item = describe(file); if (moveFolder(file, freeFolder(home, file.name))) items += item else fine = false }
                else { val item = describe(file); items += Item(item.path, item.name, item.group, item.ext, uri = moveOut(file, home)) }
            } catch (_: Exception) { fine = false }
        }
        return items to fine
    }

    /** A folder name that nothing in Downloads uses yet, so two folders never mix. */
    private fun freeFolder(home: String, name: String): String {
        for (n in 1..999) {
            val place = "$home/$name" + (if (n == 1) "" else " ($n)")
            @Suppress("DEPRECATION")
            if (!File(Environment.getExternalStorageDirectory(), place).exists()) return place
        }
        throw IOException("too many folders with that name")
    }

    fun save(places: List<String>, done: (List<Item>, Boolean) -> Unit) = work.execute {
        val (items, fine) = moveAll(places.map(::File))
        main.post { done(items, fine) }
    }

    /** Finishes moving anything that was left behind when the app was closed halfway. */
    fun sweep() = work.execute { moveAll(inbox.listFiles()?.filter { !it.name.startsWith(".") } ?: emptyList()) }

    // Looking

    private fun source(item: Item) = item.uri?.let { ImageDecoder.createSource(resolver, it) } ?: ImageDecoder.createSource(File(item.path))

    private fun opened(item: Item): ParcelFileDescriptor? =
        item.uri?.let { resolver.openFileDescriptor(it, "r") } ?: ParcelFileDescriptor.open(File(item.path), ParcelFileDescriptor.MODE_READ_ONLY)

    private fun picture(item: Item, side: Int, real: ((Size) -> Unit)? = null): Bitmap? = try {
        when {
            item.group == "photo" -> ImageDecoder.decodeBitmap(source(item)) { decoder, info, _ ->
                real?.invoke(info.size)
                val k = max(info.size.width, info.size.height).toDouble() / side
                if (k > 1) decoder.setTargetSize(max(1, (info.size.width / k).toInt()), max(1, (info.size.height / k).toInt()))
            }
            item.group == "video" -> opened(item)?.use { file ->
                MediaMetadataRetriever().use { it.setDataSource(file.fileDescriptor); it.getScaledFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, side, side) }
            }
            item.ext == "PDF" -> opened(item)?.let { file ->
                PdfRenderer(file).use { pdf ->
                    pdf.openPage(0).use { page ->
                        val k = side.toDouble() / max(page.width, page.height)
                        Bitmap.createBitmap(max(1, (page.width * k).toInt()), max(1, (page.height * k).toInt()), Bitmap.Config.ARGB_8888).also {
                            it.eraseColor(-1)
                            page.render(it, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        }
                    }
                }
            }
            else -> null
        }
    } catch (_: Throwable) { null } // A broken or enormous picture only means no picture.

    /** The small picture for a card, or null while there is none. Asking starts making it. */
    fun thumb(item: Item): Bitmap? {
        if (asked.add(item.path)) looks.execute {
            val made = picture(item, 400)
            main.post { if (item.path in asked) thumbs[item.path] = made }
        }
        return thumbs[item.path]
    }

    fun details(item: Item, done: (Details) -> Unit) = looks.execute {
        var real: Size? = null
        val picture = picture(item, 2400) { real = it }
        val line = mutableListOf(when (item.group) { "photo" -> "${item.ext} photo"; "video" -> "${item.ext} video"; "text" -> "Note"; "folder" -> "Folder"; else -> "${item.ext} file".removePrefix("File ") })
        var words: String? = null
        try {
            if (item.group == "folder") File(item.path).list()?.size?.let { line += if (it == 1) "1 item" else "$it items" }
            else {
                real?.let { line += "${it.width} × ${it.height}" }
                opened(item)?.use { file ->
                    line += Model.size(file.statSize)
                    val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(File(item.path).extension.lowercase()) ?: ""
                    if (picture == null && (type.startsWith("text/") || type == "application/json" || item.ext == "MD")) {
                        val start = ParcelFileDescriptor.AutoCloseInputStream(file).use { from -> ByteArray(20_000).let { it.copyOf(max(0, from.read(it))) } }
                        if (start.none { it == 0.toByte() }) words = String(start)
                    }
                }
                if (item.uri == null && item.group != "text") File(item.path).lastModified().takeIf { it > 0 }?.let {
                    line += DateUtils.formatDateTime(context, it, DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_YEAR or DateUtils.FORMAT_ABBREV_ALL)
                }
            }
        } catch (_: Exception) { line += "can't be read any more" }
        val made = Details(picture, words, line.joinToString("  ·  "), if (item.uri != null || item.path.startsWith(inbox.path)) "Downloads, under Tachyon" else "Ready to send")
        main.post { done(made) }
    }
}
