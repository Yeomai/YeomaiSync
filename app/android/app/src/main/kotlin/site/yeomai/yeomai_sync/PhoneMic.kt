package site.yeomai.yeomai_sync

import android.Manifest
import android.app.*
import android.content.Intent
import android.content.pm.PackageManager
import android.media.*
import android.os.Build
import io.flutter.plugin.common.MethodChannel

class MicService : Service() {
    override fun onBind(intent: Intent?) = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel("mic", "无线麦克风", NotificationManager.IMPORTANCE_LOW))
            Notification.Builder(this, "mic")
        } else Notification.Builder(this)
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        startForeground(4315, builder.setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("无线麦克风正在使用").setContentText("点按返回 YeomaiSync 管理连接")
            .setContentIntent(open).setOngoing(true).build())
        return START_NOT_STICKY
    }
}

class PhoneMic(private val activity: Activity, private val channel: MethodChannel) {
    private var pending: MethodChannel.Result? = null
    @Volatile private var recorder: AudioRecord? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "permission" -> {
                    if (pending != null) result.error("busy", null, null)
                    else {
                        pending = result
                        if (allowed()) permissionResult(true)
                        else activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 4315)
                    }
                }
                "start" -> try {
                    start()
                    result.success(null)
                } catch (e: Exception) {
                    stop()
                    result.error("capture", e.message, null)
                }
                "stop" -> { stop(); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    fun permissionResult(ok: Boolean) {
        if (ok) pending?.success(null) else pending?.error("denied", null, null)
        pending = null
    }

    private fun allowed() = activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    @android.annotation.SuppressLint("MissingPermission")
    private fun start() {
        check(allowed() && recorder == null)
        val service = Intent(activity, MicService::class.java)
        if (Build.VERSION.SDK_INT >= 26) activity.startForegroundService(service)
        else activity.startService(service)
        val input = AudioFormat.CHANNEL_IN_MONO
        val format = AudioFormat.ENCODING_PCM_16BIT
        val audio = AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, 16000, input, format,
            maxOf(3200, AudioRecord.getMinBufferSize(16000, input, format)))
        recorder = audio
        audio.startRecording()
        check(audio.recordingState == AudioRecord.RECORDSTATE_RECORDING)
        Thread {
            while (recorder === audio) {
                val bytes = ByteArray(640)
                val count = audio.read(bytes, 0, bytes.size)
                activity.runOnUiThread {
                    if (recorder === audio) {
                        if (count > 0) channel.invokeMethod("pcm", bytes.copyOf(count))
                        else channel.invokeMethod("failure", null)
                    }
                }
                if (count <= 0) break
            }
        }.start()
    }

    fun stop() {
        val audio = recorder
        recorder = null
        runCatching { audio?.stop() }
        audio?.release()
        activity.stopService(Intent(activity, MicService::class.java))
    }
}
