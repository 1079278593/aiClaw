import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import 'ai_theme.dart';
import 'chat_page.dart';
import 'document_browser.dart';
import 'document_reader.dart';
import 'more_page.dart';
import 'people_list_page.dart';
import 'person_page.dart';
import 'reflections_list_page.dart';
import 'session_list_page.dart';
import 'widgets/ai_states.dart';

const _handleWidth = 16.0;
const _minDocWidth = 140.0;
const _maxDocWidth = 480.0;
const _minChatWidth = 200.0;
const _maxChatWidth = 640.0;
const _minReaderWidth = 240.0;
const _minSideWidth = 160.0;

/// 三栏的默认宽度。`initState` 的初值和「双击复位」都读这里，
/// 不写两遍数字。
const _defaultDocWidth = 280.0;
const _defaultChatWidth = 420.0;
const _defaultSideWidth = 300.0;

/// 两栏之间的拖拽分隔条。
///
/// 三件事：
/// 1. 拖动改宽度（原来的行为）；
/// 2. **双击回到默认宽度**——拖窄了、拖歪了，没有别的办法恢复，
///    只能去清 SharedPreferences；
/// 3. 有鼠标时（iPad 接键盘 / 桌面调试）把手本身要能看出「这里可以拖」，
///    以前只有 1px 线和一个小方块，不把鼠标移上去完全看不出来。
class _ColumnHandle extends StatefulWidget {
  const _ColumnHandle({
    required this.onDrag,
    required this.onDragEnd,
    required this.onReset,
  });

  final ValueChanged<double> onDrag;
  final VoidCallback onDragEnd;

  /// 双击恢复到默认宽度。默认宽度由调用方决定（三栏各有各的默认值）。
  final VoidCallback onReset;

  @override
  State<_ColumnHandle> createState() => _ColumnHandleState();
}

class _ColumnHandleState extends State<_ColumnHandle> {
  var _hovering = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 分割线很浅；悬停时换成主色，明确「这条线是可以操作的」。
    final line = _hovering ? scheme.primary : scheme.outlineVariant;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: (details) => widget.onDrag(details.delta.dx),
      onHorizontalDragEnd: (_) => widget.onDragEnd(),
      onDoubleTap: widget.onReset,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: SizedBox(
          width: _handleWidth,
          // 不用 Tooltip：它有 waitDuration 定时器，在没有指针的测试和
          // 触屏环境下会留下挂起的 Timer。悬停变长变色已经说明「可以拖」，
          // 恢复默认这条提示也不需要常驻。
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned(
                top: 0,
                bottom: 0,
                left: (_handleWidth - 1) / 2,
                width: 1,
                child: ColoredBox(color: line),
              ),
              Center(
                // 不用 AnimatedContainer：它在销毁时会留一个未完成的动画
                // 定时器（测试里直接抛 `Timer is still pending`）。这处过渡
                // 只有桌面端悬停才看得到，不值得为它付这个代价。
                child: SizedBox(
                  width: 10,
                  // 悬停时把抓手拉长一点，配合变色的线，才有「可以拖」的反馈。
                  height: _hovering ? 48 : 36,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      borderRadius: BorderRadius.circular(AiRadius.small),
                      border: Border.all(color: line),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ShellPage extends StatefulWidget {
  const ShellPage({super.key, required this.controller});
  final AppController controller;

  @override
  State<ShellPage> createState() => _ShellPageState();
}

class _ShellPageState extends State<ShellPage> {
  var _tab = 0;
  var _sidebar = 0;
  /// 左栏面板：docs | people | reflections（只切显示，不换会话）
  var _panel = 'docs';
  String? _personId;
  var _personName = '';
  PersonConsult? _consult;
  double _docWidth = _defaultDocWidth;
  double _chatWidth = _defaultChatWidth;
  double _sideWidth = _defaultSideWidth;

  @override
  void initState() {
    super.initState();
    _restore();
    _loadWidths();
  }

  Future<void> _loadWidths() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _docWidth = prefs.getDouble('ipad-doc-width') ?? _docWidth;
        _chatWidth = prefs.getDouble('ipad-chat-width') ?? _chatWidth;
        _sideWidth = prefs.getDouble('ipad-side-width') ?? _sideWidth;
      });
    } catch (_) {}
  }

  /// 双击分隔条：改回默认宽度并落盘。
  ///
  /// 只重置被双击的那一栏，不是「全部恢复默认」——用户可能只是想把这个
  /// 拖歪的调回来，不想顺带丢掉自己调好的另一栏。
  void _resetWidth(VoidCallback apply) {
    setState(apply);
    _saveWidths();
  }

  Future<void> _saveWidths() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('ipad-doc-width', _docWidth);
    await prefs.setDouble('ipad-chat-width', _chatWidth);
    await prefs.setDouble('ipad-side-width', _sideWidth);
  }

  Future<void> _restore() async {
    try {
      await widget.controller.refreshSessions();
      final lastId = await widget.controller.lastActiveSessionId();
      if (!mounted || lastId == null) return;
      final exists = widget.controller.sessions.any((session) => session.id == lastId);
      if (exists && widget.controller.machine.currentSessionId == null) {
        widget.controller.openSession(lastId);
      }
    } on ApiException {
      // 会话页自己展示错误。
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!isTablet(context)) return _phone();
    if (isWideTablet(context)) return _wide();
    return _portrait();
  }

  Widget _phone() {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          SessionListPage(controller: widget.controller),
          PeopleListPage(controller: widget.controller),
          ReflectionsListPage(controller: widget.controller),
          DocumentsPage(controller: widget.controller),
          MorePage(controller: widget.controller),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) => setState(() => _tab = index),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.chat_bubble_outline), label: '聊天'),
          NavigationDestination(icon: Icon(Icons.contacts_outlined), label: '人物'),
          NavigationDestination(icon: Icon(Icons.menu_book_outlined), label: '心得'),
          NavigationDestination(icon: Icon(Icons.folder_outlined), label: '文档'),
          NavigationDestination(icon: Icon(Icons.more_horiz), label: '更多'),
        ],
      ),
    );
  }

  Widget _portrait() {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final side = _sideWidth.clamp(_minSideWidth, (constraints.maxWidth * 0.5).clamp(_minSideWidth, 460.0)).toDouble();
            return Column(
              children: [
                _panelSwitch(),
                Expanded(
                  child: _panel == 'people'
                      ? Row(
                          children: [
                            SizedBox(width: side, child: _peopleList(embedded: true)),
                            _ColumnHandle(
                              onDrag: (dx) => setState(() => _sideWidth = side + dx),
                              onDragEnd: _saveWidths,
                              onReset: () => _resetWidth(() => _sideWidth = _defaultSideWidth),
                            ),
                            Expanded(child: _personOrPrompt()),
                          ],
                        )
                      : _panel == 'reflections'
                          ? ReflectionsListPage(controller: widget.controller)
                          : Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(width: side, child: _portraitSidebar()),
                                _ColumnHandle(
                                  onDrag: (dx) => setState(() => _sideWidth = side + dx),
                                  onDragEnd: _saveWidths,
                                  onReset: () => _resetWidth(() => _sideWidth = _defaultSideWidth),
                                ),
                                Expanded(child: _sidebar == 0 ? _chatOrEmpty() : DocumentReaderPage(controller: widget.controller, embedded: true)),
                              ],
                            ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _portraitSidebar() {
    return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, 0),
                    child: SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<int>(
                        segments: const [
                          ButtonSegment(value: 0, label: Text('会话')),
                          ButtonSegment(value: 1, label: Text('文档')),
                        ],
                        showSelectedIcon: false,
                        selected: {_sidebar},
                        onSelectionChanged: (value) => setState(() => _sidebar = value.first),
                      ),
                    ),
                  ),
                  Expanded(child: _sidebar == 0 ? _sessionSidebar(push: false) : _docSidebar()),
                  ListTile(
                    leading: const Icon(Icons.tune, size: 20),
                    title: const Text('更多'),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => MorePage(controller: widget.controller),
                    )),
                  ),
                ],
    );
  }

  Widget _wide() {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            const handle = _handleWidth;
            const minMiddle = _minReaderWidth;
            final total = constraints.maxWidth;
            final maxDoc = (total - _minChatWidth - handle * 2 - minMiddle).clamp(_minDocWidth, _maxDocWidth).toDouble();
            final doc = _docWidth.clamp(_minDocWidth, maxDoc).toDouble();
            final maxChat = (total - doc - handle * 2 - minMiddle).clamp(_minChatWidth, _maxChatWidth).toDouble();
            final chat = _chatWidth.clamp(_minChatWidth, maxChat).toDouble();
            return Column(
              children: [
                _panelSwitch(),
                Expanded(
                  child: _panel == 'people'
                      ? _peopleWide(total)
                      : _panel == 'reflections'
                          ? ReflectionsListPage(controller: widget.controller)
                          : Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(width: doc, child: _docSidebar(footer: true)),
                                _ColumnHandle(
                                  onDrag: (dx) => setState(() => _docWidth = doc + dx),
                                  onDragEnd: _saveWidths,
                                  onReset: () => _resetWidth(() => _docWidth = _defaultDocWidth),
                                ),
                                Expanded(child: DocumentReaderPage(controller: widget.controller, embedded: true)),
                                _ColumnHandle(
                                  onDrag: (dx) => setState(() => _chatWidth = chat - dx),
                                  onDragEnd: _saveWidths,
                                  onReset: () => _resetWidth(() => _chatWidth = _defaultChatWidth),
                                ),
                                SizedBox(width: chat, child: _chatOrEmpty(showHistory: true)),
                              ],
                            ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _panelSwitch() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, 0),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'docs', label: Text('文档')),
            ButtonSegment(value: 'people', label: Text('人物')),
            ButtonSegment(value: 'reflections', label: Text('心得')),
          ],
          showSelectedIcon: false,
          selected: {_panel},
          onSelectionChanged: (value) => setState(() => _panel = value.first),
        ),
      ),
    );
  }

  Widget _peopleList({required bool embedded}) {
    return PeopleListPage(
      controller: widget.controller,
      embedded: embedded,
      onOpen: (person) => setState(() {
        _personId = person.id;
        _personName = person.name;
      }),
    );
  }

  Widget _personOrPrompt() {
    final id = _personId;
    if (id == null) {
      return const AiEmptyState(
        icon: Icons.contacts_outlined,
        title: '选一个人',
        detail: '左边列着所有人物，点开可以看档案、摘要和原文。',
      );
    }
    return PersonPage(
      key: ValueKey(id),
      controller: widget.controller,
      personId: id,
      initialName: _personName,
      embedded: true,
      includeConsult: !isWideTablet(context),
      onConsultChanged: (consult) {
        if (_consult?.canOrganize == consult.canOrganize && _consult?.name == consult.name && _consult?.previewPath == consult.previewPath && _consult?.selectedText == consult.selectedText) return;
        setState(() => _consult = consult);
      },
    );
  }

  Widget _peopleWide(double total) {
    const handle = _handleWidth;
    final maxSide = (total * 0.34).clamp(_minSideWidth, 420.0).toDouble();
    final side = _sideWidth.clamp(_minSideWidth, maxSide).toDouble();
    final maxChat = (total - side - handle * 2 - _minReaderWidth).clamp(_minChatWidth, _maxChatWidth).toDouble();
    final chat = _chatWidth.clamp(_minChatWidth, maxChat).toDouble();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: side, child: _peopleList(embedded: true)),
        _ColumnHandle(
          onDrag: (dx) => setState(() => _sideWidth = side + dx),
          onDragEnd: _saveWidths,
          onReset: () => _resetWidth(() => _sideWidth = _defaultSideWidth),
        ),
        Expanded(child: _personOrPrompt()),
        _ColumnHandle(
          onDrag: (dx) => setState(() => _chatWidth = chat - dx),
          onDragEnd: _saveWidths,
          onReset: () => _resetWidth(() => _chatWidth = _defaultChatWidth),
        ),
        SizedBox(width: chat, child: _chatOrEmpty(showHistory: true, consult: _consult)),
      ],
    );
  }

  Widget _docSidebar({bool footer = false}) {
    return Column(
      children: [
        Expanded(
          child: DocumentBrowser(
            controller: widget.controller,
            onOpen: (path) async {
              final opened = await widget.controller.openDocumentAt(path);
              if (!mounted || opened) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(widget.controller.documentNotice ?? '打不开')),
              );
            },
          ),
        ),
        if (footer)
          ListTile(
            leading: const Icon(Icons.tune, size: 20),
            title: const Text('更多'),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => MorePage(controller: widget.controller),
            )),
          ),
      ],
    );
  }

  Widget _sessionSidebar({required bool push}) {
    return SessionListPage(controller: widget.controller, pushChat: push, restoreLast: false);
  }

  Widget _chatOrEmpty({bool showHistory = false, PersonConsult? consult}) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final id = widget.controller.machine.currentSessionId;
        if (id == null) {
          // 宽屏右栏是这个人的对话位：还没有对话时给出新建入口，
          // 不再自动建一条（那样一选人就多一份空会话）。
          if (consult != null) {
            return AiEmptyState(
              icon: Icons.forum_outlined,
              title: '还没有和 ${consult.name} 的对话',
              detail: '从这个人当前的档案开始聊。',
              action: FilledButton(
                onPressed: () async {
                  try {
                    final created = await widget.controller.createPersonSession(consult.personId);
                    if (created.id.isEmpty) return;
                    widget.controller.adoptPersonSession(created.id);
                  } on ApiException catch (error) {
                    if (error.unauthorized) return;
                  }
                },
                child: const Text('新建对话'),
              ),
            );
          }
          return AiEmptyState(
            icon: Icons.chat_bubble_outline,
            title: '还没有打开会话',
            detail: '从左边选一条，或者新开一段。',
            action: FilledButton(
              onPressed: () async {
                final created = await widget.controller.createSession();
                if (created.id.isNotEmpty) widget.controller.openSession(created.id);
              },
              child: const Text('新建对话'),
            ),
          );
        }
        return ChatPage(
          controller: widget.controller,
          sessionId: id,
          embedded: true,
          consult: consult,
          onHistory: showHistory ? _showHistory : null,
        );
      },
    );
  }

  Future<void> _showHistory() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        return FractionallySizedBox(
          heightFactor: 0.75,
          child: SessionListPage(controller: widget.controller, pushChat: false, restoreLast: false),
        );
      },
    );
  }
}
