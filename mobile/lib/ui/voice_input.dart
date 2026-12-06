import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../src/asr_client.dart';
import 'ai_theme.dart';

/// 「按住说话」的录音会话：管录音机、计时、上滑取消判定。
///
/// 三个页面（聊天、人物、心得）共用这一份，差异只在拿到音频之后做什么，
/// 所以这里**只负责录出一段字节**，不发请求、不碰界面。
class VoiceRecorder {
  final _recorder = AudioRecorder();

  String? _path;
  DateTime? _startedAt;
  bool _active = false;
  StreamSubscription<Amplitude>? _amplitude;

  /// 实时音量，0～1。浮层用它在按住期间画出「音波」：
  /// 录音本身没有任何画面变化，只有秒数往上跳，用户无法确认麦克风到底有没有收到声音。
  ///
  /// 用 `ValueNotifier` 而不是回调：它每 120ms 变一次，走 setState 会把整页重建。
  final ValueNotifier<double> level = ValueNotifier<double>(0);

  bool get isRecording => _active;

  /// 申请权限并开始录音。返回 false 表示没权限，调用方自己提示。
  Future<bool> start() async {
    if (_active) return true;
    if (!await _recorder.hasPermission()) return false;
    final dir = await getTemporaryDirectory();
    _path = '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
    await _recorder.start(
      // 与心得页现有录音参数保持一致：服务端按这组参数实测过码率分布。
      const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, numChannels: 1),
      path: _path!,
    );
    _startedAt = DateTime.now();
    _active = true;
    _watchAmplitude();
    return true;
  }

  /// 订阅音量。平台不支持振幅时流为空，[level] 保持 0，浮层退回呼吸动效。
  void _watchAmplitude() {
    _amplitude?.cancel();
    try {
      _amplitude = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 120))
          .listen((amplitude) => level.value = normalizeVoiceLevel(amplitude.current));
    } catch (_) {
      // 个别平台没有这个能力：不影响录音，只是少了波形。
    }
  }

  void _stopAmplitude() {
    unawaited(_amplitude?.cancel());
    _amplitude = null;
    level.value = 0;
  }

  /// 录音时长。界面用它显示「0:03」，也用它在松手时判断误触。
  Duration get elapsed =>
      _startedAt == null ? Duration.zero : DateTime.now().difference(_startedAt!);

  /// 停止并读出字节。
  ///
  /// 返回 null 表示没录到文件（录音机异常或用户立刻松手）。
  /// **调用方负责在 UI 侧判断时长是否够**：这里不替它决定，
  /// 因为「太短」在不同页面的处理不同（聊天页直接丢弃，心得页要提示）。
  Future<Uint8List?> stop() async {
    if (!_active) return null;
    _active = false;
    _stopAmplitude();
    final path = _path;
    _path = null;
    _startedAt = null;
    final recorded = await _recorder.stop();
    final target = recorded ?? path;
    if (target == null || target.isEmpty) return null;
    try {
      return await File(target).readAsBytes();
    } catch (_) {
      return null;
    } finally {
      // 临时文件使命已尽：字节已经在内存里，落盘副本只会堆在 tmp 里。
      try {
        await File(target).delete();
      } catch (_) {}
    }
  }

  /// 取消：丢弃已录内容，不发请求。
  Future<void> cancel() async {
    _active = false;
    _stopAmplitude();
    _startedAt = null;
    final path = _path;
    _path = null;
    try {
      await _recorder.stop();
    } catch (_) {}
    if (path != null) {
      try {
        await File(path).delete();
      } catch (_) {}
    }
  }

  Future<void> dispose() async {
    _stopAmplitude();
    level.dispose();
    await _recorder.dispose();
  }
}

/// 「长按某个区域开始说话」的指针判定。
///
/// 为什么不直接用 `GestureDetector(onLongPressStart: ...)` 包住输入框：
/// `TextField` / `EditableText` 内部自带 `TextSelectionGestureDetector`，
/// 它的长按识别器和外层同时进入手势竞技场，而子节点先注册、先胜出，
/// 结果就是外层回调**永远不触发**（输入框为空时表现为长按毫无反应）。
///
/// `Listener` 走的是 hit-test 通道，不进竞技场，路径上的父节点一定能收到
/// 指针事件，所以这里自己掐 [holdDelay] 判定长按，并且：
/// - 判定前手指位移超过 [kVoiceDragTolerance] 就当作滚动/选词，不抢；
/// - 判定成功后立刻通知调用方收起键盘（否则会一边录音一边弹着键盘）。
class VoiceHoldDetector extends StatefulWidget {
  const VoiceHoldDetector({
    super.key,
    required this.enabled,
    required this.child,
    required this.onHoldStart,
    required this.onHoldMove,
    required this.onHoldEnd,
    required this.onHoldCancel,
    this.onTap,
    this.holdDelay = kVoiceMinHold,
  });

  /// 是否允许长按说话。输入框里有字时传 false，把长按还给选词菜单。
  final bool enabled;

  /// 被包裹的区域（通常是输入框）。
  final Widget child;

  /// 长按判定通过，开始说话。参数是按下的全局位置。
  final ValueChanged<Offset> onHoldStart;

  /// 按住期间手指移动。参数是当前全局位置。
  final ValueChanged<Offset> onHoldMove;

  /// 手指抬起。
  final VoidCallback onHoldEnd;

  /// 指针被系统取消，或判定前就滑开了。
  final VoidCallback onHoldCancel;

  /// 没到长按就抬起：这是一次轻点。
  ///
  /// 有了它，「轻点输入 / 长按说话」就只需要一处指针处理：轻点交给调用方
  /// 去唤键盘（或唤起键盘所在的阶段），长按走录音。用 `GestureDetector` 的
  /// `onTap` 做不到这件事——它在长按之后抬手也会触发 tap，等于录完音又
  /// 弹一次键盘。
  final VoidCallback? onTap;

  final Duration holdDelay;

  @override
  State<VoiceHoldDetector> createState() => _VoiceHoldDetectorState();
}

class _VoiceHoldDetectorState extends State<VoiceHoldDetector> {
  Timer? _timer;
  Offset? _origin;

  /// 长按已经判定通过，这次按下进入说话流程。
  var _holding = false;

  /// 这次按下是否还够格算「轻点」：落到被包裹的输入框上、且没滑开。
  var _tappable = false;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _down(PointerDownEvent event) {
    if (!widget.enabled) return;
    _origin = event.position;
    _holding = false;
    // 只有落在真正的输入框上才把这次抬手当作「点一下输入」。落在提示层之类
    // 盖上来的一层上时，那一层自己有 onTap，这里不掺和。
    _tappable = _hitsChild(event.position);
    _timer?.cancel();
    _timer = Timer(widget.holdDelay, () {
      final origin = _origin;
      if (origin == null || !mounted) return;
      _holding = true;
      _tappable = false;
      widget.onHoldStart(origin);
    });
  }

  /// 指针落点是否在被包裹的子树里。
  bool _hitsChild(Offset globalPosition) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    final local = box.globalToLocal(globalPosition);
    return (Offset.zero & box.size).contains(local);
  }

  void _move(PointerMoveEvent event) {
    final origin = _origin;
    if (origin == null) return;
    if (!_holding) {
      // 还没到长按时长就滑开了：用户是在滚列表或在文本里选词，不是要说话。
      if ((event.position - origin).distance > kVoiceDragTolerance) {
        _timer?.cancel();
        _origin = null;
        _tappable = false;
      }
      return;
    }
    widget.onHoldMove(event.position);
  }

  void _up(PointerUpEvent event) {
    _timer?.cancel();
    final wasHolding = _holding;
    final wasTappable = _tappable;
    _origin = null;
    _holding = false;
    _tappable = false;
    if (wasHolding) {
      widget.onHoldEnd();
    } else if (wasTappable) {
      widget.onTap?.call();
    }
  }

  void _cancel(PointerCancelEvent event) {
    _timer?.cancel();
    final wasHolding = _holding;
    _origin = null;
    _holding = false;
    _tappable = false;
    if (wasHolding) widget.onHoldCancel();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _up,
      onPointerCancel: _cancel,
      child: widget.child,
    );
  }
}

/// 判定长按前允许的手指抖动。超过它说明不是「按住不动」。
const double kVoiceDragTolerance = 12;

/// 录音时的全屏浮层。
///
/// 必须有这一层：用户按住屏幕后看不见自己的输入框，不知道松手会发生什么。
/// 显示录音时长、当前是否处于「松手取消」状态，是最低限度的反馈。
class VoiceHoldOverlay extends StatelessWidget {
  const VoiceHoldOverlay({
    super.key,
    required this.elapsed,
    required this.cancelling,
    required this.transcribing,
    this.level,
  });

  final Duration elapsed;

  /// 手指已上滑到取消区。松手就不发送。
  final bool cancelling;

  /// 松手后等待识别中。此时手指已经抬起，浮层继续留着直到有结果，
  /// 否则用户会觉得「松手了但什么都没发生」。
  final bool transcribing;

  /// 实时音量（0～1）。为 null 时退回纯呼吸动效。
  final ValueListenable<double>? level;

  @override
  Widget build(BuildContext context) {
    final tokens = AiTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final label = transcribing
        ? '正在识别'
        : cancelling
            ? '松开取消'
            : '松开发送';
    final tint = cancelling ? scheme.error : scheme.primary;

    return Positioned.fill(
      child: IgnorePointer(
        child: ColoredBox(
          color: Colors.black.withValues(alpha: 0.45),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: AiSpace.s3, vertical: AiSpace.s2),
              constraints: const BoxConstraints(minWidth: 168),
              decoration: BoxDecoration(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(AiRadius.card),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (transcribing)
                    const TypingDots()
                  else
                    VoiceWave(color: tint, level: level),
                  const SizedBox(height: AiSpace.s1),
                  Text(
                    label,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: cancelling ? scheme.error : scheme.onSurface,
                        ),
                  ),
                  if (!transcribing) ...[
                    const SizedBox(height: 2),
                    Text(
                      formatVoiceDuration(elapsed),
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: tokens.muted),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 按住说话时的「音波」。
///
/// 录音期间界面原本只有一个往上跳的秒数：用户不知道麦克风有没有收到声音、
/// 是不是太小声，只能录完看识别结果。这里给五根竖条，高度 = 音量 + 呼吸曲线：
/// 没声音时也在轻微起伏（说明「还活着」），一说话立刻抬起来。
///
/// 不需要真频谱。用固定相位错开各条，读起来就是「波形」，
/// 而它只依赖一个 0～1 的标量，任何平台都能画。
class VoiceWave extends StatefulWidget {
  const VoiceWave({super.key, required this.color, this.level});

  final Color color;
  final ValueListenable<double>? level;

  @override
  State<VoiceWave> createState() => _VoiceWaveState();
}

class _VoiceWaveState extends State<VoiceWave> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 32,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final value = widget.level?.value ?? 0.0;
          return Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              for (var i = 0; i < 5; i += 1) ...[
                if (i > 0) const SizedBox(width: AiSpace.half),
                _bar(i, value),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _bar(int index, double level) {
    // 每条相位错开，形成从左到右的流动；没声音时保留 0.12 的底噪，
    // 一说话就整体抬高——「有反应」这件事比精确音量更重要。
    final phase = (_controller.value + index * 0.17) % 1.0;
    final breath = 0.5 + 0.5 * math.sin(phase * 2 * math.pi);
    final weight = 0.35 + 0.65 * math.sin((index + 1) / 6 * math.pi);
    final height = 6 + (32 - 6) * (0.12 * breath + level * weight).clamp(0.0, 1.0);
    return Container(
      width: 3,
      height: height,
      decoration: BoxDecoration(
        color: widget.color.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(AiRadius.hairline),
      ),
    );
  }
}

/// 三点循环动效。
///
/// 用它而不是 `CircularProgressIndicator`：识别是「有明确终点的短等待」，
/// 转圈会让人以为卡住了；三点跳动的节奏更像「正在听/正在写」。
class TypingDots extends StatefulWidget {
  const TypingDots({super.key, this.color, this.size = 6});

  final Color? color;
  final double size;

  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1050),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? Theme.of(context).colorScheme.primary;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i += 1) ...[
              if (i > 0) SizedBox(width: widget.size * 0.75),
              _dot(i, color),
            ],
          ],
        );
      },
    );
  }

  Widget _dot(int index, Color color) {
    // 每个点错开 1/3 周期，形成从左到右的波浪。
    final phase = (_controller.value - index * 0.22) % 1.0;
    // 前 40% 抬起来，后 60% 落回去，避免三个点同时在最高点。
    final lift = phase < 0.4 ? (phase / 0.4) : (1 - (phase - 0.4) / 0.6);
    final t = Curves.easeOut.transform(lift.clamp(0.0, 1.0));
    return Opacity(
      opacity: 0.35 + 0.65 * t,
      child: Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
    );
  }
}

/// 一条「正在识别」的占位消息体。聊天页气泡、人物页输入框内都用它。
class TranscribingPlaceholder extends StatelessWidget {
  const TranscribingPlaceholder({super.key, this.label = '正在识别'});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = AiTokens.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens.muted),
        ),
        const SizedBox(width: AiSpace.s1),
        const TypingDots(size: 5),
      ],
    );
  }
}

/// 识别失败的一条。带「重试」时说明服务端还留着音频。
class TranscribeFailure extends StatelessWidget {
  const TranscribeFailure({
    super.key,
    required this.message,
    this.onRetry,
    this.onDiscard,
  });

  final String message;
  final VoidCallback? onRetry;
  final VoidCallback? onDiscard;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = AiTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 14, color: scheme.error),
            const SizedBox(width: AiSpace.half),
            Flexible(
              child: Text(
                message,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.error),
              ),
            ),
          ],
        ),
        if (onRetry != null || onDiscard != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (onRetry != null)
                TextButton(
                  onPressed: onRetry,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: AiSpace.s1),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('重试'),
                ),
            if (onDiscard != null)
                TextButton(
                  onPressed: onDiscard,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: AiSpace.s1),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: tokens.muted,
                  ),
                  child: const Text('放弃'),
                ),
            ],
          ),
      ],
    );
  }
}

/// 上滑多少算「取消」。用屏高的比例而不是固定像素：
/// 小屏上 80pt 已经是很明显的动作，大屏上则太容易误触。
const double kVoiceCancelFraction = 0.12;

/// 手指相对起点的位移是否已经构成取消。
bool shouldCancelVoice(double dy, double screenHeight) =>
    dy < -screenHeight * kVoiceCancelFraction;

/// 按住多久算「误触」。低于此值不录音，免得点一下就冒出一句识别。
const Duration kVoiceMinHold = Duration(milliseconds: 300);

/// 录音时长的下限。太短说明用户只是点了一下，或松手太快。
bool isVoiceTooShort(Duration elapsed) => elapsed < kVoiceMinHold;

/// 把识别结果接到已有文字后面。
///
/// 与 `person_page.speechFieldValue` 同一套规则，但那个函数是给系统识别
/// 的「增量结果」用的；这里拿到的是最终文本，需要自己补空格语义：
/// 中文直接相连，英文单词之间留一个空格。
String appendTranscript(String base, String recognized) {
  final text = recognized.trim();
  if (text.isEmpty) return base;
  if (base.isEmpty) return text;
  final needsSpace = _isAsciiWordEnd(base) && _isAsciiWordStart(text);
  return needsSpace ? '$base $text' : '$base$text';
}

bool _isAsciiWordEnd(String text) {
  if (text.isEmpty) return false;
  final code = text.codeUnitAt(text.length - 1);
  return (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}

bool _isAsciiWordStart(String text) {
  if (text.isEmpty) return false;
  final code = text.codeUnitAt(0);
  return (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}

/// 一次完整的上传 + 识别。三个页面共用，差异只在失败后怎么呈现。
///
/// 不在这里弹提示：调用方知道该把失败画在气泡里、输入框里还是正文里。
Future<AsrOutcome> transcribeVoice({
  required AsrClient client,
  required String baseUrl,
  required String token,
  required Uint8List bytes,
}) {
  return client.transcribe(
    baseUrl,
    token: token,
    bytes: bytes,
    filename: 'voice.m4a',
    mime: 'audio/mp4',
  );
}

/// 录音计时用的格式化文本，`0:03` 这种。
String formatVoiceDuration(Duration elapsed) {
  final seconds = elapsed.inSeconds;
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

/// dBFS 音量 → 0～1 的绘制值。
///
/// `record` 给的是分贝（说话约 -30 ～ -10，静音 -60 以下），直接当高度用
/// 只会剩下一条几乎为零的线。这里按 -55 ～ -8 的实用区间压缩：
/// 抬到「能看出在说话」，压到「不顶满整个浮层」。
double normalizeVoiceLevel(double dbfs) {
  if (!dbfs.isFinite) return 0;
  const floor = -55.0;
  const ceiling = -8.0;
  final ratio = (dbfs - floor) / (ceiling - floor);
  return ratio.clamp(0.0, 1.0);
}
