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
import 'experts_sheet.dart';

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
  }

  @override
  void dispose() {
    _suggestTimer?.cancel();
    widget.controller.removeListener(_stickToEnd);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _stickToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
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
        final actions = _actions(context, runtime);
        return Scaffold(
          appBar: widget.showAppBar
              ? AppBar(
                  automaticallyImplyLeading: !widget.embedded,
                  leading: widget.leading,
                  title: Text(widget.title ?? (runtime.title?.isNotEmpty == true ? runtime.title! : '对话')),
                  actions: actions,
                )
              : null,
          body: Column(
            children: [
              if (!widget.controller.socketConnected) const LinearProgressIndicator(),
              if (machine.connectionError != null)
                _Banner(text: machine.connectionError!, onClose: widget.controller.dismissConnectionError),
              if (runtime.errorMessage != null)
                _Banner(
                  text: runtime.errorMessage!,
                  onClose: () => widget.controller.dismissError(widget.sessionId),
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
                    if ((event.position - origin).distance > 10) _pointerMoved = true;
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
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(12),
                    itemCount: runtime.messages.length,
                    itemBuilder: (context, index) => _MessageTile(
                      controller: widget.controller,
                      message: runtime.messages[index],
                      onRestart: () => _truncate(runtime.messages[index]),
                    ),
                  ),
                ),
              ),
              if (_files.isNotEmpty || _commands.isNotEmpty)
                SizedBox(
                  height: 180,
                  child: Material(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    child: ListView(
                      children: [
                        for (final file in _files)
                          ListTile(
                            title: Text(file.label),
                            subtitle: Text(file.path),
                            onTap: () => _insertAtCursor('@', file.path),
                          ),
                        for (final command in _commands)
                          ListTile(title: Text(command.name), onTap: () => _insertAtCursor('/', command.name)),
                      ],
                    ),
                  ),
                ),
              if (machine.permissionVisible && machine.currentSessionId == widget.sessionId)
                _PermissionBar(controller: widget.controller),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: Column(
                    children: [
                      if (widget.controller.attachDocument && widget.controller.selectedPreviewText != null)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: InputChip(
                            label: Text(widget.controller.selectedPreviewText!, maxLines: 1, overflow: TextOverflow.ellipsis),
                            onDeleted: widget.controller.clearSelectedPreview,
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
                                      Image.memory(_bytesOf(image.url), width: 64, height: 64, fit: BoxFit.cover),
                                      Positioned(
                                        right: 0,
                                        top: 0,
                                        child: IconButton(
                                          onPressed: () => widget.controller.removeDraftImage(image),
                                          icon: const Icon(Icons.close, size: 16),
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
                      if (widget.consult != null) _consultBar(streaming),
                      Row(
                        children: [
                          Expanded(
                            // 必须显式吃掉平台默认的 `onTapOutside`：
                            // iOS / macOS 的默认实现是「按下就收键盘」，会在
                            // 消息区的 Listener 判定之前把焦点拿掉，滑动看历史
                            // 也会被它收掉。收键盘统一由消息区那个 Listener 负责。
                            child: TextField(
                              controller: _input,
                              minLines: 1,
                              maxLines: 5,
                              onTapOutside: (_) {},
                              decoration: const InputDecoration(hintText: '输入消息，@ 选文件，/ 选命令'),
                            ),
                          ),
                          // 嵌在人物页时没有导航栏放那几个图标按钮。模型、领域、
                          // 压缩、附图都是只有这里才有的入口，删了就少一半功能，
                          // 所以收成输入框右侧的一个「更多」，点开还是原来那张菜单。
                          if (widget.embedded)
                            IconButton(
                              onPressed: () => _showCompactActions(context),
                              icon: const Icon(Icons.more_horiz),
                              tooltip: '模型与更多',
                            ),
                          IconButton(
                            onPressed: () {
                              if (streaming) {
                                widget.controller.machine.cancelCurrent();
                                return;
                              }
                              final text = _input.text;
                              if (widget.controller.sendChat(text, person: widget.consult)) {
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
        );
      },
    );
  }

  /// 嵌入式模式下被收起来的那些按钮。
  ///
  /// 有导航栏时它们是 AppBar 的图标；嵌进人物页后导航栏归人物页，这里用
  /// 一个菜单承接，避免「换个位置功能就少一半」。
  void _showCompactActions(BuildContext context) {
    final runtime = widget.controller.machine.runtimeOf(widget.sessionId);
    final items = <Widget>[
      ListTile(
        leading: const Icon(Icons.tune),
        title: const Text('模型'),
        onTap: () {
          Navigator.pop(context);
          _pickModel(context);
        },
      ),
      ListTile(
        leading: Badge(
          isLabelVisible: (runtime.experts?.isNotEmpty ?? false),
          label: Text('${runtime.experts?.length ?? 0}'),
          child: const Icon(Icons.bookmarks_outlined),
        ),
        title: const Text('领域'),
        subtitle: runtime.experts?.isNotEmpty == true
            ? Text(runtime.experts!.join('、'), maxLines: 1, overflow: TextOverflow.ellipsis)
            : null,
        onTap: () {
          Navigator.pop(context);
          showExpertsSheet(context, controller: widget.controller, sessionId: widget.sessionId);
        },
      ),
      ListTile(
        leading: const Icon(Icons.photo_library_outlined),
        title: const Text('从相册添加图片'),
        onTap: () {
          Navigator.pop(context);
          _pickImage();
        },
      ),
      ListTile(
        leading: const Icon(Icons.compress),
        title: const Text('压缩'),
        onTap: () {
          Navigator.pop(context);
          _compact();
        },
      ),
      SwitchListTile(
        secondary: const Icon(Icons.attach_file),
        title: const Text('附带当前文档'),
        value: widget.controller.attachDocument,
        onChanged: (value) {
          Navigator.pop(context);
          widget.controller.setAttachDocument(value);
        },
      ),
    ];
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(child: ListView(children: items)),
    );
  }

  /// 输入框上方那一行：档案徽章 + 「整理」。
  ///
  /// 两个元素一左一右，中间留空。徽章点一下没有动作（它是个事实，不是按钮），
  /// 但带 tooltip 说明档案是怎么来的，避免「为什么每次都带着」的疑问。
  Widget _consultBar(bool streaming) {
    final consult = widget.consult!;
    final canOrganize = !streaming && consult.canOrganize;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Tooltip(
            message: '每次提问都会带上${consult.name}的档案',
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.badge_outlined, size: 13),
                  const SizedBox(width: 4),
                  // 只留名字，不写「带上…的档案」：徽章的位置和图标已经说明了
                  // 「这是关于谁的上下文」，再写一整句就是重复。
                  Text(
                    consult.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
            ),
          ),
          const Spacer(),
          // 整理是低频动作，收成小号文字按钮；跑着的时候禁用，不留一个假按钮。
          TextButton(
            onPressed: canOrganize
                ? () {
                    widget.onOrganizeSent?.call();
                    widget.controller.sendChat('', person: consult, organize: true);
                  }
                : null,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('整理'),
          ),
        ],
      ),
    );
  }

  /// 模型 / 领域 / 更多。AppBar 与嵌入式工具条共用同一份，
  /// 否则嵌进人物页时功能会少一半。
  List<Widget> _actions(BuildContext context, SessionRuntime runtime) {
    return [
      if (widget.onHistory != null)
        IconButton(onPressed: widget.onHistory, icon: const Icon(Icons.history), tooltip: '历史会话'),
      IconButton(onPressed: () => _pickModel(context), icon: const Icon(Icons.tune), tooltip: '模型'),
      IconButton(
        onPressed: () => showExpertsSheet(
          context,
          controller: widget.controller,
          sessionId: widget.sessionId,
        ),
        icon: Badge(
          isLabelVisible: (runtime.experts?.isNotEmpty ?? false),
          label: Text('${runtime.experts?.length ?? 0}'),
          child: const Icon(Icons.bookmarks_outlined),
        ),
        tooltip: runtime.experts?.isNotEmpty == true
            ? '领域：${runtime.experts!.join('、')}'
            : '领域',
      ),
      PopupMenuButton<String>(
        onSelected: (value) {
          if (value == 'compact') _compact();
          if (value == 'attach') {
            widget.controller.setAttachDocument(!widget.controller.attachDocument);
          }
          if (value == 'image') _pickImage();
        },
        itemBuilder: (context) => [
          const PopupMenuItem(value: 'image', child: Text('从相册添加图片')),
          const PopupMenuItem(value: 'compact', child: Text('压缩')),
          PopupMenuItem(
            value: 'attach',
            child: Text(widget.controller.attachDocument ? '关闭附带当前文档' : '附带当前文档'),
          ),
        ],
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
          final hits = await widget.controller.searchCommands(command?.group(1) ?? '');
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
    widget.controller.addDraftImage(ChatImage(url: 'data:$mime;base64,${base64Encode(bytes)}'));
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
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, rounds.text.trim()), child: const Text('压缩')),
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
    if (message.role != 'user' || message.id.startsWith('local-') || message.id.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('从此重开'),
        content: const Text('这条消息之后的内容会被删掉。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('重开')),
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
      builder: (context) {
        return ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final provider = widget.controller.draftProvider;
            final model = config.findModel(provider, widget.controller.draftModel);
            return SafeArea(
              child: ListView(
                children: [
                  for (final id in config.availableProviders)
                    ListTile(
                      title: Text(id),
                      selected: id == provider,
                      onTap: () => widget.controller.chooseProvider(id),
                    ),
                  const Divider(),
                  for (final item in config.modelsFor(provider))
                    ListTile(
                      title: Text(item.label),
                      selected: item.id == widget.controller.draftModel,
                      onTap: () => widget.controller.chooseModel(item.id),
                    ),
                  const Divider(),
                  for (final item in model?.thinking ?? const <ThinkingChoice>[])
                    ListTile(
                      title: Text(item.label),
                      selected: item.id == widget.controller.draftThinking,
                      onTap: () => widget.controller.chooseThinking(item.id),
                    ),
                ],
              ),
            );
          },
        );
      },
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
            TextButton(onPressed: () => controller.machine.respondPermission(false), child: const Text('拒绝')),
            FilledButton(onPressed: () => controller.machine.respondPermission(true), child: const Text('允许')),
          ],
        ),
      ),
    );
  }
}

class _MessageTile extends StatelessWidget {
  const _MessageTile({required this.controller, required this.message, required this.onRestart});
  final AppController controller;
  final DisplayMessage message;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final mine = message.role == 'user';
    final showProcess = controller.showProcess;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: mine && !message.id.startsWith('local-') && message.id.isNotEmpty ? onRestart : null,
        child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.86),
        decoration: BoxDecoration(
          color: mine
              ? Theme.of(context).colorScheme.primaryContainer
              : Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showProcess && message.reasoning.isNotEmpty) ...[
              Text('推理', style: Theme.of(context).textTheme.labelMedium),
              Text(message.reasoning),
              const SizedBox(height: 8),
            ],
            if (showProcess)
              for (final tool in message.tools) ...[
              Text(tool.name, style: Theme.of(context).textTheme.labelMedium),
              Text(tool.arguments),
              if (tool.result != null)
                Text(tool.result!, style: TextStyle(color: tool.isError ? Theme.of(context).colorScheme.error : null)),
              const SizedBox(height: 8),
            ],
            for (final image in message.images)
              _ChatImage(controller: controller, image: image),
            if (message.text.isNotEmpty)
              mine ? Text(message.text) : MarkdownBody(data: message.text, selectable: true),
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
    if (image.inline) return Image.network(image.url, height: 180, fit: BoxFit.contain);
    final path = image.path;
    if (path == null || path.isEmpty) return const Text('图片');
    return FutureBuilder<Uint8List>(
      future: controller.api.getBytes(
        apiUri(controller.baseUrl, '/api/image', {'path': path}),
        token: controller.token,
      ),
      builder: (context, snapshot) {
        if (snapshot.hasData) return Image.memory(snapshot.data!, height: 180, fit: BoxFit.contain);
        if (snapshot.hasError) return const Text('图片加载失败');
        return const SizedBox(height: 48, child: Center(child: CircularProgressIndicator()));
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
    return Container(
      width: double.infinity,
      color: Theme.of(context).colorScheme.errorContainer,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Expanded(child: Text(text)),
          IconButton(onPressed: onClose, icon: const Icon(Icons.close)),
        ],
      ),
    );
  }
}
