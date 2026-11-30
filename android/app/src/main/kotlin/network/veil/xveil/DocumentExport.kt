package network.veil.xveil

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.system.ErrnoException
import android.system.OsConstants
import android.widget.Toast
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Keeps the export alive when a retained engine gets a new Android window. */
internal class DocumentExportPlugin : FlutterPlugin {
    lateinit var exporter: DocumentExport
        private set

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        exporter = DocumentExport(binding.applicationContext, binding.binaryMessenger)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        exporter.dispose()
    }
}

/** Streams to the selected document without exposing its URI or staging plaintext.
 * Provider I/O is serialized off the UI thread. A write is acknowledged once the
 * provider accepts the bytes, so Dart provides backpressure.
 */
internal class DocumentExport(private val context: Context, messenger: BinaryMessenger) {
    companion object {
        const val REQUEST_CODE = 0x5845
        const val MAX_CHUNK = 256 * 1024
    }
    private val resolver = context.contentResolver
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val channel = MethodChannel(messenger, "xveil/document_export")
    private var host: Activity? = null
    private var launchPicker: ((Intent, String) -> Unit)? = null
    private var pending: PickerRequest? = null
    private var current: Session? = null
    private var working = 0
    private var disposed = false

    private class PickerRequest(val result: MethodChannel.Result) {
        val id = UUID.randomUUID().toString()
    }

    private class Session(val uri: Uri, var output: OutputStream?) {
        val id = UUID.randomUUID().toString()
        val aborted = AtomicBoolean(false)
        var busy = false // main-thread admission only
        var committed = false // IO executor only
        var deleted = false // IO executor only
    }

    init { channel.setMethodCallHandler(::handle) }

    fun attachHost(owner: Activity, launch: (Intent, String) -> Unit) {
        host = owner
        launchPicker = launch
    }

    fun detachHost(owner: Activity) {
        if (host !== owner) return
        host = null
        launchPicker = null
    }

    private fun error(result: MethodChannel.Result, stage: String, partial: Boolean = false) {
        // Provider exceptions often include account-bearing URIs and paths.
        result.error(
            "document_export_$stage", "Could not save the document.",
            if (partial) "partial_may_remain" else null,
        )
    }

    private fun isAccessDenied(failure: Exception): Boolean =
        generateSequence<Throwable>(failure) { it.cause }.take(8).any {
            it is SecurityException ||
                it is ErrnoException && (it.errno == OsConstants.EACCES || it.errno == OsConstants.EPERM)
        }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) { error(result, "closed"); return }
        if (call.method == "open") {
            if (pending != null || current != null || working != 0) {
                error(result, "busy"); return
            }
            val launch = launchPicker
            val name = call.argument<Any>("name") as? String
            if (launch == null || name.isNullOrEmpty() || name.length > 200 ||
                name == "." || name == ".." ||
                name.any { it == '/' || it == '\\' || it == '\u0000' || it == '\n' || it == '\r' }) {
                error(result, "open"); return
            }
            val request = PickerRequest(result)
            pending = request
            try {
                launch(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "application/octet-stream"
                    putExtra(Intent.EXTRA_TITLE, name)
                    addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                }, request.id)
            } catch (_: SecurityException) { pending = null; error(result, "permission") }
            catch (_: Exception) { pending = null; error(result, "open") }
            return
        }
        val session = current
        if (session == null || (call.argument<Any>("id") as? String) != session.id) {
            if (call.method == "abort") result.success(null) else error(result, "closed")
            return
        }
        if (call.method == "abort") {
            session.aborted.set(true)
            current = null
            working++
            io.execute {
                val removed = discard(session)
                main.post {
                    working--
                    if (removed) result.success(null) else error(result, "abort", partial = true)
                    settleDisposed()
                }
            }
            return
        }
        if (session.busy) { error(result, "busy"); return }
        val bytes = if (call.method == "write") call.argument<Any>("bytes") as? ByteArray else null
        if (call.method == "write" && (bytes == null || bytes.size > MAX_CHUNK)) {
            error(result, "chunk"); return
        }
        if (call.method != "write" && call.method != "finish") {
            result.notImplemented(); return
        }
        session.busy = true
        working++
        io.execute {
            var succeeded = false
            var denied = false
            var removed = true
            try {
                check(!session.aborted.get())
                val out = checkNotNull(session.output)
                if (call.method == "write") out.write(bytes!!) else {
                    out.flush()
                    out.close()
                    session.output = null
                    check(!session.aborted.get())
                    session.committed = true
                }
                succeeded = true
            } catch (failure: Exception) {
                denied = isAccessDenied(failure)
                removed = discard(session)
            }
            main.post {
                working--
                session.busy = false
                if (!succeeded || call.method == "finish") {
                    if (current === session) current = null
                }
                if (succeeded) result.success(null) else error(result, if (denied) "permission" else call.method, partial = !removed)
                settleDisposed()
            }
        }
    }

    fun onPickerResult(pickerId: String, resultCode: Int, data: Intent?) {
        if (disposed) return
        val uri = data?.data
        val request = pending?.takeIf { it.id == pickerId }
        if (request == null) {
            // Android can restore a picker after the owning engine has gone.
            if (resultCode == Activity.RESULT_OK && uri?.scheme == "content") {
                discardInterruptedExport(uri)
            }
            return
        }
        val result = request.result
        // Keep pending set while opening: another picker must not enter.
        if (resultCode != Activity.RESULT_OK || uri == null) {
            pending = null; result.success(null); return
        }
        if (uri.scheme != "content") {
            pending = null; error(result, "open"); return
        }
        working++
        io.execute {
            val session = Session(uri, null)
            var succeeded = false
            var denied = false
            var removed = true
            try {
                session.output = checkNotNull(resolver.openOutputStream(uri, "w"))
                succeeded = true
            } catch (failure: Exception) {
                denied = isAccessDenied(failure)
                removed = discard(session)
            }
            main.post {
                working--
                if (disposed || pending !== request) {
                    // dispose already completed the pending reply.
                    io.execute { discard(session) }
                } else {
                    pending = null
                    if (succeeded) { current = session; result.success(mapOf("id" to session.id)) }
                    else error(result, if (denied) "permission" else "open", partial = !removed)
                }
                settleDisposed()
            }
        }
    }

    private fun discardInterruptedExport(uri: Uri) {
        working++
        io.execute {
            // A restored CREATE_DOCUMENT result identifies a new document.
            // Leave it alone if anything has written to it or size is unknown.
            val removed = try {
                val size = DocumentsContract.Document.COLUMN_SIZE
                val empty = DocumentsContract.isDocumentUri(context, uri) &&
                    resolver.query(uri, arrayOf(size), null, null, null)?.use {
                        it.moveToFirst() && !it.isNull(0) && it.getLong(0) == 0L
                    } == true
                empty && DocumentsContract.deleteDocument(resolver, uri)
            } catch (_: Exception) {
                false
            }
            main.post {
                working--
                Toast.makeText(
                    context,
                    if (removed) R.string.document_export_interrupted else R.string.document_export_interrupted_partial,
                    Toast.LENGTH_LONG,
                ).show()
                settleDisposed()
            }
        }
    }

    private fun discard(session: Session): Boolean {
        session.aborted.set(true)
        try { session.output?.close() } catch (_: Exception) { }
        session.output = null
        if (session.committed || session.deleted) return true
        return try {
            DocumentsContract.deleteDocument(resolver, session.uri).also { session.deleted = it }
        }
        catch (_: Exception) { false }
    }

    private fun settleDisposed() {
        if (disposed && working == 0) io.shutdown()
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        channel.setMethodCallHandler(null)
        host = null
        launchPicker = null
        pending?.let { error(it.result, "closed") }
        pending = null
        current?.let { session ->
            session.aborted.set(true)
            io.execute { discard(session) }
        }
        current = null
        // Opening callbacks may still enqueue their disposal on the main
        // thread. Keep the executor until those operations settle; no provider
        // work or plaintext survives in app-owned files.
        settleDisposed()
    }
}
