package dev.virtualchat.android

import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.util.Locale
import java.util.UUID

class MainActivity : ComponentActivity() {
    private val drafts by lazy { getSharedPreferences("local-drafts-v1", MODE_PRIVATE) }
    private var engine: TextToSpeech? = null
    private var utterance: String? = null
    private var ready by mutableStateOf(false)
    private var status by mutableStateOf("正在准备系统语音…")

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        engine = TextToSpeech(applicationContext) { code ->
            // Post so engine assignment is complete even for a fast binding.
            window.decorView.post {
                if (isDestroyed || isFinishing) return@post
                val tts = engine ?: return@post
                if (code != TextToSpeech.SUCCESS) { status = "系统语音不可用，可继续编辑草稿。"; return@post }
                val nativeVoice = tts.voices.orEmpty().filter {
                    !it.isNetworkConnectionRequired &&
                    TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features.orEmpty()
                }.sortedWith(compareByDescending<android.speech.tts.Voice> {
                    it.locale == Locale.getDefault()
                }.thenByDescending { it.locale.language == Locale.getDefault().language }
                 .thenByDescending { it.quality }.thenBy { it.name }).firstOrNull()
                ready = nativeVoice != null && tts.setVoice(nativeVoice) == TextToSpeech.SUCCESS
                if (ready) {
                    tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(id: String?) = dispatch(id, "正在朗读", false)
                        override fun onDone(id: String?) = dispatch(id, "朗读完成", true)
                        @Deprecated("Android TTS callback")
                        override fun onError(id: String?) = dispatch(id, "朗读失败，可重试", true)
                    })
                }
                status = if (ready) "系统本地声音已就绪" else "未找到已安装的离线声音，请在系统语音设置中添加。"
            }
        }
        setContent {
            val dark = isSystemInDarkTheme()
            MaterialTheme(colorScheme = if (dark) darkColorScheme() else lightColorScheme()) {
                Surface(Modifier.fillMaxSize()) {
                    var key by rememberSaveable { mutableStateOf("chat") }
                    val sections = listOf("chat" to "陪聊", "speech" to "朗读", "work" to "工作")
                    var text by remember(key) { mutableStateOf(DraftPolicy.bounded(drafts.getString(key, ""))) }
                    // Persist when leaving a page/activity, not on every keystroke.
                    DisposableEffect(key) {
                        val page = key
                        onDispose { drafts.edit().putString(page, text).apply() }
                    }
                    val owner = androidx.lifecycle.compose.LocalLifecycleOwner.current
                    DisposableEffect(owner, key) {
                        val page = key
                        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
                            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP) drafts.edit().putString(page, text).apply()
                        }
                        owner.lifecycle.addObserver(observer)
                        onDispose { owner.lifecycle.removeObserver(observer) }
                    }
                    Column(Modifier.fillMaxSize().safeDrawingPadding().imePadding().verticalScroll(rememberScrollState())
                        .padding(20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                        Text("VirtualChat", style = MaterialTheme.typography.headlineLarge)
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            sections.forEach { (id, label) ->
                                FilterChip(selected = key == id, onClick = { key = id }, label = { Text(label) })
                            }
                        }
                        Text(when (key) {
                            "speech" -> "文字转语音"
                            "work" -> "工作草稿"
                            else -> "陪聊草稿"
                        }, style = MaterialTheme.typography.titleLarge)
                        OutlinedTextField(value = text, onValueChange = { text = DraftPolicy.bounded(it) },
                            modifier = Modifier.fillMaxWidth(), minLines = 4, maxLines = 9,
                            label = { Text(if (key == "speech") "朗读内容" else "仅保存在本机，不会发送") })
                        if (key == "speech") {
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Button(onClick = { speak(text) }, enabled = ready && DraftPolicy.canSpeak(text)) { Text("朗读") }
                                OutlinedButton(onClick = { stopSpeech() }, enabled = ready) { Text("停止") }
                            }
                            Text(status)
                        } else {
                            Text(if (key == "chat") "此版本仅支持草稿，未连接聊天服务。" else "此版本仅支持草稿，不会操作文件或设备。")
                        }
                    }
                }
            }
        }
    }

    private fun dispatch(id: String?, message: String, done: Boolean) = runOnUiThread {
        if (!isDestroyed && id != null && id == utterance) {
            status = message
            if (done) utterance = null
        }
    }
    private fun speak(text: String) {
        val id = UUID.randomUUID().toString()
        utterance = id
        if (engine?.speak(DraftPolicy.bounded(text), TextToSpeech.QUEUE_FLUSH, null, id) != TextToSpeech.SUCCESS) {
            utterance = null; status = "朗读失败，可重试"
        }
    }
    private fun stopSpeech() {
        utterance = null; engine?.stop()
        if (ready) status = "已停止"
    }
    override fun onStop() { stopSpeech(); super.onStop() }
    override fun onDestroy() { engine?.shutdown(); engine = null; super.onDestroy() }
}
