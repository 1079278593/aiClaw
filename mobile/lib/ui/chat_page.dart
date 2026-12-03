import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:image_picker/image_picker.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import '../src/chat_models.dart';
import '../src/session_machine.dart';
import 'ai_theme.dart';
import 'experts_sheet.dart';
import 'voice_input.dart';
import 'widgets/ai_states.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.controller,
    required this.sessionId,
    this.embedded = false,
    this.onHistory,
    this.consult,
    this.onOrganizeSent,
    this.title,
    this.extraActions,
    this.leading,
    this.showAppBar = true,
  });
  final AppController controller;
  final String sessionId;
  final bool embedded;
  final VoidCallback? onHistory;
  final PersonConsult? consult;
  final VoidCallback? onOrganizeSent;

  /// 覆盖标题（心得对话用「心得对话」）。
  final String? title;

  /// 追加到 AppBar actions 末尾的按钮。
  ///
  /// 页面级用法（比如心得对话）需要额外入口，但不该在这里重新拼一遍
  /// 图片 / 模型 / 更多那套按钮：那会变成两份要同时维护的布局。
  final List<Widget>? extraActions;

  /// 覆盖返回按钮。用于「关闭时要把会话位退回去」这类收尾逻辑。
  final Widget? leading;

  /// 嵌在人物页里时不要自己的 AppBar：那会出现「阿宁」下面再顶一条「新对话」。
  final bool showAppBar;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  Timer? _suggestTimer;
  List<FileHit> _files = [];
  List<CommandHit> _commands = [];

  /// 按住说话的录音会话。只在输入框为空时启用。
  final _voice = VoiceRecorder();

  /// 正在按住（或松手后等识别）。
  var _voiceHolding = false;
  var _voiceCancelling = false;

  /// 松手后等待识别返回。
  var _voiceTranscribing = false;

  /// 录音起点的全局纵坐标，用来判断上滑取消。
  double _voiceStartY = 0;

  /// 录音时长的实时显示。按住期间每 200ms 刷新一次浮层上的秒数。
  var _voiceElapsed = Duration.zero;
  Timer? _voiceTicker;

  /// 这次按住是否已经真正开始录音（长按判定通过）。
  var _voiceArmed = false;

  /// 消息区里最后一次按下的位置。用来区分「点一下」和「拖动滚动」：
  /// 抬起时离这里太远就当成滚动，不收键盘。
  Offset? _pressOrigin;

  /// 这一轮指针有没有移动成「拖动」。
  ///
  /// 平台默认的 `onTapOutside` 在 iOS / macOS 上是**按下就收键盘**，
  /// 所以一按下去想滑着看历史，键盘先没了。这里不看那个回调，自己按
  /// 指针位移判：按下到抬起几乎没动才算「点」，否则一律当滚动，不动焦点。
  var _pointerMoved = false;

  @override
  void initState() {
    super.initState();
    widget.controller.ensureDraft();
    widget.controller.addListener(_stickToEnd);
    _input.addListener(_scheduleSuggest);
    // 打开会话就该看到最新一条，而不是从第一条往下滑。
    _jumpToEndAfterLayout();
  }

  @override
  void didUpdateWidget(covariant ChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 同一个页面换了会话（人物页在四个页签间复用它）：旧会话的滚动位置
    // 会留在新的 ListView 上，必须重新标记为「首次进入」，让它直接到底。
    if (oldWidget.sessionId != widget.sessionId) {
      _jumpedToEnd = false;
      _scroll.jumpTo(0);
      _jumpToEndAfterLayout();
    }
  }

  @override
  void dispose() {
    _suggestTimer?.cancel();
    _voiceTicker?.cancel();
    widget.controller.removeListener(_stickToEnd);
    _input.dispose();
    _scroll.dispose();
    unawaited(_voice.dispose());
    super.dispose();
  }

  // ── 按住说话 ───────────────────────────────────────────────
  //
  // 轻点打字、长按说话，同一个输入框两种手势（微信「按住说话」的做法）。
  // 只在输入框为空时接管长按：里面有字时用户是在编辑，长按应该出选词菜单。

  bool get _voiceAllowed =>
      _input.text.isEmpty &&
      widget.controller.machine.current?.isStreaming != true;

  void _onVoiceDown(Offset origin) {
    if (!_voiceAllowed) return;
    // 按下时输入框已经拿到焦点，键盘会跟着弹出来：录音期间要收掉，
    // 否则浮层下面顶着一块键盘，屏幕也被压缩了。
    FocusManager.instance.primaryFocus?.unfocus();
    _voiceStartY = origin.dy;
    _voiceArmed = true;
    _voiceCancelling = false;
    // 浮层立刻出现：用户要马上知道「按住了，可以说话」。
    // 这时还没真的开始录音，等过了长按阈值再 start。
    setState(() => _voiceHolding = true);
    _voiceTicker?.cancel();
    _voiceTicker = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!mounted || !_voiceHolding) return;
      setState(() => _voiceElapsed = _voice.elapsed);
    });
    unawaited(_startVoiceCapture());
  }

  Future<void> _startVoiceCapture() async {
    // 先等一下，避免用户只是"点一下"就启动录音机（会触发权限弹窗和提示音）。
    await Future<void>.delayed(kVoiceMinHold);
    if (!mounted || !_voiceArmed || !_voiceHolding) return;
    final started = await _voice.start();
    if (!mounted) return;
    if (!started) {
      // 没权限：撤掉浮层并说明原因，不要静默失败。
      _resetVoiceState();
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('需要麦克风权限')));
    }
  }

  void _onVoiceMove(Offset position) {
    if (!_voiceHolding) return;
    final cancelling = shouldCancelVoice(
      position.dy - _voiceStartY,
      MediaQuery.sizeOf(context).height,
    );
    if (cancelling != _voiceCancelling) {
      setState(() => _voiceCancelling = cancelling);
    }
  }

  Future<void> _onVoiceUp() async {
    if (!_voiceHolding) return;
    // 没真开始录音：多半是点了一下，直接收掉浮层。
    if (!_voice.isRecording) {
      _resetVoiceState();
      return;
    }
    final elapsed = _voice.elapsed;
    final cancelling = _voiceCancelling;
    if (cancelling || isVoiceTooShort(elapsed)) {
      await _voice.cancel();
      if (mounted) _resetVoiceState();
      return;
    }
    setState(() {
      _voiceHolding = false;
      _voiceTranscribing = true;
    });
    final bytes = await _voice.stop();
    _voiceTicker?.cancel();
    if (!mounted) return;
    if (bytes == null) {
      _resetVoiceState();
      return;
    }
    final sessionId = widget.controller.machine.currentSessionId;
    _resetVoiceState();
    if (sessionId == null || sessionId.isEmpty) return;
    final started = widget.controller.beginVoiceMessage(
      sessionId: sessionId,
      bytes: bytes,
      person: widget.consult,
    );
    // 占位气泡没建起来（多半是连接断了）：必须给一句话，
    // 否则用户说完话什么都没有，会以为录音被吞了。
    if (started == null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(widget.controller.socket.isOpen ? '语音消息未能创建，请重试' : '未连接服务器，语音未发送')),
      );
    }
  }

  /// 用户中途松手前滑出了组件（`onDragCancel`）。
  Future<void> _onVoiceCancel() async {
    if (!_voiceHolding) return;
    await _voice.cancel();
    if (mounted) _resetVoiceState();
  }

  void _resetVoiceState() {
    _voiceTicker?.cancel();
    _voiceArmed = false;
    if (!mounted) return;
    setState(() {
      _voiceHolding = false;
      _voiceTranscribing = false;
      _voiceCancelling = false;
      _voiceElapsed = Duration.zero;
    });
  }

  /// 是否已经做过「首次进入直接到底」。
  ///
  /// 打开会话时用户要看的是**最新一条**，但消息列表是 `ListView.builder`：
  /// 首帧只量出屏幕内的高度，`maxScrollExtent` 还没算准，所以不能只在
  /// 第一帧跳一次，得在接下来的几帧里持续贴底，直到列表高度稳定。
  var _jumpedToEnd = false;

  /// 贴底还在等待中的帧数。给异步加载回来的历史留出布局时间。
  var _stickFrames = 0;

  /// 首次进入：无条件贴底（此时离底部很远也必须跳，不是「用户在读历史」）。
  void _jumpToEndAfterLayout() {
    _stickFrames = 8;
    WidgetsBinding.instance.addPostFrameCallback(_stickFrame);
  }

  void _stickFrame(Duration _) {
    if (!mounted || !_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.maxScrollExtent > 0) {
      _scroll.jumpTo(position.maxScrollExtent);
      _jumpedToEnd = true;
    }
    if (_stickFrames > 0) {
      _stickFrames--;
      WidgetsBinding.instance.addPostFrameCallback(_stickFrame);
    }
  }

  void _stickToEnd() {
    // 还没贴过底：这一份历史是刚加载完的，直接到底，别管当前离底部多远。
    if (!_jumpedToEnd) {
      _jumpToEndAfterLayout();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      // 已经跳到底部的常规情况：只有用户本来就在底部附近，才继续跟随新消息。
      // 用户主动往上翻看历史时（离底部 > 160）不再抢滚动位置。
      if (position.maxScrollExtent - position.pixels > 160) return;
      _scroll.jumpTo(position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final machine = widget.controller.machine;
        final runtime = machine.runtimeOf(widget.sessionId);
        final streaming = runtime.isStreaming;
        final draftImages = widget.controller.draftImages;
        final actions = _actions();
        return Scaffold(
          appBar: widget.showAppBar
              ? AppBar(
                  toolbarHeight: 48,
                  automaticallyImplyLeading: !widget.embedded,
                  leading: widget.leading,
                  title: Text(
                    widget.title ??
                        (runtime.title?.isNotEmpty == true
                            ? runtime.title!
                            : '对话'),
                  ),
                  actions: actions,
                )
              : null,
          body: Stack(
            children: [
              Column(
                children: [
                  // 断线时给一条顶部细线就够：整条 indeterminate 进度条横在页面顶上
                  // 会被读成「正在加载」，而它其实是一个可以持续很久的状态。
                  if (!widget.controller.socketConnected)
                    const LinearProgressIndicator(minHeight: 2),
                  if (machine.connectionError != null)
                    _Banner(
                      text: machine.connectionError!,
                      onClose: widget.controller.dismissConnectionError,
                    ),
                  if (runtime.errorMessage != null)
                    _Banner(
                      text: runtime.errorMessage!,
                      onClose: () =>
                          widget.controller.dismissError(widget.sessionId),
                    ),
                  Expanded(
                    // 点消息区任何地方都收键盘：自己的气泡、对方的气泡、空白。
                    //
                    // 自己做而不是靠 `TextField.onTapOutside`：
                    // 1. 那个回调在测试 / 部分平台上的触发时机不一致（iOS 是按下就收，
                    //    Android 是 tap 后收），光靠它没法既「点就收」又「滚不收」。
                    // 2. 气泡里的内容是可选中文本时，它会在手势竞技场里吃掉 tap，
                    //    父级的 `onTap` 根本收不到。
                    //
                    // `Listener` 不进竞技场，路径上每个点都收得到；再用指针位移
                    // 区分「点」与「拖」：位移很小才算点，滑动看历史不动焦点。
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: (event) {
                        _pressOrigin = event.position;
                        _pointerMoved = false;
                      },
                      onPointerMove: (event) {
                        final origin = _pressOrigin;
                        if (origin == null) return;
                        if ((event.position - origin).distance > 10) {
                          _pointerMoved = true;
                        }
                      },
                      onPointerUp: (_) {
                        _pressOrigin = null;
                        if (_pointerMoved) return;
                        FocusScope.of(context).unfocus();
                        _clearSuggest();
                      },
                      onPointerCancel: (_) {
                        _pressOrigin = null;
                        _pointerMoved = false;
                      },
                      child: runtime.messages.isEmpty
                          ? const AiEmptyState(
                              icon: Icons.forum_outlined,
                              title: '开始对话',
                              detail: '输入问题，@ 选文件，/ 选命令。',
                            )
                          : ListView.builder(
                              controller: _scroll,
                              padding: const EdgeInsets.fromLTRB(
                                AiSpace.s2,
                                AiSpace.s2,
                                AiSpace.s2,
                                AiSpace.s1,
                              ),
                              itemCount: runtime.messages.length,
                              itemBuilder: (context, index) => _MessageTile(
                                controller: widget.controller,
                                message: runtime.messages[index],
                                onRestart: () =>
                                    _truncate(runtime.messages[index]),
                              ),
                            ),
                    ),
                  ),
                  if (_files.isNotEmpty || _commands.isNotEmpty)
                    SizedBox(
                      height: 180,
                      child: Material(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerLow,
                        child: ListView(
                          children: [
                            for (final file in _files)
                              ListTile(
                                title: Text(file.label),
                                subtitle: Text(file.path),
                                onTap: () => _insertAtCursor('@', file.path),
                              ),
                            for (final command in _commands)
                              ListTile(
                                title: Text(command.name),
                                onTap: () => _insertAtCursor('/', command.name),
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (machine.permissionVisible &&
                      machine.currentSessionId == widget.sessionId)
                    _PermissionBar(controller: widget.controller),
                  SafeArea(
                    child: Padding(
                      // 左右留 12 而不是 16：这一行在 320 宽屏上已经把 5 个 44 宽
                      // 按钮 + 「整理」排满，再收 4 就会溢出。
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, AiSpace.s1),
                      child: Column(
                        children: [
                          if (widget.controller.attachDocument &&
                              widget.controller.selectedPreviewText != null)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: InputChip(
                                label: Text(
                                  widget.controller.selectedPreviewText!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onDeleted:
                                    widget.controller.clearSelectedPreview,
                              ),
                            ),
                          if (draftImages.isNotEmpty)
                            SizedBox(
                              height: 72,
                              child: ListView(
                                scrollDirection: Axis.horizontal,
                                children: [
                                  for (final image in draftImages)
                                    Padding(
                                      padding: const EdgeInsets.only(right: 8),
                                      child: Stack(
                                        children: [
                                          Image.memory(
                                            _bytesOf(image.url),
                                            width: 64,
                                            height: 64,
                                            fit: BoxFit.cover,
                                          ),
                                          Positioned(
                                            right: 0,
                                            top: 0,
                                            child: IconButton(
                                              onPressed: () => widget.controller
                                                  .removeDraftImage(image),
                                              icon: const Icon(
                                                Icons.close,
                                                size: 16,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          // 输入框上面只留一行：左边是「这一轮带了谁的档案」这个**事实**，
                          // 右边是「整理」这个**动作**。
                          //
                          // 原来的写法是「图标 + 一句完整句子 + 一个大 TextButton」，
                          // 而那句话永远是同一句（档案总是自动带上），等于每次都在
                          // 重复同一句没有变化的说明，还占掉一行高度。
                          // 事实用一个小徽章说清就够；动作收成一个紧凑按钮。
                          _composerToolBar(streaming, runtime),
                          Row(
                            children: [
                              Expanded(
                                // 必须显式吃掉平台默认的 `onTapOutside`：
                                // iOS / macOS 的默认实现是「按下就收键盘」，会在
                                // 消息区的 Listener 判定之前把焦点拿掉，滑动看历史
                                // 也会被它收掉。收键盘统一由消息区那个 Listener 负责。
                                //
                                // 长按空输入框 = 按住说话。输入框里有字时把长按还给
                                // 输入框自己（选词/全选），不抢手势。
                                child: VoiceHoldDetector(
                                  enabled: _voiceAllowed,
                                  onHoldStart: _onVoiceDown,
                                  onHoldMove: _onVoiceMove,
                                  onHoldEnd: _onVoiceUp,
                                  onHoldCancel: _onVoiceCancel,
                                  child: TextField(
                                    controller: _input,
                                    minLines: 1,
                                    maxLines: 5,
                                    onTapOutside: (_) {},
                                    // 空输入框没有可选的文字，长按却仍会让
                                    // `EditableText` 弹放大镜 / 选择手柄，压在我们
                                    // 那层录音浮层上面。禁用选择不动输入能力。
                                    enableInteractiveSelection: !_voiceAllowed,
                                    decoration: InputDecoration(
                                      hintText: _input.text.isEmpty
                                          ? '输入消息，@ 选文件，长按说话'
                                          : '输入消息，@ 选文件，/ 选命令',
                                    ),
                                  ),
                                ),
                              ),
                              // 模型 / 领域 / 附图 / 压缩 / 附带文档这几个入口已经
                              // 上移到「整理」那一行，这里不再重复一个「⋯」菜单。
                              IconButton(
                                onPressed: () {
                                  if (streaming) {
                                    widget.controller.machine.cancelCurrent();
                                    return;
                                  }
                                  final text = _input.text;
                                  if (widget.controller.sendChat(
                                    text,
                                    person: widget.consult,
                                  )) {
                                    _input.clear();
                                    _clearSuggest();
                                  }
                                },
                                icon: Icon(streaming ? Icons.stop : Icons.send),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              if (_voiceHolding || _voiceTranscribing)
                VoiceHoldOverlay(
                  elapsed: _voiceElapsed,
                  cancelling: _voiceCancelling,
                  transcribing: _voiceTranscribing,
                ),
            ],
          ),
        );
      },
    );
  }

  /// 输入框上方那一行：左边最多一个「整理」，右边固定是五个入口。
  ///
  /// 聊天页、人物-对话、心得对话共用这一份，AppBar 不再重复放模型 / 领域 /
  /// 图片 / 压缩 / 附带文档——那会让同一排按钮在页面顶部和输入框上方各出现
  /// 一次，宽窄两种布局还得各维护一遍。
  /// 具体位置：模型、领域、附图、压缩、附带文档从右往左排，和人物-对话页一致。
  Widget _composerToolBar(bool streaming, SessionRuntime runtime) {
    final consult = widget.consult;
    final canOrganize = !streaming && consult != null && consult.canOrganize;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          // 整理只在人物-对话里存在：那时左边留出这个低频动作，
          // 普通聊天与心得对话左边就是空的，五个图标仍然贴右。
          //
          // 这一行在 320 宽屏上只剩不到 60pt 给它（右边 5 个 44 宽按钮已经
          // 占去大半），所以内边距收到 4、图标 14：再松一点就会把整行撑爆。
          if (consult != null)
            TextButton.icon(
              onPressed: canOrganize
                  ? () {
                      widget.onOrganizeSent?.call();
                      widget.controller.sendChat(
                        '',
                        person: consult,
                        organize: true,
                      );
                    }
                  : null,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.auto_awesome, size: 14),
              label: const Text('整理'),
            ),
          const Spacer(),
          _barIcon(
            icon: Icons.tune,
            tooltip: '模型',
            onPressed: () => _pickModel(context),
          ),
          const SizedBox(width: _barIconGap),
          _barIcon(
            icon: Icons.bookmarks_outlined,
            tooltip: runtime.experts?.isNotEmpty == true
                ? '领域：${runtime.experts!.join('、')}'
                : '领域',
            badge: runtime.experts?.length ?? 0,
            onPressed: () => showExpertsSheet(
              context,
              controller: widget.controller,
              sessionId: widget.sessionId,
            ),
          ),
          const SizedBox(width: _barIconGap),
          _barIcon(
            icon: Icons.photo_library_outlined,
            tooltip: '从相册添加图片',
            onPressed: _pickImage,
          ),
          const SizedBox(width: _barIconGap),
          _barIcon(icon: Icons.compress, tooltip: '压缩', onPressed: _compact),
          const SizedBox(width: _barIconGap),
          // 这是个开关，不是按钮：用图标亮/暗表达状态，比塞进菜单里
          // 「开 / 关附带当前文档」那种要展开才知道当前值的写法更直接。
          _barIcon(
            icon: widget.controller.attachDocument
                ? Icons.attach_file
                : Icons.attach_file_outlined,
            tooltip: widget.controller.attachDocument ? '已附带当前文档' : '附带当前文档',
            active: widget.controller.attachDocument,
            onPressed: () => widget.controller.setAttachDocument(
              !widget.controller.attachDocument,
            ),
          ),
        ],
      ),
    );
  }

  /// 工具行上的小图标按钮。
  ///
  /// 尺寸刻意给到 50×36 而不是贴着图标的 32：五个按钮挤在右侧时，
  /// 32 宽的触摸区彼此只隔几像素，图标看起来连成一片，手指也容易点错。
  /// 50 宽 + 行内 10 的间隔，是「图标之间有明确空隙、又不占掉半个屏幕」的位置。
  Widget _barIcon({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    int badge = 0,
    bool active = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    Widget child = Icon(icon, size: 20, color: active ? scheme.primary : null);
    if (badge > 0) {
      child = Badge(label: Text('$badge'), child: child);
    }
    return SizedBox(
      width: _barIconWidth,
      height: _barIconHeight,
      child: IconButton(
        onPressed: onPressed,
        icon: child,
        tooltip: tooltip,
        // 不让 IconButton 自己加内边距/最小触摸区：尺寸由外面那个
        // SizedBox 定，否则默认 48 触摸区会把这个盒子撑破。
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }

  /// 工具行按钮的尺寸与间距，测试和布局共用这一份，避免两边写两套数字。
  static const double _barIconWidth = 44;
  static const double _barIconHeight = 36;
  static const double _barIconGap = 3;

  /// AppBar 右侧只放页面级入口：历史会话 + 调用方追加的按钮。
  ///
  /// 模型 / 领域 / 附图 / 压缩 / 附带文档已经统一放到输入框上方那一行
  /// （[_composerToolBar]），三种聊天页面共用一份，不再在导航栏重复。
  List<Widget> _actions() {
    return [
      if (widget.onHistory != null)
        IconButton(
          onPressed: widget.onHistory,
          icon: const Icon(Icons.history),
          tooltip: '历史会话',
        ),
      ...?widget.extraActions,
    ];
  }

  void _clearSuggest() {
    if (_files.isEmpty && _commands.isEmpty) return;
    setState(() {
      _files = [];
      _commands = [];
    });
  }

  void _scheduleSuggest() {
    _suggestTimer?.cancel();
    final text = _input.text;
    final file = RegExp(r'(?:^|\s)@([^\s@]*)$').firstMatch(text);
    final command = RegExp(r'(?:^|\s)/([^\s/]*)$').firstMatch(text);
    if (file == null && command == null) {
      _clearSuggest();
      return;
    }
    _suggestTimer = Timer(const Duration(milliseconds: 200), () async {
      try {
        if (file != null) {
          final hits = await widget.controller.searchFiles(file.group(1) ?? '');
          if (!mounted) return;
          setState(() {
            _files = hits;
            _commands = [];
          });
        } else {
          final hits = await widget.controller.searchCommands(
            command?.group(1) ?? '',
          );
          if (!mounted) return;
          setState(() {
            _commands = hits;
            _files = [];
          });
        }
      } catch (_) {
        if (mounted) _clearSuggest();
      }
    });
  }

  void _insertAtCursor(String mark, String replacement) {
    final text = _input.text;
    final index = text.lastIndexOf(mark);
    if (index < 0) return;
    _input.value = TextEditingValue(
      text: text.replaceRange(index, text.length, replacement),
      selection: TextSelection.collapsed(offset: index + replacement.length),
    );
    _clearSuggest();
  }

  Future<void> _pickImage() async {
    final file = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    final mime = file.mimeType ?? 'image/jpeg';
    widget.controller.addDraftImage(
      ChatImage(url: 'data:$mime;base64,${base64Encode(bytes)}'),
    );
  }

  Future<void> _compact() async {
    final rounds = TextEditingController(text: '4');
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('压缩'),
        content: TextField(
          controller: rounds,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: '保留最近轮数'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, rounds.text.trim()),
            child: const Text('压缩'),
          ),
        ],
      ),
    );
    rounds.dispose();
    final keep = int.tryParse(value ?? '');
    if (keep == null || keep < 0 || !mounted) return;
    try {
      await widget.controller.compactSession(widget.sessionId, keep);
    } on ApiException catch (error) {
      if (!mounted || error.unauthorized) return;
      widget.controller.showSessionError(widget.sessionId, error.message);
    }
  }

  Future<void> _truncate(DisplayMessage message) async {
    if (message.role != 'user' ||
        message.id.startsWith('local-') ||
        message.id.isEmpty) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('从此重开'),
        content: const Text('这条消息之后的内容会被删掉。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('重开'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.controller.truncateSession(widget.sessionId, message.id);
    } on ApiException catch (error) {
      if (!mounted || error.unauthorized) return;
      widget.controller.showSessionError(widget.sessionId, error.message);
    }
  }

  Future<void> _pickModel(BuildContext context) async {
    final config = widget.controller.config;
    if (config == null) return;
    widget.controller.ensureDraft();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        return ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            return _ModelSheet(controller: widget.controller, config: config);
          },
        );
      },
    );
  }
}

/// 模型 + 思考档位的选择面板。
///
/// 原来的做法是上下三段堆叠（提供商 / 模型 / 思考档位），三个列表混在一起、
/// 各自还带自己的分隔线：选「glm-5.3」之前得先在一长条里找到它属于哪一家，
/// 选完之后「low / high / max」又出现在最下面，看不出它是跟着模型走的。
///
/// 现在改用左右分栏，和前一个「资料 → 结论」的层级一致：
///
///     ┌──────────────────────────────┐
///     │ 提供商         │ 模型         │  ← 左：这一层是「谁家的」
///     │  deepseek  ✓  │  ds-v4-flash │
///     │  dashscope    │  ds-v4-pro ✓ │
///     │  zai          │              │
///     │               ├──────────────┤  ← 右下半：档位是模型的属性，
///     │               │ 思考 low/high│    贴着模型列表放，才读得出从属
///     └──────────────────────────────┘
///
/// 手机上左栏定宽 96，够放「deepseek / dashscope」这类名字；右栏占剩余宽度。
/// 两侧都限制高度、各自滚动，模型多的时候不会把脑袋顶到屏幕外。
class _ModelSheet extends StatelessWidget {
  const _ModelSheet({required this.controller, required this.config});

  final AppController controller;
  final ServerConfig config;

  static const double _maxHeightFactor = 0.72;
  static const double _providerWidth = 96;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final provider = controller.draftProvider;
    final model = config.findModel(provider, controller.draftModel);
    final models = config.modelsFor(provider);
    final thinking = model?.thinking ?? const <ThinkingChoice>[];
    final screen = MediaQuery.sizeOf(context).height;
    // 弹层高度按内容估算，而不是「量内容高度」。
    //
    // 原来用 IntrinsicHeight 包两列 ListView，Flutter 在算内在高度时会
    // 直接抛 `RenderShrinkWrappingViewport does not support returning
    // intrinsic dimensions`——列表是懒加载的，本来就量不出总高。
    // 这里按行高（44 / 胶囊 32）估一遍：两三个模型时弹层是紧凑的一小块，
    // 模型很多时才长到屏高的 0.72，中间那段仍然不会留一大片空白。
    const double rowHeight = 44;
    final modelRows = models.isEmpty ? 1 : models.length;
    final modelArea = (modelRows * rowHeight).clamp(rowHeight, 5 * rowHeight);
    // 胶囊一行放不下会折行；宁可多估一行留点余量，也不要算少了被裁掉。
    final chipRows = thinking.length <= 3 ? 1 : 2;
    final thinkingArea = thinking.isEmpty
        ? 0.0
        : AiSpace.s1 +
              1 +
              AiSpace.s1 +
              20 +
              chipRows * 32 +
              (chipRows - 1) * AiSpace.s1;
    final contentHeight =
        40 + 20 + modelArea + thinkingArea + AiSpace.s1 + AiSpace.s2;
    final sheetHeight = contentHeight.clamp(280.0, screen * _maxHeightFactor);

    return SafeArea(
      top: false,
      child: SizedBox(
        height: sheetHeight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AiSpace.s2,
            AiSpace.s1,
            AiSpace.s2,
            AiSpace.s2,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶栏只放标题和「完成」：选完直接关掉，不用再去点弹层外面。
              // 选中结果在下面已经用勾和浅底标出来了，这里不再重复写一遍
              // 「当前：xxx / xxx / high」，那是一行会随点击不断变长的噪音。
              SizedBox(
                height: 40,
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: AiSpace.s1),
                      child: Text('模型', style: theme.textTheme.titleSmall),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      child: const Text('完成'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: _providerWidth,
                      child: _ProviderColumn(
                        providers: config.availableProviders,
                        selected: provider,
                        onPick: controller.chooseProvider,
                      ),
                    ),
                    // 一列细分隔线：左右两栏都是列表，靠线分出「谁家的 / 哪一档」，
                    // 比再加两张卡片更省空间。
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AiSpace.s1,
                      ),
                      child: SizedBox(
                        width: 1,
                        child: ColoredBox(color: scheme.outlineVariant),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _SectionLabel('模型'),
                          Expanded(
                            child: _ModelColumn(
                              models: models,
                              selected: controller.draftModel,
                              onPick: controller.chooseModel,
                            ),
                          ),
                          if (thinking.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: AiSpace.s1,
                              ),
                              child: SizedBox(
                                height: 1,
                                child: ColoredBox(color: scheme.outlineVariant),
                              ),
                            ),
                            // 档位只有 off / low / high / max 这几个短词，做成
                            // 一排小胶囊比竖着再列三四行更省高度，也一眼看出
                            // 它们是一组互斥选项，而不是又一个模型列表。
                            _SectionLabel('思考档位'),
                            // 胶囊按内容高度撑开；窄屏折成两行时最多占 96，
                            // 再多就自己滚，不去挤模型列表。
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 96),
                              child: SingleChildScrollView(
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: _ThinkingPicker(
                                    options: thinking,
                                    selected: controller.draftThinking,
                                    onPick: controller.chooseThinking,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 分栏里的小标题。「模型」「思考档位」各自标一次，避免右栏上下两段
/// 看起来是同一个列表被劈开。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: AiSpace.s1, bottom: 4),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: AiTokens.of(context).muted, letterSpacing: 0.4),
      ),
    );
  }
}

/// 左栏：提供商。只显示名字，不显示模型数量——那会让这一栏变成一张表格。
class _ProviderColumn extends StatelessWidget {
  const _ProviderColumn({
    required this.providers,
    required this.selected,
    required this.onPick,
  });

  final List<String> providers;
  final String selected;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView.builder(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      itemCount: providers.length,
      itemBuilder: (context, index) {
        final id = providers[index];
        final active = id == selected;
        return _Row(
          label: id,
          active: active,
          // 左栏用「整行浅底」表达选中，不用勾：勾会让人以为还能多选。
          showCheck: false,
          background: active ? scheme.primaryContainer : null,
          textColor: active
              ? scheme.onPrimaryContainer
              : scheme.onSurfaceVariant,
          onTap: () => onPick(id),
        );
      },
    );
  }
}

/// 右上半：当前提供商的模型。
///
/// 勾只出现在这一层和档位层：它们是单选、且需要知道自己选了哪一个。
class _ModelColumn extends StatelessWidget {
  const _ModelColumn({
    required this.models,
    required this.selected,
    required this.onPick,
  });

  final List<ModelChoice> models;
  final String selected;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (models.isEmpty) {
      return Center(
        child: Text(
          '这家还没有模型',
          style: theme.textTheme.bodySmall?.copyWith(
            color: AiTokens.of(context).muted,
          ),
        ),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      itemCount: models.length,
      itemBuilder: (context, index) {
        final item = models[index];
        final active = item.id == selected;
        return _Row(
          label: item.label,
          active: active,
          trailing: item.vision ? const _VisionBadge() : null,
          textColor: active ? scheme.primary : scheme.onSurface,
          background: active
              ? scheme.primaryContainer.withValues(alpha: 0.55)
              : null,
          onTap: () => onPick(item.id),
        );
      },
    );
  }
}

/// 右下半：思考档位。
///
/// 原先这里也是一列 ListView，和上面的模型列表长得一模一样，读起来像
/// 「模型有五个，档位有三个」，而不是「这三个是当前模型的档位」。
/// 档位是互斥且数量很少的一组值，用一排小胶囊：一屏看完、点一下就换，
/// 也不再多占三四行高度。
class _ThinkingPicker extends StatelessWidget {
  const _ThinkingPicker({
    required this.options,
    required this.selected,
    required this.onPick,
  });

  final List<ThinkingChoice> options;
  final String selected;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Align(
      alignment: Alignment.topLeft,
      child: Wrap(
        spacing: 6,
        runSpacing: AiSpace.s1,
        children: [
          for (final option in options)
            _ThinkingChip(
              label: option.label,
              active: option.id == selected,
              onTap: () => onPick(option.id),
              textTheme: theme.textTheme,
              scheme: scheme,
            ),
        ],
      ),
    );
  }
}

class _ThinkingChip extends StatelessWidget {
  const _ThinkingChip({
    required this.label,
    required this.active,
    required this.onTap,
    required this.textTheme,
    required this.scheme,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;
  final TextTheme textTheme;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? scheme.primaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(AiRadius.small),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          // 32 高 + 8 网格的内边距：触摸区够大，又不会把两行胶囊撑成三行。
          constraints: const BoxConstraints(minHeight: 32),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AiRadius.small),
            border: Border.all(
              color: active ? Colors.transparent : scheme.outlineVariant,
            ),
          ),
          // 不要写 alignment：带 alignment 的 Container 会撑满父级给定的
          // 最大宽度，在 Wrap 里就变成一个占满整行的块，胶囊全被推到下一行。
          child: Text(
            label,
            style: textTheme.labelMedium?.copyWith(
              color: active
                  ? scheme.onPrimaryContainer
                  : scheme.onSurfaceVariant,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

/// 面板里的一行。
///
/// 三栏共用一份：高度、内边距、勾的位置都一致，切换时行高不会跳。
class _Row extends StatelessWidget {
  const _Row({
    required this.label,
    required this.active,
    required this.onTap,
    this.background,
    this.textColor,
    this.trailing,
    this.showCheck = true,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;
  final Color? background;
  final Color? textColor;
  final Widget? trailing;

  /// 是否在行尾画勾。提供商那一栏不画（整行浅底已经说明选中），
  /// 免得屏幕上同时出现两个勾，看不出哪个是「真正选中的模型」。
  final bool showCheck;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: background ?? Colors.transparent,
      borderRadius: BorderRadius.circular(AiRadius.small),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AiSpace.s1,
            vertical: 10,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: textColor ?? scheme.onSurface,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 6), trailing!],
              if (active && showCheck) ...[
                const SizedBox(width: 4),
                Icon(Icons.check, size: 16, color: scheme.primary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 视觉模型的小角标。只标「能看图」，不写 modal 之类的配置字段名。
class _VisionBadge extends StatelessWidget {
  const _VisionBadge();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(AiRadius.small),
      ),
      child: Text(
        '看图',
        style: TextStyle(
          fontSize: 10,
          height: 1.4,
          color: scheme.onSecondaryContainer,
        ),
      ),
    );
  }
}

class _PermissionBar extends StatelessWidget {
  const _PermissionBar({required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final pending = controller.machine.current?.pendingPermission;
    final name = pending?['toolName'] ?? '工具';
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Expanded(child: Text('允许 $name ？')),
            TextButton(
              onPressed: () => controller.machine.respondPermission(false),
              child: const Text('拒绝'),
            ),
            FilledButton(
              onPressed: () => controller.machine.respondPermission(true),
              child: const Text('允许'),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageTile extends StatelessWidget {
  const _MessageTile({
    required this.controller,
    required this.message,
    required this.onRestart,
  });
  final AppController controller;
  final DisplayMessage message;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final mine = message.role == 'user';
    final showProcess = controller.showProcess;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = AiTokens.of(context).muted;

    // 没有任何可见内容的气泡不要画。
    //
    // 历史里带工具调用的 assistant 消息、生成中途被取消的那一轮、只有推理没有
    // 正文的回复，都会走成「正文空 + 工具也有结果」。这时如果照样铺一层
    // `12px` 内边距的空容器，屏幕上就是一串 26×30 的空小方块——看起来像四个
    // 「对话泡泡」图标，其实是被撑出来的空壳。没有内容就整条不画，
    // 列表间距由外层 `separatorBuilder` 之外的气泡 `margin` 承担也没关系。
    final hasReasoning = showProcess && message.reasoning.isNotEmpty;
    final hasTools = showProcess && message.tools.isNotEmpty;
    // 语音占位气泡正文是空的（还在识别），不能因为「没内容」被丢掉。
    if (message.text.isEmpty &&
        !hasReasoning &&
        !hasTools &&
        message.images.isEmpty &&
        !message.transcribing &&
        message.transcribeError == null) {
      return const SizedBox.shrink();
    }

    // 两种气泡用同一个圆角 14，并把靠说话人那一侧的角收小到 4：
    // 这是聊天界面里唯一需要「朝向」的地方，靠角而不是靠颜色区分归属。
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(AiRadius.card),
      topRight: const Radius.circular(AiRadius.card),
      bottomLeft: Radius.circular(mine ? AiRadius.card : 4),
      bottomRight: Radius.circular(mine ? 4 : AiRadius.card),
    );
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress:
            mine && !message.id.startsWith('local-') && message.id.isNotEmpty
            ? onRestart
            : null,
        child: Container(
          margin: const EdgeInsets.only(bottom: AiSpace.s1),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.86,
          ),
          decoration: BoxDecoration(
            // 自己：浅主色；对方：卡片白。两者和页面底色都拉开一档。
            color: mine ? scheme.primaryContainer : scheme.surfaceContainerLow,
            borderRadius: radius,
            border: mine ? null : Border.all(color: scheme.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showProcess && message.reasoning.isNotEmpty) ...[
                _ProcessLabel('推理'),
                const SizedBox(height: 2),
                Text(
                  message.reasoning,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: muted,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: AiSpace.s1),
              ],
              if (showProcess)
                for (final tool in message.tools) ...[
                  _ProcessLabel(tool.name),
                  const SizedBox(height: 2),
                  Text(
                    tool.arguments,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: muted,
                      fontFamily: 'monospace',
                      height: 1.4,
                    ),
                  ),
                  if (tool.result != null)
                    Text(
                      tool.result!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tool.isError ? scheme.error : muted,
                        fontFamily: 'monospace',
                        height: 1.4,
                      ),
                    ),
                  const SizedBox(height: AiSpace.s1),
                ],
              for (final image in message.images)
                _ChatImage(controller: controller, image: image),
              if (message.transcribing)
                const TranscribingPlaceholder()
              else if (message.transcribeError != null)
                TranscribeFailure(
                  message: message.transcribeError!,
                  onRetry: message.transcribeClipId == null
                      ? null
                      : () => controller.retryVoiceMessage(
                          sessionId: controller.machine.currentSessionId ?? '',
                          message: message,
                        ),
                  onDiscard: () => controller.discardVoiceMessage(
                    sessionId: controller.machine.currentSessionId ?? '',
                    message: message,
                  ),
                )
              else if (message.text.isNotEmpty)
                mine
                    ? Text(
                        message.text,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          height: 1.55,
                        ),
                      )
                    : MarkdownBody(
                        data: message.text,
                        selectable: true,
                        styleSheet: _markdownStyle(theme),
                      ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatImage extends StatelessWidget {
  const _ChatImage({required this.controller, required this.image});
  final AppController controller;
  final ChatImage image;

  @override
  Widget build(BuildContext context) {
    if (image.inline && image.url.startsWith('data:')) {
      final bytes = _decodeDataUrl(image.url);
      if (bytes == null) return const Text('图片');
      return Image.memory(bytes, height: 180, fit: BoxFit.contain);
    }
    if (image.inline) {
      return Image.network(image.url, height: 180, fit: BoxFit.contain);
    }
    final path = image.path;
    if (path == null || path.isEmpty) return const Text('图片');
    return FutureBuilder<Uint8List>(
      future: controller.api.getBytes(
        apiUri(controller.baseUrl, '/api/image', {'path': path}),
        token: controller.token,
      ),
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          return Image.memory(snapshot.data!, height: 180, fit: BoxFit.contain);
        }
        if (snapshot.hasError) return const Text('图片加载失败');
        return const SizedBox(
          height: 48,
          child: Center(child: AiLoading(label: '正在读取图片')),
        );
      },
    );
  }
}

Uint8List? _decodeDataUrl(String url) {
  final comma = url.indexOf(',');
  if (comma < 0) return null;
  try {
    return base64Decode(url.substring(comma + 1));
  } catch (_) {
    return null;
  }
}

Uint8List _bytesOf(String url) => _decodeDataUrl(url) ?? Uint8List(0);

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.onClose});
  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        child: Row(
          children: [
            Icon(Icons.error_outline, size: 18, color: scheme.onErrorContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onErrorContainer,
                  height: 1.45,
                ),
              ),
            ),
            IconButton(
              onPressed: onClose,
              icon: const Icon(Icons.close, size: 18),
              color: scheme.onErrorContainer,
              tooltip: '关闭',
            ),
          ],
        ),
      ),
    );
  }
}

/// 推理 / 工具名这种「这不是正文」的小标题。
///
/// 以前用 `labelMedium` 直接压在正文上，和回答正文同一个视觉层级，
/// 读的时候分不清哪句是模型想的、哪句是它答的。这里统一做成
/// 极小号 + 字距 + 次级色，一眼就知道是「过程，不是结果」。
class _ProcessLabel extends StatelessWidget {
  const _ProcessLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.labelSmall?.copyWith(
        color: AiTokens.of(context).muted,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.6,
      ),
    );
  }
}

/// Markdown 正文样式。
///
/// 默认样式表会把段间距压得很小、代码块贴边，长回答读起来是「一坨」。
/// 这里只调几处最影响阅读的：行高、段间距、代码块底与内边距。
MarkdownStyleSheet _markdownStyle(ThemeData theme) {
  final scheme = theme.colorScheme;
  final body = theme.textTheme.bodyMedium?.copyWith(
    height: 1.65,
    color: scheme.onSurface,
  );
  return MarkdownStyleSheet.fromTheme(theme).copyWith(
    p: body,
    pPadding: const EdgeInsets.only(bottom: 6),
    h1: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
    h2: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
    h3: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
    h1Padding: const EdgeInsets.only(top: 8, bottom: 4),
    h2Padding: const EdgeInsets.only(top: 8, bottom: 4),
    h3Padding: const EdgeInsets.only(top: 6, bottom: 2),
    listBullet: body,
    code: theme.textTheme.bodySmall?.copyWith(
      fontFamily: 'Menlo',
      backgroundColor: scheme.surfaceContainerHighest,
      color: scheme.onSurface,
    ),
    codeblockDecoration: BoxDecoration(
      color: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(AiRadius.small),
    ),
    codeblockPadding: const EdgeInsets.all(AiSpace.s1),
    blockquoteDecoration: BoxDecoration(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(AiRadius.small),
    ),
    blockquotePadding: const EdgeInsets.all(AiSpace.s1),
    horizontalRuleDecoration: BoxDecoration(
      border: Border(top: BorderSide(color: scheme.outlineVariant)),
    ),
  );
}
