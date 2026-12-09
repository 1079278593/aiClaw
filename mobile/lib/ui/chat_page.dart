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
import 'chat_cell.dart';
import 'experts_sheet.dart';
import 'open_reflection.dart';
import 'pending_review_sheet.dart';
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
  final _inputFocus = FocusNode();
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
    widget.controller.addListener(_onControllerChanged);
    _input.addListener(_onInputChanged);
    _inputFocus.addListener(_onInputFocusChanged);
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
      _stickToBottom.value = true;
      _scroll.jumpTo(0);
      _jumpToEndAfterLayout();
    }
  }

  @override
  void dispose() {
    _suggestTimer?.cancel();
    _voiceTicker?.cancel();
    widget.controller.removeListener(_onControllerChanged);
    _inputFocus.removeListener(_onInputFocusChanged);
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    _stickToBottom.dispose();
    unawaited(_voice.dispose());
    super.dispose();
  }

  // ── 按住说话 ───────────────────────────────────────────────
  //
  // 两段式，和微信「按住说话」同一个思路：
  //
  // 1. **键盘没起来时**（输入框空、无焦点）：输入框上盖着一层「长按说话」的
  //    提示层，手指按在这里，长按就是录音；轻点则拿走这一层、唤起键盘，
  //    让用户打字。
  // 2. **键盘起来之后**：提示层消失，输入框回到普通文本输入框——光标可以拖动、
  //    可以选择文字、可以改中间某几个字。关掉键盘时若输入框是空的，提示层
  //    重新出现。
  //
  // 之前是「输入框为空就接管长按」，于是空输入框时 `enableInteractiveSelection`
  // 被关掉；而这个开关不会因为用户开始打字自动恢复，结果是打字之后光标依然
  // 拖不动——「无法拖动光标」就是从这里来的。现在选择能力永远是开的，
  // 长按只由提示层这一层决定。

  /// 键盘是否起来（输入框有焦点）。有焦点时提示层让位给真正的输入。
  var _inputFocused = false;

  /// 现在是否处在「长按说话」阶段：键盘没起、输入框空、没有在生成、没有在识别。
  bool get _voiceAllowed =>
      !_inputFocused &&
      _input.text.isEmpty &&
      widget.controller.machine.current?.isBusy != true;
  void _onInputChanged() {
    // 提示层只在「空且未聚焦」时出现，两个条件之后都要重画。
    if (mounted) setState(() {});
    _scheduleSuggest();
  }

  void _onInputFocusChanged() {
    if (_inputFocused == _inputFocus.hasFocus) return;
    setState(() => _inputFocused = _inputFocus.hasFocus);
  }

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

  /// 现在是否跟随最新输出（业界通称 `stick`）。
  ///
  /// 这是流式对话里唯一需要判断的东西：
  /// - `true`：内容一长高就贴到底，用户在「看尾巴」；
  /// - `false`：用户已经自己拿走了滚动位置，我们**一律不动**。
  ///
  /// 为什么不用「离底部是否小于某个阈值」在每帧重新算：生成中内容每几十毫秒
  /// 就长高一次，用户刚上滑一点点，下一帧距离又回到阈值内，于是被拽回底部——
  /// 这正是「生成时界面拖不动」的来源。位置一旦交给用户，只有两种情况收回：
  /// 用户自己滑回底部，或点了「回到最新」。发新消息也算一次明确的收回。
  ///
  /// 用 `ValueNotifier` 而不是 `setState`：判断发生在滚动通知里，那里可能还在
  /// 布局阶段，只让「回到最新」那一个按钮重建最稳。
  final _stickToBottom = ValueNotifier<bool>(true);

  /// 手指正压在消息区上。压着时绝不执行跟随滚动：
  /// 拖动手势在竞技场里赢之前有几帧，`jumpTo` 会和手指互相拉扯。
  var _pointerOnList = false;

  /// 首次进入：无条件贴底（此时离底部很远也必须跳，不是「用户在读历史」）。
  void _jumpToEndAfterLayout() {
    _stickFrames = 8;
    _stickToBottom.value = true;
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

  /// `controller` 任意一次通知（流式 chunk、新消息、加载完成）走这里。
  void _onControllerChanged() {
    // 还没贴过底：这一份历史是刚加载完的，直接到底，别管当前离底部多远。
    if (!_jumpedToEnd) {
      _jumpToEndAfterLayout();
      return;
    }
    if (!_stickToBottom.value) return;
    if (_pointerOnList) {
      // 手指在屏上（多半正要拖）：这一帧不跟随，等抬手或滑完再看。
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (!_stickToBottom.value || _pointerOnList) return;
      final position = _scroll.position;
      if (position.maxScrollExtent - position.pixels <= 0.5) return;
      _scroll.jumpTo(position.maxScrollExtent);
    });
  }

  /// 用户手指移开了「贴底」这件事：从这一刻起不自动跟随，让位置留在用户手里。
  void _releaseStick() => _stickToBottom.value = false;

  /// 用户滑回底部（或点「回到最新」）：重新跟随。
  void _resumeStick() => _stickToBottom.value = true;

  /// 消息区每一次滚动都过这里，只做一件事：判断用户离「贴底」还近不近。
  ///
  /// - 上滑离开底部：立刻解除跟随（`stick = false`），此后新内容只长在下面，
  ///   用户看的那一行不会被拉走；
  /// - 滑回底部：重新跟随。
  ///
  /// 用 `ScrollNotification` 而不是手势回调：惯性滑动、程序化滚动、拖拽都会
  /// 经过它，判断依据是**真实位置**，不是「谁发的」。
  bool _onListScroll(ScrollNotification notification) {
    final metrics = notification.metrics;
    // 只认自己的那个纵向列表（草稿图片那一行是横向的，也会冒泡上来）。
    if (metrics.axis != Axis.vertical || notification.depth != 0) return false;
    // 还没贴过底（首帧 / 刚切会话）：这一份历史的高度还在长，此时的
    // `maxScrollExtent` 偏小，会被误判成「用户翻上去了」，于是右下角那
    // 颗「回到最新」闪一下又消失——生成刚开始时最明显。
    // 贴底这件事由 `_jumpToEndAfterLayout` 那几帧负责，这里先不要改状态。
    if (!_jumpedToEnd) return false;
    if (metrics.maxScrollExtent - metrics.pixels <= 24) {
      _resumeStick();
    } else {
      _releaseStick();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final machine = widget.controller.machine;
        final runtime = machine.runtimeOf(widget.sessionId);
        final streaming = runtime.isBusy;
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
                    child: Stack(
                      children: [
                        Listener(
                          behavior: HitTestBehavior.translucent,
                          onPointerDown: (event) {
                            _pressOrigin = event.position;
                            _pointerMoved = false;
                            // 手指一落下就冻结跟随：拖动手势要过几帧才在竞技场里
                            // 赢下 Scrollable，这几帧里若继续 `jumpTo`，界面上就是
                            // 「按住不动、拖不开」。
                            _pointerOnList = true;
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
                            _pointerOnList = false;
                            if (_pointerMoved) return;
                            FocusScope.of(context).unfocus();
                            _clearSuggest();
                          },
                          onPointerCancel: (_) {
                            _pressOrigin = null;
                            _pointerOnList = false;
                            _pointerMoved = false;
                          },
                          child: NotificationListener<ScrollNotification>(
                            onNotification: _onListScroll,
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
                                    itemBuilder: (context, index) {
                                      final message = runtime.messages[index];
                                      final isLast = index == runtime.messages.length - 1;
                                      return _MessageTile(
                                        controller: widget.controller,
                                        message: message,
                                        // 只剩「正文还没开始写」这一个条件：模型常常先吐几秒
                                        // 思考内容，那时正文仍然是空的，占位不能因此撤掉。
                                        // 以前把「有推理/有工具」也算成已经开写，占位就闪一下
                                        // 消失，然后静等正文——这正是「显示不到 1 秒」的来源。
                                        waiting: streaming &&
                                            isLast &&
                                            message.role == 'assistant' &&
                                            message.text.isEmpty,
                                        onRestart: () => _truncate(message),
                                        // 「重新生成」只挂在最后一条回答上：服务端会
                                        // 从这一条起删掉后面全部内容，对中间那些点一下
                                        // 等于悄悄丢掉后几轮对话。
                                        onRegenerate: isLast &&
                                                !streaming &&
                                                message.role == 'assistant' &&
                                                !message.id.startsWith('local-') &&
                                                message.id.isNotEmpty
                                            ? () => _regenerate(message)
                                            : null,
                                      );
                                    },
                                  ),
                          ),
                        ),
                        // 「回到最新」浮在消息区右下角，只在用户自己翻走了以后
                        // 出现。生成中它是「我认了，继续看新内容」的唯一出口，
                        // 比让用户一路滑到底去重新贴底更明确。
                        ValueListenableBuilder<bool>(
                          valueListenable: _stickToBottom,
                          builder: (context, stick, _) {
                            if (stick || !_jumpedToEnd) {
                              return const SizedBox.shrink();
                            }
                            return Align(
                              alignment: Alignment.bottomRight,
                              child: Padding(
                                padding: const EdgeInsets.all(AiSpace.s2),
                                child: _JumpToLatest(
                                  onPressed: () {
                                    if (!_scroll.hasClients) return;
                                    _resumeStick();
                                    _scroll.jumpTo(_scroll.position.maxScrollExtent);
                                  },
                                ),
                              ),
                            );
                          },
                        ),
                      ],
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
                  if (machine.currentSessionId == widget.sessionId &&
                      machine.current?.pendingMention != null)
                    _MentionChoiceBar(controller: widget.controller),
                  // 「回到最新」浮在消息区右下角，只在用户自己翻走了以后出现。
                  // 生成中它是「我认了，继续看新内容」的唯一出口，比让用户
                  // 一路滑到底去重新贴底更明确。
                  SafeArea(
                    child: Padding(
                      // 左右留 12 而不是 16：这一行在 320 宽屏上已经把 5 个 44 宽
                      // 按钮 + 「整理」排满，再收 4 就会溢出。
                      padding: const EdgeInsets.fromLTRB(AiSpace.snug, 0, AiSpace.snug, AiSpace.s1),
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
                                      padding: const EdgeInsets.only(right: AiSpace.s1),
                                      child: Stack(
                                        children: [
                                          _DraftThumb(url: image.url),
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
                                // 「轻点输入 / 长按说话」两段式挂在这一个 `Listener`
                                // 上：轻点由 `onTap` 唤起键盘，长按走录音。不额外盖
                                // 一层提示——盖上去的层会把指针全吃掉，长按反而没了。
                                child: VoiceHoldDetector(
                                  enabled: _voiceAllowed,
                                  onHoldStart: _onVoiceDown,
                                  onHoldMove: _onVoiceMove,
                                  onHoldEnd: _onVoiceUp,
                                  onHoldCancel: _onVoiceCancel,
                                  onTap: () => _inputFocus.requestFocus(),
                                  child: TextField(
                                    controller: _input,
                                    focusNode: _inputFocus,
                                    minLines: 1,
                                    maxLines: 5,
                                    onTapOutside: (_) {},
                                    // 有字时一定要能拖光标、选词、改中间的某几个字。
                                    // 空输入框关掉它，长按就不会弹出系统的放大镜 /
                                    // 选择手柄压在我们那层录音浮层上。这两个状态之间
                                    // 的切换靠 `_onInputChanged` 重建，不能只在首次
                                    // 构建时算一次——以前就是只算一次，打完字光标拖不动。
                                    enableInteractiveSelection: _input.text.isNotEmpty,
                                    decoration: InputDecoration(
                                      hintText: _inputFocused
                                          ? '输入消息，@ 选文件，/ 选命令'
                                          : null,
                                      // 键盘没起来时的提示：一个话筒 + 一句话，
                                      // 不接收指针，长按照旧交给外层。
                                      prefixIcon: !_inputFocused && _input.text.isEmpty
                                          ? const Padding(
                                              padding: EdgeInsets.only(left: AiSpace.snug, right: AiSpace.s1),
                                              child: _VoiceHint(),
                                            )
                                          : null,
                                      prefixIconConstraints: const BoxConstraints(),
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
                  level: _voice.level,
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
      padding: const EdgeInsets.only(bottom: AiSpace.half),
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
                padding: const EdgeInsets.symmetric(horizontal: AiSpace.half),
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
        title: const Text('编辑重发'),
        content: const Text('这条消息之后的回答会被删掉，原文会放回输入框，改完再发。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('重发'),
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
      return;
    }
    // 把那句话放回输入框：这是「打字错了」这个场景真正要做的事。
    // 只截断不还原文，用户还得自己回忆、重打一遍。
    if (!mounted) return;
    _input.text = message.text;
    _input.selection = TextSelection.collapsed(offset: _input.text.length);
    _inputFocus.requestFocus();
  }

  /// 重新生成最后一条回答。
  ///
  /// 只给最后一条助手气泡这个入口：服务端会从这条回答起把后面的内容全删掉，
  /// 对中间那条点「重新生成」等于悄悄丢掉了后面几轮对话。
  Future<void> _regenerate(DisplayMessage message) async {
    if (message.id.startsWith('local-') || message.id.isEmpty) return;
    final ok = widget.controller.regenerateChat(widget.sessionId, message.id);
    if (!ok) {
      widget.controller.showSessionError(
        widget.sessionId,
        widget.controller.machine.runtimeOf(widget.sessionId).errorMessage ?? '暂时无法重新生成',
      );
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

/// 键盘没起来时，输入框里那行「轻点输入，长按说话」的提示。
///
/// 只负责长相，**不接收指针**（`IgnorePointer`）：它一旦吃掉指针，长按到了
/// 输入框下面的 `VoiceHoldDetector` 就无从判定，「轻点输入，长按说话」反而
/// 两个都做不成。轻点和长按都由同一个 `VoiceHoldDetector` 分流。
class _VoiceHint extends StatelessWidget {
  const _VoiceHint();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = AiTokens.of(context);
    return IgnorePointer(
      child: Row(
        children: [
          Icon(Icons.mic_none, size: 16, color: tokens.muted),
          const SizedBox(width: AiSpace.half),
          Expanded(
            child: Text(
              '轻点输入，长按说话',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(color: tokens.muted),
            ),
          ),
        ],
      ),
    );
  }
}

/// 「回到最新」：生成中翻到上面看时，用它重新贴回输出。
class _JumpToLatest extends StatelessWidget {
  const _JumpToLatest({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest,
      elevation: 2,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AiSpace.snug, vertical: AiSpace.s1),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.arrow_downward, size: 14),
              const SizedBox(width: AiSpace.half),
              Text('回到最新', style: Theme.of(context).textTheme.labelMedium),
            ],
          ),
        ),
      ),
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
      padding: const EdgeInsets.only(left: AiSpace.s1, bottom: AiSpace.half),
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
          padding: const EdgeInsets.symmetric(horizontal: AiSpace.s1, vertical: AiSpace.s1),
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
                const SizedBox(width: AiSpace.half),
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
      padding: const EdgeInsets.symmetric(horizontal: AiSpace.s1, vertical: 1),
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
        padding: const EdgeInsets.all(AiSpace.snug),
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

class _MentionChoiceBar extends StatelessWidget {
  const _MentionChoiceBar({required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final machine = controller.machine;
    final pending = machine.current?.pendingMention;
    final candidates = (pending?['candidates'] as List?) ?? const [];
    if (candidates.isEmpty) return const SizedBox.shrink();
    final labels = (pending?['labels'] as List?)?.whereType<String>().toList() ?? const <String>[];
    final theme = Theme.of(context);
    final muted = AiTokens.of(context).muted;
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AiSpace.s3, AiSpace.s2, AiSpace.s3, AiSpace.s2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    labels.isEmpty ? '这句话提到的是谁？' : '你提到的「${labels.join("、")}」是谁？',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                IconButton(
                  tooltip: '不用了',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.close, size: 18, color: muted),
                  onPressed: machine.dismissMentionChoice,
                ),
              ],
            ),
            const SizedBox(height: AiSpace.s1),
            Wrap(
              spacing: AiSpace.s2,
              runSpacing: AiSpace.s1,
              children: [
                for (final raw in candidates)
                  if (raw is Map)
                    ActionChip(
                      // 与当前人有关系的排前面，并在标签上标出来：多数情况下
                      // 人想说的就是那一个，标出来能少点错。
                      label: Text(_candidateLabel(raw)),
                      onPressed: () =>
                          machine.chooseMentionPerson('${raw['personId']}'),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _candidateLabel(Map raw) {
    final name = '${raw['name'] ?? ''}';
    final relation = '${raw['relation'] ?? ''}'.trim();
    final linkType = '${raw['linkType'] ?? ''}'.trim();
    final note = linkType.isNotEmpty ? linkType : relation;
    return note.isEmpty ? name : '$name（$note）';
  }
}

class _MessageTile extends StatefulWidget {
  const _MessageTile({
    required this.controller,
    required this.message,
    required this.onRestart,
    this.onRegenerate,
    this.waiting = false,
  });
  final AppController controller;
  final DisplayMessage message;
  final VoidCallback onRestart;

  /// 「重新生成」；null 表示这一条不给这个入口（不是最后一条回答、或正在生成）。
  final VoidCallback? onRegenerate;

  /// 这一轮正在等第一段内容回来（`chatStart` 之后、第一个 chunk 之前）。
  ///
  /// 这条助手气泡此时是空的，而「空气泡不画」的规则会把它整条藏掉，
  /// 屏幕上就是「我发完话，然后什么都没有」——那几秒里看不出在生成。
  final bool waiting;

  /// 「正在生成」至少显示这么久。
  ///
  /// 不加这个值时，占位只在「气泡一个字都没有」的那一小段存在：模型第一个
  /// token 常常只要一两百毫秒就到了，于是它闪一下就没了，看起来像界面抖了一下，
  /// 而不是「它在思考」。给一个下限之后，占位稳定出现一小会儿，再把已经收到的
  /// 内容一次性铺开——这也更接近人对「想完再写」的预期。
  ///
  /// 取 600ms：比一帧到一眨眼（约 100ms）长得多，能看清；又不至于让秒回的回答
  /// 显得卡顿（design/04 动效那一节的上限是 250ms，那是过渡时长，不是占位时长）。
  static const placeholderMinHold = Duration(milliseconds: 600);

  @override
  State<_MessageTile> createState() => _MessageTileState();
}

class _MessageTileState extends State<_MessageTile> {
  /// 下限是否还没过。用 Timer 的回调翻这个布尔值，而不是比较 `DateTime.now()`：
  /// widget 测试跑在假时钟上，`pump` 推的是假时间，而 `DateTime.now()` 走真时间，
  /// 用时间差判断在测试里永远停在「未满」，实际表现和断言就会对不上。
  var _holding = false;
  Timer? _holdTimer;

  /// 占位是否应该盖住正文。
  ///
  /// 两个来源：真的还在等（`widget.waiting`），或者已经等到内容但下限还没过。
  /// 后者是关键——它要**压住已经到达的内容**，否则正文一出现就把占位挤掉，
  /// 下限等于没设。
  bool get _holdingPlaceholder => widget.waiting || _holding;

  @override
  void initState() {
    super.initState();
    if (widget.waiting) _startHold();
  }

  @override
  void didUpdateWidget(covariant _MessageTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 新一轮开始（false → true）才重新计时；一直是 true 时不重置，
    // 否则每个 chunk 都会把下限往后推，占位永远等不到头。
    if (widget.waiting && !oldWidget.waiting) _startHold();
  }

  void _startHold() {
    _holding = true;
    _holdTimer?.cancel();
    // 期满要重绘一次，否则「压住内容」的状态只能等下一个 chunk 才解开。
    _holdTimer = Timer(_MessageTile.placeholderMinHold, () {
      if (mounted) setState(() => _holding = false);
    });
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mine = widget.message.role == 'user';
    final showProcess = widget.controller.showProcess;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = AiTokens.of(context).muted;
    // 占位期间只压住**正文**：推理和工具是这一轮的进度，照常显示。
    // 全部压掉会让「显示过程」关着的人看到整条气泡消失。
    final message = widget.message;
    final waiting = _holdingPlaceholder || widget.waiting;

    // 没有任何可见内容的气泡不要画。
    //
    // 历史里带工具调用的 assistant 消息、生成中途被取消的那一轮、只有推理没有
    // 正文的回复，都会走成「正文空 + 工具也有结果」。这时如果照样铺一层
    // `12px` 内边距的空容器，屏幕上就是一串 26×30 的空小方块——看起来像四个
    // 「对话泡泡」图标，其实是被撑出来的空壳。没有内容就整条不画，
    // 列表间距由外层 `separatorBuilder` 之外的气泡 `margin` 承担也没关系。
    // 占位还在压着时，内容一律当作「还没有」，等下限期满再一次性铺开。
    final hasReasoning = showProcess && message.reasoning.isNotEmpty;
    final hasTools = showProcess && message.tools.isNotEmpty;
    // 动作先算：它不受「显示过程」开关影响。
    // 一轮如果只有工具没有正文，关掉过程后气泡就空了；可动作还挂在上面，
    // 跟着气泡一起不画，就成了「提案在，入口没了」。有动作为由保留气泡。
    final actions = <Widget>[];
    if (!mine) {
      for (final ref in proposalsInMessage(message)) {
        actions.add(PendingApplyButton(controller: widget.controller, ref: ref));
      }
      // 重新生成排在提案下面：提案是「这一轮要落地的结果」，更主要；
      // 「再答一次」是补救动作，放在同一列末尾。
      //
      // 一条**什么都没写出来**的回答不给这个入口：被取消、被拒授权的那一轮就是
      // 这种空壳，它整条本来就不画（见下面的「没有可见内容的气泡不要画」），
      // 给它挂个按钮反而会把这具空壳撑出来。
      final regenerate = widget.onRegenerate;
      final hasAnyContent = message.text.isNotEmpty ||
          message.reasoning.isNotEmpty ||
          message.tools.isNotEmpty;
      if (regenerate != null && !waiting && hasAnyContent) {
        actions.add(_RegenerateButton(onPressed: regenerate));
      }
    }
    // 语音占位气泡正文是空的（还在识别），不能因为「没内容」被丢掉；
    // 正在等第一段内容的助手气泡同理——它就是「正在生成」的唯一落点。
    if (message.text.isEmpty &&
        !hasReasoning &&
        !hasTools &&
        message.images.isEmpty &&
        actions.isEmpty &&
        !message.transcribing &&
        message.transcribeError == null &&
        !waiting) {
      return const SizedBox.shrink();
    }

    // 气泡外壳（圆角、内边距、最大宽度、朝向）统一在 `AiChatCell` 里，
    // 三个页面共用一份；这里只决定「里面放什么」和「有没有动作」。
    return AiChatCell.frame(
      context: context,
      mine: mine,
      onLongPress: mine && !message.id.startsWith('local-') && message.id.isNotEmpty
          ? widget.onRestart
          : null,
      trailing: actions.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: actions,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showProcess && hasReasoning) ...[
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
          if (showProcess && hasTools)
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
            _ChatImage(controller: widget.controller, image: image),
          if (message.transcribing)
            const TranscribingPlaceholder()
          else if (message.transcribeError != null)
            TranscribeFailure(
              message: message.transcribeError!,
              onRetry: message.transcribeClipId == null
                  ? null
                  : () => widget.controller.retryVoiceMessage(
                      sessionId: widget.controller.machine.currentSessionId ?? '',
                      message: message,
                    ),
              onDiscard: () => widget.controller.discardVoiceMessage(
                sessionId: widget.controller.machine.currentSessionId ?? '',
                message: message,
              ),
            )
          // 占位还在压着时，正文先不画：等下限到了再一次性铺开。
          else if (!waiting && message.text.isNotEmpty)
            mine
                ? Text(
                    message.text,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      height: AiChatCell.textHeight,
                    ),
                  )
                : MarkdownBody(
                    data: message.text,
                    selectable: true,
                    styleSheet: _markdownStyle(theme),
                  )
          // 还没吐出第一个字：先给一条和正文同位置的「正在生成」，
          // 有推理/工具过程时它排在它们下面，读起来就是「想完了，正在写」。
          else if (waiting)
            const TranscribingPlaceholder(label: '正在生成'),
        ],
      ),
    );
  }
}

/// 气泡里的「重新生成」。
///
/// 用文字按钮而不是图标：这个动作**会删掉**当前这条回答再重跑，代价是真实的
/// （原来的回答、以及它带出来的工具结果都会消失）。做成一个不起眼的图标，
/// 手指划一下就可能误触。文字按钮至少让人先看清它要干什么。
///
/// 用 `TextButton` 而不是 `FilledButton.tonal`：它和上面的「查看改动」不是
/// 同一层级的动作，压在气泡底部不该抢主色（design/03 按钮一节）。
class _RegenerateButton extends StatelessWidget {
  const _RegenerateButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TextButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.refresh, size: AiFont.icon),
      label: const Text('重新生成'),
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 28),
        padding: const EdgeInsets.symmetric(horizontal: AiSpace.s1),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: theme.colorScheme.onSurfaceVariant,
        textStyle: theme.textTheme.labelMedium,
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

/// 气泡里的提案动作：先「查看改动」，读完再在那张对比页上确认。
///
/// 入口从右上角的「⋯」搬到气泡里，是因为这是**这一轮回答**的收尾动作，
/// 不是整页的导航。放在气泡里还顺带说明它属于哪一条。
///
/// 按钮文字是「查看改动」而不是「应用」：应用不可撤销（覆盖没有旧副本），
/// 而用户在点之前根本不知道改了什么。让第一步是「看」，第二步才是「确认」，
/// 比把两件事压缩成一颗「应用」安全得多。
class PendingApplyButton extends StatefulWidget {
  const PendingApplyButton({
    super.key,
    required this.controller,
    required this.ref,
  });

  final AppController controller;
  final PendingRef ref;

  @override
  State<PendingApplyButton> createState() => _PendingApplyButtonState();
}

class _PendingApplyButtonState extends State<PendingApplyButton> {
  var _busy = false;
  var _done = false;
  var _dismissed = false;

  Future<void> _review() async {
    if (_busy || _done || _dismissed) return;
    setState(() => _busy = true);
    final outcome = await showPendingReview(
      context,
      widget.controller,
      id: widget.ref.id,
      target: widget.ref.target,
      changeLabel: widget.ref.label,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _done = outcome == PendingReviewOutcome.applied ||
          outcome == PendingReviewOutcome.appliedAndOpen;
      _dismissed = outcome == PendingReviewOutcome.dismissed;
    });
    // 用户在对比页选了「看这篇」：直接把这篇文章打开。
    // 不这么做，他刚读完改动还得自己退出对话、回到文件夹、再找到那一篇。
    if (outcome == PendingReviewOutcome.appliedAndOpen ||
        outcome == PendingReviewOutcome.openOnly) {
      await openReflectionTarget(context, widget.controller, widget.ref.target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final note = _done
        ? '已应用'
        : _dismissed
            ? '已丢弃'
            : null;
    // 动作在上、文章名在下：用户读完改动第一件事是「改还是不改」，
    // 而「这是哪一篇」是随时可查的信息，压在底部不抢注意力。
    // 应用/丢弃之后按钮那一行不再有可点的东西，但文章名仍然可点——
    // 恰好是「结果我认了，去看看现在长什么样」这个最常见的收尾。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        AiChatCell.action(
          context: context,
          label: note ?? '查看改动',
          busy: _busy,
          onPressed: note == null ? _review : null,
        ),
        const SizedBox(height: AiSpace.half),
        AiChatCell.docLink(
          context: context,
          label: '${widget.ref.label} · $_docName',
          note: note,
          onTap: () =>
              openReflectionTarget(context, widget.controller, widget.ref.target),
        ),
      ],
    );
  }

  /// 文章名：取路径最后一段，去掉 `.md`。
  ///
  /// 不展示整条 `reflections/认知/某篇.md`：气泡只有 0.86 屏宽，一条路径会
  /// 被省略号吃掉一半，看着像乱码。夹层信息在「查看改动」那张对比页里。
  String get _docName {
    final target = widget.ref.target.trim();
    final trimmed = target.endsWith('.md')
        ? target.substring(0, target.length - 3)
        : target;
    final slash = trimmed.lastIndexOf('/');
    final name = slash == -1 ? trimmed : trimmed.substring(slash + 1);
    return name.isEmpty ? target : name;
  }
}

/// 气泡里的一张图片。
///
/// 用 `StatefulWidget` + 只取一次字节：`build` 里直接 `getBytes(...)` 会在每次
/// 重建时发一次新请求（流式生成的每个 chunk 都会重建整棵列表），于是图片
/// 一帧有空、一帧没有，看起来就是在闪。字节存进 state，之后只画同一份。
class _ChatImage extends StatefulWidget {
  const _ChatImage({required this.controller, required this.image});
  final AppController controller;
  final ChatImage image;

  @override
  State<_ChatImage> createState() => _ChatImageState();
}

class _ChatImageState extends State<_ChatImage> {
  /// data: URL 解出来的字节。解码一次就够，也避免每个 chunk 都 base64 一遍。
  late final Uint8List? _inlineBytes =
      widget.image.url.startsWith('data:') ? _decodeDataUrl(widget.image.url) : null;

  Future<Uint8List>? _remote;

  @override
  void initState() {
    super.initState();
    final path = widget.image.path;
    if (!widget.image.inline && path != null && path.isNotEmpty) {
      _remote = widget.controller.api.getBytes(
        apiUri(widget.controller.baseUrl, '/api/image', {'path': path}),
        token: widget.controller.token,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = widget.image;
    if (image.inline && image.url.startsWith('data:')) {
      final bytes = _inlineBytes;
      if (bytes == null) return const Text('图片');
      return Image.memory(bytes, height: 180, fit: BoxFit.contain);
    }
    if (image.inline) {
      return Image.network(image.url, height: 180, fit: BoxFit.contain);
    }
    final path = image.path;
    final remote = _remote;
    if (path == null || path.isEmpty || remote == null) return const Text('图片');
    return FutureBuilder<Uint8List>(
      future: remote,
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

/// 输入框上方的草稿缩略图。
///
/// 录音时页面每 200ms 重绘一次（走秒计时），缩略图如果每次都在 `build` 里
/// 解 base64，就会一帧有图一帧没有，看起来在闪。字节解码一次留在 state 里。
class _DraftThumb extends StatefulWidget {
  const _DraftThumb({required this.url});

  final String url;

  @override
  State<_DraftThumb> createState() => _DraftThumbState();
}

class _DraftThumbState extends State<_DraftThumb> {
  late final Uint8List? _bytes = _decodeDataUrl(widget.url);

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null) {
      return const SizedBox(
        width: 64,
        height: 64,
        child: Center(child: AiLoading()),
      );
    }
    return Image.memory(
      bytes,
      width: 64,
      height: 64,
      fit: BoxFit.cover,
      // 解码结果留在 Flutter 的缓存里就够了，不做动画：反复淡入淡出也是闪。
      gaplessPlayback: true,
    );
  }
}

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
        padding: const EdgeInsets.fromLTRB(AiSpace.snug, AiSpace.half, AiSpace.half, AiSpace.half),
        child: Row(
          children: [
            Icon(Icons.error_outline, size: 18, color: scheme.onErrorContainer),
            const SizedBox(width: AiSpace.s1),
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
    pPadding: const EdgeInsets.only(bottom: AiSpace.s1),
    h1: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
    h2: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
    h3: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
    h1Padding: const EdgeInsets.only(top: AiSpace.s1, bottom: AiSpace.half),
    h2Padding: const EdgeInsets.only(top: AiSpace.s1, bottom: AiSpace.half),
    h3Padding: const EdgeInsets.only(top: AiSpace.s1, bottom: 2),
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
