package site.yeomai.yeomai_sync

import android.content.pm.PackageManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private lateinit var mic: PhoneMic
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 4315) mic.permissionResult(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
    }
    override fun onDestroy() {
        if (::mic.isInitialized) mic.stop()
        super.onDestroy()
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (
            Build.VERSION.SDK_INT >= 37 &&
            checkSelfPermission(ACCESS_LOCAL_NETWORK) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(ACCESS_LOCAL_NETWORK), LOCAL_NETWORK_REQUEST)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        mic = PhoneMic(this, MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "yeomai/audio"))
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            FILE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            if (call.method != "shareFile") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                val path = call.argument<String>("path")
                    ?: throw IllegalArgumentException("path is required")
                val mime = call.argument<String>("mime") ?: "application/octet-stream"
                val file = File(path)
                require(file.isFile) { "file does not exist" }
                val uri = FileProvider.getUriForFile(
                    this,
                    "$packageName.provider",
                    file,
                )
                val intent = Intent(Intent.ACTION_SEND).apply {
                    type = mime
                    putExtra(Intent.EXTRA_STREAM, uri)
                    putExtra(Intent.EXTRA_TITLE, file.name)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    clipData = android.content.ClipData.newRawUri(file.name, uri)
                }
                startActivity(Intent.createChooser(intent, "分享文件"))
                result.success(true)
            } catch (error: Exception) {
                result.error("share_failed", error.message ?: "无法分享文件", null)
            }
        }
    }

    private companion object {
        const val ACCESS_LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"
        const val LOCAL_NETWORK_REQUEST = 47821
        const val FILE_CHANNEL = "site.yeomai.yeomaiSync/files"
    }
}
