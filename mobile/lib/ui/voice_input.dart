import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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
    return true;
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

  Future<void> dispose() => _recorder.dispose();
}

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
  });

  final Duration elapsed;

  /// 手指已上滑到取消区。松手就不发送。
  final bool cancelling;

  /// 松手后等待识别中。此时手指已经抬起，浮层继续留着直到有结果，
  /// 否则用户会觉得「松手了但什么都没发生」。
  final bool transcribing;

  @override
  Widget build(BuildContext context) {
    final tokens = AiTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final seconds = elapsed.inSeconds;
    final label = transcribing
        ? '正在识别'
        : cancelling
            ? '松开取消'
            : '松开发送';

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
                    Icon(
                      cancelling ? Icons.close : Icons.mic,
                      size: 32,
                      color: cancelling ? scheme.error : scheme.primary,
                    ),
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
                      '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}',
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
            const SizedBox(width: 4),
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
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('重试'),
                ),
            if (onDiscard != null)
                TextButton(
                  onPressed: onDiscard,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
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
