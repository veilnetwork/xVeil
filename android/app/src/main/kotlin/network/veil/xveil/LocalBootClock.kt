package network.veil.xveil

import android.content.Context
import android.os.Build
import android.provider.Settings
import android.util.AtomicFile
import java.io.File
import java.util.UUID

/** Local-only fallback when Android restricts access to the kernel boot UUID. */
internal object LocalBootClock {
    @Synchronized
    fun marker(context: Context): String? {
        if (Build.VERSION.SDK_INT < 24) return null
        return try {
            val count = Settings.Global.getInt(
                context.contentResolver, Settings.Global.BOOT_COUNT, -1,
            )
            if (count < 0) return null
            // Never backup or export the nonce. BOOT_COUNT alone would collide
            // on a different installation, so missing storage is not evidence.
            val file = AtomicFile(File(context.noBackupFilesDir, "local_boot_clock"))
            val existing = try {
                file.openRead().use { input ->
                    val bytes = ByteArray(80)
                    val size = input.read(bytes)
                    if (size == 36 && input.read() == -1) {
                        String(bytes, 0, size, Charsets.US_ASCII)
                    } else null
                }
            } catch (_: Exception) { null }
            val nonce = if (existing != null && UUID.fromString(existing).toString() == existing) {
                existing
            } else {
                val created = UUID.randomUUID().toString()
                val output = file.startWrite()
                try {
                    output.write(created.toByteArray(Charsets.US_ASCII))
                    file.finishWrite(output)
                } catch (error: Exception) {
                    file.failWrite(output)
                    return null
                }
                created
            }
            "$nonce:$count"
        } catch (_: Exception) {
            null
        }
    }
}
