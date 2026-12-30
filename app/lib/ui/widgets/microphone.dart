import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../microphone/mic_io.dart';
import '../../sync/sync_controller.dart';

final _mic = Microphone.instance;
bool _open = false;
Future<void> showMicrophone(BuildContext context) async {
  if (_open) return;
  _open = true;
  FocusScope.of(context).unfocus();
  try {
    if (_mic.desktop) {
      await showDialog<void>(
        context: context,
        builder: (c) => const AlertDialog(
          contentPadding: EdgeInsets.all(18),
          content: SizedBox(width: 360, child: _Panel()),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (c) => const SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 0, 18, 18),
            child: _Panel(),
          ),
        ),
      );
    }
  } finally {
    _open = false;
  }
}

String get _status => switch (_mic.stage) {
  MicStage.idle => '未连接',
  MicStage.connecting => '连接中',
  MicStage.pending => _mic.desktop ? '请求连接' : '等待确认',
  MicStage.starting => '启动中',
  MicStage.live =>
    _mic.muted
        ? '已静音'
        : _mic.desktop
        ? '接收中'
        : '发送中',
};
String get _name => _mic.peer?.name ?? '未知设备';
Widget _line() => StreamBuilder<int>(
  stream: Stream.periodic(const Duration(seconds: 1), (i) => i),
  builder: (c, _) {
    final t = _mic.started;
    final d = t == null ? Duration.zero : DateTime.now().difference(t);
    return Text(
      _mic.route +
          (t == null
              ? ''
              : ' · ${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}'),
      style: Theme.of(c).textTheme.bodySmall,
    );
  },
);
Widget _buttons(BuildContext c) {
  final pending = _mic.desktop && _mic.stage == MicStage.pending;
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (!_mic.desktop && _mic.stage == MicStage.live)
        TextButton(
          onPressed: _mic.toggle,
          child: Text(_mic.muted ? '取消静音' : '静音'),
        ),
      TextButton(
        onPressed: () {
          _mic.decline();
          if (_open && Navigator.canPop(c)) Navigator.pop(c);
        },
        child: Text(
          pending
              ? '拒绝'
              : _mic.stage == MicStage.live
              ? '结束'
              : '取消',
          style: TextStyle(color: Theme.of(c).colorScheme.error),
        ),
      ),
      if (pending)
        FilledButton(onPressed: _mic.accept, child: const Text('接收')),
    ],
  );
}

class MicBar extends StatefulWidget {
  const MicBar({super.key});
  @override
  State<MicBar> createState() => _BarState();
}

class _BarState extends State<MicBar> {
  @override
  void initState() {
    super.initState();
    _mic.addListener(_change);
  }

  @override
  void dispose() {
    _mic.removeListener(_change);
    super.dispose();
  }

  void _change() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_mic.desktop && _mic.stage == MicStage.pending) {
        showMicrophone(context);
      }
      if (!_open && _mic.error != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_mic.error!)));
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _mic,
    builder: (c, _) {
      if (!_mic.active) return const SizedBox.shrink();
      final colors = Theme.of(c).colorScheme;
      return Container(
        margin: const EdgeInsets.symmetric(horizontal: 14),
        padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
        decoration: BoxDecoration(
          color: _mic.muted
              ? colors.surfaceContainerHighest
              : colors.primaryContainer,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () => showMicrophone(c),
                child: Row(
                  children: [
                    Icon(
                      _mic.muted ? Icons.mic_off : Icons.mic,
                      color: colors.onSurface,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$_name · $_status',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          _line(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _buttons(c),
          ],
        ),
      );
    },
  );
}

class _Panel extends ConsumerStatefulWidget {
  const _Panel();
  @override
  ConsumerState<_Panel> createState() => _PanelState();
}

class _PanelState extends ConsumerState<_Panel> {
  String? selected;
  late Future<bool?> deviceReady = _mic.outputAvailable();
  AppLifecycleListener? lifecycle;

  @override
  void dispose() {
    lifecycle?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (_mic.desktop) {
      lifecycle = AppLifecycleListener(
        onResume: () {
          if (mounted) setState(() => deviceReady = _mic.outputAvailable());
        },
      );
    }
    SharedPreferences.getInstance().then((p) {
      if (mounted && selected == null) {
        setState(() => selected = p.getString('lastMicDevice'));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final devices = ref
        .watch(syncControllerProvider.select((s) => s.onlineDevices))
        .where(
          (d) =>
              !d.current &&
              d.publicKey != null &&
              ['windows', 'macos'].contains(d.platform),
        )
        .toList();
    final target =
        devices.where((d) => d.id == selected).firstOrNull ??
        devices.firstOrNull;
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: _mic,
      builder: (c, _) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.mic_none, color: colors.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '无线麦克风',
                    style: Theme.of(c).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: _mic.active ? '收起' : '关闭',
                  onPressed: () => Navigator.pop(c),
                  icon: Icon(_mic.active ? Icons.expand_more : Icons.close),
                ),
              ],
            ),
            if (_mic.error != null)
              Text(_mic.error!, style: TextStyle(color: colors.error)),
            if (_mic.active) ...[
              const SizedBox(height: 12),
              Text(_status, textAlign: TextAlign.center),
              Text(
                _name,
                textAlign: TextAlign.center,
                style: Theme.of(c).textTheme.titleLarge,
              ),
              Center(child: _line()),
              if (_mic.stage == MicStage.live)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: ValueListenableBuilder<double>(
                    valueListenable: _mic.level,
                    builder: (c, v, _) => Semantics(
                      label: '麦克风音量',
                      value: '${(v * 100).round()}%',
                      child: SizedBox(
                        height: 52,
                        child: CustomPaint(
                          painter: _WavePainter(
                            _mic.muted ? colors.outline : colors.primary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_mic.desktop && _mic.stage == MicStage.live) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('本机试听'),
                  subtitle: _mic.previewError == null
                      ? null
                      : Text(_mic.previewError!),
                  value: _mic.preview,
                  onChanged: _mic.switching ? null : _mic.setPreview,
                ),
                Row(
                  children: [
                    const Expanded(child: Text('输出音量')),
                    Text('${_mic.volume}%'),
                    TextButton(
                      onPressed: () => _mic.setVolume(100),
                      child: const Text('重置'),
                    ),
                  ],
                ),
                Slider(
                  value: _mic.volume.toDouble(),
                  max: 200,
                  divisions: 200,
                  label: '${_mic.volume}%',
                  onChanged: (v) => _mic.setVolume(v.round()),
                ),
              ],
            ] else if (!_mic.desktop) ...[
              if (target == null) const Text('暂无在线电脑'),
              for (final d in devices)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: d == target
                            ? colors.primary
                            : colors.outlineVariant,
                      ),
                    ),
                    leading: Icon(
                      d.platform == 'macos'
                          ? Icons.laptop_mac
                          : Icons.desktop_windows,
                    ),
                    title: Text(d.name ?? '电脑'),
                    subtitle: Text(
                      d.directCapable && privateAddress(d.host!)
                          ? '优先局域网直连'
                          : _mic.relayEnabled
                          ? '服务器中继'
                          : '服务器中继未就绪',
                    ),
                    trailing: Icon(
                      d == target ? Icons.check_circle : Icons.circle_outlined,
                    ),
                    selected: d == target,
                    onTap: () => setState(() => selected = d.id),
                  ),
                ),
              if (target != null) ...[
                const SizedBox(height: 12),
                Text(
                  '确认后开麦，中继可能使用移动流量',
                  style: Theme.of(c).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () {
                    SharedPreferences.getInstance().then(
                      (p) => p.setString('lastMicDevice', target.id),
                    );
                    _mic.request(target);
                  },
                  child: const Text('请求连接'),
                ),
              ],
            ],
            if (_mic.desktop && !_mic.active)
              Text(
                _mic.listening
                    ? '等待手机连接'
                    : _mic.relayEnabled
                    ? '中继连接中'
                    : '中继未就绪',
              ),
            if (_mic.desktop && _mic.stage != MicStage.live)
              FutureBuilder<bool?>(
                future: deviceReady,
                builder: (context, snapshot) {
                  if (snapshot.data != false) return const SizedBox.shrink();
                  final mac = _mic.macOutput;
                  return TextButton(
                    onPressed: () async {
                      try {
                        if (await launchUrl(
                          Uri.parse(
                            mac
                                ? 'https://existential.audio/downloads/BlackHole2ch-0.7.1.pkg'
                                : 'https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack46.zip',
                          ),
                          mode: LaunchMode.externalApplication,
                        )) {
                          return;
                        }
                      } catch (_) {
                        // Show the same message when the platform has no browser.
                      }
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('无法打开浏览器')),
                        );
                      }
                    },
                    child: Text(
                      mac ? '点击下载安装 BlackHole 2ch' : '点击下载安装 VB-CABLE',
                    ),
                  );
                },
              ),
            if (_mic.macOutput && _mic.stage == MicStage.live)
              Center(
                child:
                    ValueListenableBuilder<({String? warning, String detail})>(
                      valueListenable: _mic.outputStatus,
                      builder: (c, status, _) => Column(
                        children: [
                          if (!_mic.muted && status.warning != null)
                            Text(
                              status.warning!,
                              style: TextStyle(color: colors.error),
                            ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '重新打开音频输出\n${status.detail}',
                                onPressed: _mic.restartOutput,
                                icon: const Icon(
                                  Icons.refresh_rounded,
                                  size: 20,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
              ),
            if (_mic.active) Center(child: _buttons(c)),
          ],
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final step = size.width / _mic.peaks.length;
    final pen = Paint()
      ..color = color
      ..strokeWidth = step * .48
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < _mic.peaks.length; i++) {
      final x = step * (i + .5);
      final h = (_mic.peaks[i] * size.height * .44).clamp(.5, size.height / 2);
      canvas.drawLine(
        Offset(x, size.height / 2 - h),
        Offset(x, size.height / 2 + h),
        pen,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter oldDelegate) => true;
}
