import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:image_picker/image_picker.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import '../src/asr_client.dart';
import '../src/frontmatter.dart';
import 'ai_theme.dart';
import 'voice_input.dart';
import 'widgets/ai_dialogs.dart';
import 'widgets/ai_states.dart';
import 'chat_page.dart';
import 'image_crop_page.dart';
import 'image_viewer_page.dart';
import 'person_avatar.dart';
import 'person_drawer.dart';

/// 人物页的四块。
///
/// 页签按「原文 → 摘要 → 档案 → 对话」的顺序排：前三个是这个人的资料，
/// 最后一个是带着这些资料去问。名字对不上内容的那两个已经改过：
/// 「历史简报」→「摘要」，「咨询」→「对话」。
enum PersonPane { raw, digest, profile, consult }

/// 侧滑换页的识别器：只接**从右边缘起手**的那一指。
///
/// 这条热区原来属于「拉出右侧抽屉」（`drawerEdgeDragWidth: 56`），现在换成换页。
/// 不铺满整页是故意的：正文里横向拖一下是选词（原文 / 摘要 / 档案三页都开着
/// `SelectionArea`）、对话里还有横向的图片条，整页接管会把它们抢走。
/// 手从右边缘进来时意图很明确，也正好接上原来那个手势的记忆。
class _PaneSwipeRecognizer extends HorizontalDragGestureRecognizer {
  _PaneSwipeRecognizer({required this.screenWidth});

  /// 屏幕右边缘那一条的宽度。和原来拉抽屉的热区一致。
  static const edgeWidth = 56.0;

  final double screenWidth;

  @override
  bool isPointerAllowed(PointerEvent event) {
    if (event.position.dx < screenWidth - edgeWidth) return false;
    return super.isPointerAllowed(event);
  }
}

class PersonPage extends StatefulWidget {
  const PersonPage({
    super.key,
    required this.controller,
    required this.personId,
    required this.initialName,
    this.initialPane = PersonPane.profile,
    this.embedded = false,
    this.includeConsult = false,
    this.onConsultChanged,
  });

  final AppController controller;
  final String personId;
  final String initialName;
  final PersonPane initialPane;
  final bool embedded;
  final bool includeConsult;
  final ValueChanged<PersonConsult>? onConsultChanged;

  @override
  State<PersonPage> createState() => _PersonPageState();
}

class _RawEntry {
  _RawEntry.fromJson(Map<String, Object?> json)
    : id = '${json['id'] ?? ''}',
      at = '${json['at'] ?? ''}',
      kind = '${json['kind'] ?? ''}',
      speaker = json['speaker'] as String?,
      text = '${json['text'] ?? ''}';

  final String id;
  final String at;
  final String kind;
  final String? speaker;
  final String text;
}

/// 把这一轮识别接到听写开始前的文字后面，并把光标放在末尾，输入框才会跟着滚下去。
TextEditingValue speechFieldValue(String base, String recognized) {
  final text = recognized.isEmpty
      ? base
      : base.isEmpty
      ? recognized
      : '$base$recognized';
  return TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );
}

/// 档案里「基本信息」那几行是固定字段，界面按键值展示，不把整段 markdown 铺开。
const profileBasicKeys = ['称呼', '昵称', '简称', '关系', '如何认识', '身份或工作', '所在'];

class ProfileSection {
  const ProfileSection(this.title, this.body);
  final String title;
  final String body;
}

class ParsedProfile {
  const ParsedProfile({required this.basics, required this.sections});

  /// 「基本信息」里非空的键值。空字段不进这里，阅读时不占一行。
  final Map<String, String> basics;

  /// 基本信息之外的栏目，按原文顺序。
  final List<ProfileSection> sections;
}

/// 把 `profile.md` 拆成可展示的结构。
///
/// 只认 `## 标题` 和「基本信息」里的 `- 键：值`。其它栏目整段保留，
/// 保存时仍写回完整 markdown，不在这里重组文件。
ParsedProfile parsePersonProfile(String markdown) {
  final body = markdown.replaceFirst(
    RegExp(r'^\uFEFF?---\r?\n[\s\S]*?\r?\n---\r?\n?'),
    '',
  );
  final basics = <String, String>{};
  final sections = <ProfileSection>[];
  final chunks = body.split(RegExp(r'(?=^## )', multiLine: true));
  for (final chunk in chunks) {
    final match = RegExp(r'^##\s+(.+)\s*$', multiLine: true).firstMatch(chunk);
    if (match == null) continue;
    final title = match.group(1)!.trim();
    final rest = chunk.substring(match.end).trim();
    if (title == '基本信息') {
      for (final line in rest.split('\n')) {
        final item = RegExp(r'^-\s*([^：:]+)[：:]\s*(.*)$').firstMatch(line.trim());
        if (item == null) continue;
        final value = item.group(2)!.trim();
        if (value.isEmpty) continue;
        basics[item.group(1)!.trim()] = value;
      }
      continue;
    }
    sections.add(ProfileSection(title, rest));
  }
  return ParsedProfile(basics: basics, sections: sections);
}

bool profileSectionEmpty(String body) {
  final text = body.trim();
  return text.isEmpty || text == '无';
}
void revealSpeechTail(ScrollController scroll) {
  if (!scroll.hasClients) return;
  final position = scroll.position;
  if (position.maxScrollExtent <= position.pixels) return;
  position.jumpTo(position.maxScrollExtent);
}

/// iOS 给的是分贝，安静时远小于 0。Android 的响度大约在 -2 到 10。
double speechLevel(double level) {
  if (level.isNaN || level.isInfinite) return 0;
  final normalized = level < -2 ? (level + 50) / 50 : (level + 2) / 12;
  if (normalized.isNaN || normalized.isInfinite) return 0;
  return normalized.clamp(0, 1);
}

class _PersonPageState extends State<PersonPage>
    with TickerProviderStateMixin {
  final _input = TextEditingController();
  final _inputScroll = ScrollController();
  final _inputFocus = FocusNode();
  final _profileEditor = TextEditingController();
  final _profileFocus = FocusNode();
  final _soundLevel = ValueNotifier<double>(0);
  late final AnimationController _pulse;
  /// 按住说话的录音会话。人页只用来识别，录到的音频不长期保存。
  final _voice = VoiceRecorder();
  Timer? _voiceTicker;
  /// 识别中：输入框内显示三点。
  var _transcribing = false;
  /// 识别失败的原因，非空时输入框下方显示重试。
  String? _transcribeError;
  /// 失败时服务端留着的音频 id。
  String? _transcribeClipId;
  /// 这次录音要接在哪个已有文本后面。
  var _voiceBase = '';
  var _pane = PersonPane.profile;
  var _name = '';
  var _nicknames = <String>[];
  var _shortNames = <String>[];
  String? _relation;
  String? _location;
  String? _role;
  /// 生日与联系方式：和关系、所在同一层，都是「基本信息」槽位。
  String? _birthday;
  String? _contact;
  var _facts = <PersonFactRow>[];
  /// 这个人与别人的直接关系。读写都走 `/api/people/:id/links`，不进档案表单。
  var _links = <PersonLinkRef>[];
  /// 关系区是否装载完成。没装载就提交会把服务端那一行覆盖成空，所以保存要等它。
  var _linksLoaded = false;
  /// 编辑关系时的临时行：对方 id + 类型 + 说明。
  var _editLinks = <({String personId, String type, TextEditingController note})>[];
  /// 内存里还没有的那个人的名字。选人时只知道 id，显示名字要等下次 `_load`，
  /// 中间这段时间用它兜住，避免编辑区里出现一串 id。
  final _peerNames = <String, String>{};
  String? _avatarPath;
  var _photos = <PersonPhotoRef>[];
  var _profile = '';
  var _digest = '';
  /// `current.md` 的正文。它每轮都注入进模型，也该让人看得见。
  var _current = '';
  String? _organizedAt;
  var _entries = <_RawEntry>[];
  var _hasMore = false;
  var _saving = false;
  /// 档案正文相对已保存内容有没有改动。用来决定「保存」「取消」要不要出现，
  /// 也用来在切页 / 关抽屉前提示。只比文本，不做撤销栈。
  var _profileDirty = false;
  /// 档案按字段编辑。阅读时是标签+正文，点「编辑」后同一位置变成输入。
  var _editingProfile = false;
  TextEditingController? _editRelation;
  TextEditingController? _editLocation;
  TextEditingController? _editRole;
  TextEditingController? _editBirthday;
  TextEditingController? _editContact;
  TextEditingController? _editNick;
  TextEditingController? _editShort;
  TextEditingController? _editHowMet;
  List<TextEditingController>? _editSections;
  List<(TextEditingController, TextEditingController)>? _editFacts;
  /// 档案输入框是否聚焦。聚焦时才需要「收起键盘」这个出口。
  var _profileFocused = false;
  var _listening = false;
  /// 手指还按在输入框上（长按说话进行中）。
  var _voiceHolding = false;
  var _closed = false;
  String? _error;
  String? _selectedText;
  String? _selectedPath;
  var _organizePending = false;
  var _wasStreaming = false;
  // 后台整理是否在跑（服务端 `organizing`）。跑着时摘要与当前判断都是旧的。
  var _organizing = false;
  // 上次整理的结局，来自 `person.lastOrganize`。
  Map<String, Object?>? _lastOrganize;
  Timer? _organizePoll;
  String? _chatId;
  List<SessionSummary> _chats = [];
  /// 最近一次从运行时同步过来的对话标题，避免每帧都 rebuild。
  String? _liveTitle;
  /// 抽屉要在 AppBar 的回调里打开，而 `State.context` 位于 Scaffold 之上，
  /// 拿不到它的 `ScaffoldState`，只能自己留一个 key。
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _mediaTick = ValueNotifier<int>(0);

  PersonDraft get _draft => widget.controller.draftForPerson(widget.personId);

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    // 侧滑的收尾动画：拖动只累积位移，松手后由它把内容推走 / 拉回。
    _swipeSettle = AnimationController(vsync: this)
      ..addListener(() {
        if (!mounted) return;
        final t = Curves.easeOut.transform(_swipeSettle.value);
        setState(() => _swipeDx = _settleFrom + (_settleTo - _settleFrom) * t);
      })
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        final done = _onSettleDone;
        _onSettleDone = null;
        if (done == null) {
          // 没有后续动作（弹回原位）：动画结束就把轨道收掉，切回单屏。
          if (mounted) setState(() => _railArmed = false);
          return;
        }
        done();
      });
    _name = widget.initialName;
    _pane = widget.initialPane;
    _input.text = _draft.text;
    _input.addListener(_rememberDraft);
    // 输入阶段会切换提示文案和「能不能长按说话」，焦点与文字变化都要重建。
    _inputFocus.addListener(_onInputFocusChanged);
    _profileEditor.addListener(_onProfileChanged);
    _profileFocus.addListener(_onProfileFocusChanged);
    widget.controller.addListener(_onController);
    _load();
    // 只列出这个人已有的对话，不再顺手建一条：以前一进页面就出现「分析」，
    // 人还没问过就先多一份空会话。新建放到滑出的列表里。
    _loadChats();
  }

  @override
  void dispose() {
    _closed = true;
    _organizePoll?.cancel();
    _voiceTicker?.cancel();
    widget.controller.leavePersonChat();
    _pulse.dispose();
    _swipeSettle.dispose();
    _soundLevel.dispose();
    _inputScroll.dispose();
    _inputFocus.removeListener(_onInputFocusChanged);
    _inputFocus.dispose();
    _profileFocus.dispose();
    unawaited(_voice.dispose());
    widget.controller.removeListener(_onController);
    _input.dispose();
    _profileEditor.dispose();
    _disposeFieldEditors();
    _mediaTick.dispose();
    super.dispose();
  }

  void _rememberDraft() {
    if (_transcribing) return;
    _draft.text = _input.text;
    // 输入框「有没有字」决定两件事：提示层在不在、选择能力开不开。
    // `_rememberDraft` 是这个输入框唯一常驻的文字监听，顺手在这里重建。
    if (mounted) setState(() {});
  }

  void _onInputFocusChanged() {
    if (mounted) setState(() {});
  }

  /// 档案正文一变就重算「是否已改」。只有真的和已保存的不一样才亮出保存/取消。
  void _onProfileChanged() {
    final dirty = _profileEditor.text != _profile;
    if (dirty != _profileDirty) setState(() => _profileDirty = dirty);
  }

  /// 放弃改动：原文搬回去，键盘收起。这是「取消」，不是「还原成刚打开时的样子」以外的任何操作。
  void _cancelProfileEdit() {
    _disposeFieldEditors();
    _profileDirty = false;
    setState(() => _editingProfile = false);
  }

  void _disposeFieldEditors() {
    _disposeLinkEditors();
    _editRelation?.dispose();
    _editLocation?.dispose();
    _editRole?.dispose();
    _editBirthday?.dispose();
    _editContact?.dispose();
    _editNick?.dispose();
    _editShort?.dispose();
    _editHowMet?.dispose();
    for (final controller in _editSections ?? const <TextEditingController>[]) {
      controller.dispose();
    }
    for (final row in _editFacts ?? const <(TextEditingController, TextEditingController)>[]) {
      row.$1.dispose();
      row.$2.dispose();
    }
    _editRelation = null;
    _editLocation = null;
    _editRole = null;
    _editBirthday = null;
    _editContact = null;
    _editNick = null;
    _editShort = null;
    _editHowMet = null;
    _editSections = null;
    _editFacts = null;
  }

  void _listenField(TextEditingController controller) {
    controller.addListener(() {
      if (mounted) setState(() {});
    });
  }

  // ---- 直接关系 ----

  void _disposeLinkEditors() {
    for (final row in _editLinks) {
      row.note.dispose();
    }
    _editLinks = [];
  }

  /// 编辑态的行来源：已保存的那些 + 本次新增的。
  void _beginLinkEdit() {
    _disposeLinkEditors();
    _editLinks = [
      for (final link in _links)
        (
          personId: link.personId,
          type: link.type.isEmpty ? personLinkTypes[2] : link.type,
          note: TextEditingController(text: link.note),
        ),
    ];
    for (final row in _editLinks) {
      _listenField(row.note);
    }
  }

  /// 关系区相对已保存内容有没有改动。与档案字段分开算：两者走不同接口。
  bool get _linksDirty {
    if (!_editingProfile) return false;
    final saved = [
      for (final link in _links) '${link.personId}|${link.type}|${link.note}',
    ];
    final edited = [
      for (final row in _editLinks) '${row.personId}|${row.type}|${row.note.text.trim()}',
    ];
    return saved.join('\n') != edited.join('\n');
  }

  /// 保存关系：先落档案字段，再逐行 upsert，最后删掉被移除的行。
  ///
  /// 一行一行打，而不是提交整张表：两个人之间的边是共用的，另一边也可能同时在改，
  /// 整表替换会把对方刚写的那一行抹掉。
  Future<void> _saveLinks() async {
    final byId = {for (final link in _links) link.personId: link};
    final kept = <String>{};
    for (final row in _editLinks) {
      if (row.personId.trim().isEmpty) continue;
      kept.add(row.personId);
      final note = row.note.text.trim();
      final previous = byId[row.personId];
      if (previous != null && previous.type == row.type && previous.note == note) continue;
      await widget.controller.api.sendJson(
        'PUT',
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}/links'),
        token: widget.controller.token,
        body: {'personId': row.personId, 'relationType': row.type, 'note': note},
      );
    }
    for (final link in _links) {
      if (kept.contains(link.personId)) continue;
      await widget.controller.api.sendJson(
        'DELETE',
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}/links'),
        token: widget.controller.token,
        body: {'personId': link.personId},
      );
    }
  }

  /// 选一个人。只列已有人物，排除自己：关系两端都必须是已建档的 id。
  Future<({String id, String name, String relation})?> _pickLinkPerson() async {
    List<({String id, String name, String relation})> people;
    try {
      final data = await widget.controller.api.getJson(
        // 查询参数走 apiUri 的第三项：塞进 path 会被当成路径转义掉。
        apiUri(widget.controller.baseUrl, '/api/people', {'sort': 'name'}),
        token: widget.controller.token,
      );
      people = [
        for (final item in data['people'] is List ? data['people'] as List : const [])
          if (item is Map)
            (
              id: '${item['id'] ?? ''}',
              name: '${item['name'] ?? ''}'.trim(),
              relation: '${item['relation'] ?? ''}'.trim(),
            ),
      ].where((person) => person.id.isNotEmpty).toList();
    } on ApiException catch (error) {
      if (mounted) showApiError(context, error);
      return null;
    }
    final taken = {for (final row in _editLinks) row.personId};
    final candidates = [
      for (final person in people)
        if (person.id != widget.personId && !taken.contains(person.id)) person,
    ];
    if (!mounted) return null;
    if (candidates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('没有可添加的人')));
      return null;
    }
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final person in candidates)
              ListTile(
                title: Text(person.name.isEmpty ? person.id : person.name),
                subtitle: person.relation.isEmpty ? null : Text(person.relation),
                onTap: () => Navigator.pop(context, person.id),
              ),
          ],
        ),
      ),
    );
    if (picked == null) return null;
    for (final person in candidates) {
      if (person.id == picked) {
        // 编辑区要在下一次 `_load` 之前就能显示名字。
        _peerNames[person.id] = person.name;
        return person;
      }
    }
    return (id: picked, name: '', relation: '');
  }

  Future<void> _addLinkRow() async {
    final person = await _pickLinkPerson();
    if (person == null || !mounted) return;
    setState(() {
      final note = TextEditingController();
      _listenField(note);
      _editLinks.add((personId: person.id, type: personLinkTypes[2], note: note));
    });
  }

  void _removeLinkRow(int index) {
    if (index < 0 || index >= _editLinks.length) return;
    setState(() {
      _editLinks[index].note.dispose();
      _editLinks.removeAt(index);
    });
  }

  void _beginFieldEdit() {
    final parsed = parsePersonProfile(_profile);
    _disposeFieldEditors();
    _editRelation = TextEditingController(text: _relation ?? '');
    _editLocation = TextEditingController(text: _location ?? '');
    _editRole = TextEditingController(text: _role ?? '');
    _editBirthday = TextEditingController(text: _birthday ?? '');
    _editContact = TextEditingController(text: _contact ?? '');
    _editNick = TextEditingController(text: _nicknames.join('、'));
    _editShort = TextEditingController(text: _shortNames.join('、'));
    _editHowMet = TextEditingController(text: parsed.basics['如何认识'] ?? '');
    _editSections = [for (final section in parsed.sections) TextEditingController(text: section.body)];
    _editFacts = [
      for (final fact in _facts) (TextEditingController(text: fact.key), TextEditingController(text: fact.value)),
    ];
    for (final controller in [_editRelation!, _editLocation!, _editRole!, _editBirthday!, _editContact!, _editNick!, _editShort!, _editHowMet!, ..._editSections!]) {
      _listenField(controller);
    }
    for (final row in _editFacts ?? const <(TextEditingController, TextEditingController)>[]) {
      _listenField(row.$1);
      _listenField(row.$2);
    }
    _beginLinkEdit();
    setState(() => _editingProfile = true);
  }

  bool get _fieldsDirty {
    if (!_editingProfile) return false;
    if (_linksDirty) return true;
    final parsed = parsePersonProfile(_profile);
    if ((_editRelation?.text.trim() ?? '') != (_relation ?? '')) return true;
    if ((_editLocation?.text.trim() ?? '') != (_location ?? '')) return true;
    if ((_editRole?.text.trim() ?? '') != (_role ?? '')) return true;
    if ((_editBirthday?.text.trim() ?? '') != (_birthday ?? '')) return true;
    if ((_editContact?.text.trim() ?? '') != (_contact ?? '')) return true;
    if ((_editNick?.text.trim() ?? '') != _nicknames.join('、')) return true;
    if ((_editShort?.text.trim() ?? '') != _shortNames.join('、')) return true;
    if ((_editHowMet?.text.trim() ?? '') != (parsed.basics['如何认识'] ?? '')) return true;
    final sections = parsed.sections;
    final editors = _editSections ?? const <TextEditingController>[];
    if (editors.length != sections.length) return true;
    for (var i = 0; i < sections.length; i++) {
      if (editors[i].text != sections[i].body) return true;
    }
    final facts = _editFacts ?? const <(TextEditingController, TextEditingController)>[];
    if (facts.length != _facts.length) return true;
    for (var i = 0; i < facts.length; i++) {
      if (facts[i].$1.text.trim() != _facts[i].key || facts[i].$2.text.trim() != _facts[i].value) return true;
    }
    return false;
  }

  /// 把表单改动落回档案文本。
  ///
  /// 表单改的就是档案，所以这里只是让本地预览立刻一致，免得人改完看着还是旧值。
  /// 服务端收到 PATCH 后重渲染同一段，两边写的是同一份文件、同一段。
  String _profileWithFieldEdits() {
    final parsed = parsePersonProfile(_profile);
    final how = _editHowMet?.text.trim() ?? '';
    var markdown = _profile;
    final basic = RegExp(r'(^##\s+基本信息\s*$)([\s\S]*?)(?=^## |\z)', multiLine: true);
    final match = basic.firstMatch(markdown);
    if (match != null) {
      final lines = <String>[
        '## 基本信息',
        '- 称呼：$_name',
        '- 昵称：${_splitList(_editNick?.text)}',
        '- 简称：${_splitList(_editShort?.text)}',
        '- 关系：${_editRelation?.text.trim() ?? ''}',
        '- 如何认识：$how',
        '- 身份或工作：${_editRole?.text.trim() ?? ''}',
        '- 所在：${_editLocation?.text.trim() ?? ''}',
        '- 生日：${_editBirthday?.text.trim() ?? ''}',
        '- 联系方式：${_editContact?.text.trim() ?? ''}',
      ];
      for (final row in _editFacts ?? const <(TextEditingController, TextEditingController)>[]) {
        final key = row.$1.text.trim();
        final value = row.$2.text.trim();
        if (key.isEmpty || value.isEmpty) continue;
        lines.add('- $key：$value');
      }
      markdown = markdown.replaceRange(match.start, match.end, '${lines.join('\n')}\n');
    }
    for (var i = 0; i < parsed.sections.length; i++) {
      final title = parsed.sections[i].title;
      final body = _editSections?[i].text ?? parsed.sections[i].body;
      final section = RegExp('(^##\\s+${RegExp.escape(title)}\\s*\$)([\\s\\S]*?)(?=^## |\\z)', multiLine: true);
      final found = section.firstMatch(markdown);
      if (found == null) continue;
      markdown = markdown.replaceRange(found.start, found.end, '## $title\n${body.trim()}\n');
    }
    return markdown;
  }

  static String _splitList(String? raw) {
    if (raw == null) return '';
    return [
      for (final part in raw.split('、'))
        if (part.trim().isNotEmpty) part.trim(),
    ].join('、');
  }

  Future<void> _saveFieldEdit() async {
    final facts = [
      for (final row in _editFacts ?? const <(TextEditingController, TextEditingController)>[])
        if (row.$1.text.trim().isNotEmpty && row.$2.text.trim().isNotEmpty)
          {'key': row.$1.text.trim(), 'value': row.$2.text.trim()},
    ];
    // 关系还没从服务端装载完就保存，等于用一张空表去覆盖对方那一行。
    if (_linksDirty && !_linksLoaded) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('关系还没装载完，稍后再保存')),
      );
      return;
    }
    try {
      await widget.controller.api.sendJson(
        'PATCH',
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}'),
        token: widget.controller.token,
        body: {
          'relation': _editRelation?.text.trim() ?? '',
          'location': _editLocation?.text.trim() ?? '',
          'role': _editRole?.text.trim() ?? '',
          'birthday': _editBirthday?.text.trim() ?? '',
          'contact': _editContact?.text.trim() ?? '',
          'nicknames': [
            for (final part in (_editNick?.text ?? '').split('、'))
              if (part.trim().isNotEmpty) part.trim(),
          ],
          // 简称以前只能改档案全文，表单里根本没有入口。它和昵称一样是
          // 人物标签的一部分（`personLabels` 用它认人），必须在同一处能改。
          'shortNames': [
            for (final part in (_editShort?.text ?? '').split('、'))
              if (part.trim().isNotEmpty) part.trim(),
          ],
          'facts': facts,
        },
      );
      if (_linksDirty) await _saveLinks();
      final nextProfile = _profileWithFieldEdits();
      if (nextProfile != _profile) {
        await _saveProfile(nextProfile);
      } else if (mounted) {
        _disposeFieldEditors();
        setState(() => _editingProfile = false);
        await _load();
      }
    } on ApiException catch (error) {
      if (mounted) showApiError(context, error);
    }
  }

  void _onProfileFocusChanged() {
    final focused = _profileFocus.hasFocus;
    if (focused != _profileFocused) setState(() => _profileFocused = focused);
  }

  void _onController() {
    final streaming = widget.controller.machine.current?.isStreaming == true;
    if (_organizePending && !streaming) {
      _organizePending = false;
      _load();
    }
    // 阶段 2：一轮分析结束后，这一轮的用户原话已经进了 entries.jsonl。
    if (_wasStreaming && !streaming) _load();
    _wasStreaming = streaming;
    _syncLiveTitle();
  }

  /// 把服务端就地推来的标题同步进本地会话列表和顶栏。
  ///
  /// 第一轮结束时服务端会起个名字，推一条 `sessionTitle`；不发这一笔的话，
  /// 顶栏和列表要等到下次拉接口才变，用户会看到「新对话」一直挂着。
  void _syncLiveTitle() {
    final id = _chatId;
    if (id == null) return;
    final live = widget.controller.machine.runtimeOf(id).title;
    if (live == null || live.isEmpty || live == _liveTitle) return;
    _liveTitle = live;
    if (!mounted) return;
    setState(() {
      _chats = [
        for (final session in _chats)
          if (session.id == id)
            SessionSummary(id: session.id, title: live, updatedAt: session.updatedAt)
          else
            session,
      ];
    });
  }

  Future<void> _load() async {
    try {
      await widget.controller.loadAutoOrganize();
      final detail = await widget.controller.api.getJson(
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}'),
        token: widget.controller.token,
      );
      final person = detail['person'];
      final page = await widget.controller.api.getJson(
        apiUri(
          widget.controller.baseUrl,
          '/api/people/${widget.personId}/entries',
        ),
        token: widget.controller.token,
      );
      if (!mounted) return;
      setState(() {
        if (person is Map) {
          _name = '${person['name'] ?? _name}';
          _nicknames = [
            for (final item in person['nicknames'] is List ? person['nicknames'] as List : const [])
              if (item is String && item.trim().isNotEmpty) item.trim(),
          ];
          _shortNames = [
            for (final item in person['shortNames'] is List ? person['shortNames'] as List : const [])
              if (item is String && item.trim().isNotEmpty) item.trim(),
          ];
          _relation = _optionalString(person['relation']);
          _location = _optionalString(person['location']);
          _role = _optionalString(person['role']);
          _birthday = _optionalString(person['birthday']);
          _contact = _optionalString(person['contact']);
          _facts = PersonFactRow.fromJson(person['facts']);
          _avatarPath = _optionalString(person['avatarPath']);
          _photos = [
            for (final item in person['photos'] is List ? person['photos'] as List : const [])
              if (item is Map) PersonPhotoRef.fromJson(Map<String, Object?>.from(item)),
          ];
          _organizedAt = person['organizedAt'] as String?;
          final last = person['lastOrganize'];
          _lastOrganize = last is Map ? Map<String, Object?>.from(last) : null;
        }
        _organizing = detail['organizing'] == true;
        // 关系是独立的一张表，不随档案 PATCH 走。装载失败时保持 `_linksLoaded`
        // 为 false，界面就不给保存，避免用空表覆盖掉服务端那一行。
        _links = PersonLinkRef.listFromJson(detail['links']);
        _linksLoaded = true;
        // 版本头不是内容：剥掉再显示。旧数据里模型抄回来的那份也一并清掉，
        // 否则摘要页顶部永远挂着一条分割线和 `schemaVersion: 1`。
        _profile = stripVersionHeaderNoise('${detail['profile'] ?? ''}');
        _digest = stripVersionHeaderNoise('${detail['digest'] ?? ''}');
        _current = stripVersionHeaderNoise('${detail['current'] ?? ''}');
        // 手里有没保存的改动时，别用服务端那份覆盖掉输入框：后台整理会在
        // 一轮对话结束后自动 _load，正在手写档案的人不该被静默清空。
        if (!_profileDirty && _profileEditor.text != _profile) {
          _profileEditor.text = _profile;
        }
        _profileDirty = _profileEditor.text != _profile;
        _entries = _readEntries(page['entries']);
        _hasMore = page['hasMore'] == true;
        _error = null;
      });
      _mediaTick.value++;
      // 后台整理才刚开始：此刻摘要与当前判断都是旧的，过一会儿再拉一次。
      if (_organizing) _scheduleOrganizePoll();
      _publish();
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    }
  }

  Future<void> _loadOlder() async {
    if (!_hasMore || _entries.isEmpty) return;
    final page = await widget.controller.api.getJson(
      apiUri(
        widget.controller.baseUrl,
        '/api/people/${widget.personId}/entries',
        {'before': _entries.first.id},
      ),
      token: widget.controller.token,
    );
    if (!mounted) return;
    setState(() {
      _entries = [..._readEntries(page['entries']), ..._entries];
      _hasMore = page['hasMore'] == true;
    });
  }

  List<_RawEntry> _readEntries(Object? raw) => [
    for (final item in raw is List ? raw : const [])
      if (item is Map) _RawEntry.fromJson(Map<String, Object?>.from(item)),
  ];

  bool get _canOrganize {
    if (_entries.isEmpty) return false;
    final cursor = _organizedAt;
    if (cursor == null || cursor.isEmpty) return true;
    return _entries.any((entry) => entry.at.compareTo(cursor) > 0);
  }

  bool get _organizeFailed => _lastOrganize?['status'] == 'failed';

  /// 后台整理是 `chatEnd` 之后才跑的，这一轮拉到的摘要和当前判断仍是旧的。
  /// 隔 1.5 秒再拉一次，服务端说跑完了就停。
  void _scheduleOrganizePoll() {
    _organizePoll?.cancel();
    _organizePoll = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted || _closed) return;
      _load();
    });
  }

  String _organizeStatusText() {
    if (_organizing) return '整理中…';
    final last = _lastOrganize;
    if (last == null) return '还没整理过';
    final at = DateTime.tryParse('${last['at'] ?? ''}')?.toLocal();
    final clock = at == null
        ? ''
        : ' ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    final message = '${last['message'] ?? ''}';
    return switch (last['status']) {
      'ok' => '整理于$clock',
      'failed' => '上次整理失败$clock${message.isEmpty ? '' : '：$message'}',
      _ => '上次跳过$clock${message.isEmpty ? '' : '：$message'}',
    };
  }

  PersonConsult _currentConsult() {
    final viewingRaw = _pane == PersonPane.raw;
    final viewingDigest = _pane == PersonPane.digest;
    final path = viewingRaw
        ? 'people/${widget.personId}/entries.jsonl'
        : viewingDigest
        ? 'people/${widget.personId}/digest.md'
        : _selectedText == null
        ? null
        : _selectedPath;
    return PersonConsult(
      personId: widget.personId,
      name: _name,
      canOrganize: _canOrganize,
      previewPath: path,
      selectedText: _selectedText,
    );
  }

  void _publish() => widget.onConsultChanged?.call(_currentConsult());

  Future<void> _send() async {
    if (_saving) return;
    if (_listening) await _endSpeech(commit: true);
    final text = _input.text;
    if (text.trim().isEmpty) return;
    setState(() => _saving = true);
    try {
      await widget.controller.api.sendJson(
        'POST',
        apiUri(
          widget.controller.baseUrl,
          '/api/people/${widget.personId}/entries',
        ),
        token: widget.controller.token,
        body: {
          'kind': _draft.note ? 'note' : 'line',
          'text': text,
          if (!_draft.note) 'speaker': _draft.mine ? 'me' : 'them',
        },
      );
      _input.clear();
      _draft.text = '';
      await _load();
    } on ApiException catch (error) {
      if (mounted) {
        showApiError(context, error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _listen() async {
    if (_listening) {
      await _endSpeech(commit: true);
      return;
    }
    if (_transcribing) return;
    _voiceBase = _input.text;
    _setListening(true);
    final started = await _voice.start();
    if (!started) {
      _setListening(false);
      if (mounted) {
        _voiceHolding = false;
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('需要麦克风权限')));
      }
      return;
    }
    // 松手前计时，浮层上要显示已经录了多久。
    _voiceTicker?.cancel();
    _voiceTicker = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!_closed && _listening) setState(() {});
    });
  }

  // ── 输入框长按说话 ────────────────────────────────────────
  //
  // 和聊天页同一套两段式：键盘没起来（空、无焦点）时长按是说话、轻点是唤键盘；
  // 键盘起来之后输入框回到普通输入框，光标可以拖动、可以改中间的字。
  //
  // 触发通道是 `VoiceHoldDetector`（`Listener` + 计时，不进竞技场）：
  // `TextField` 自带的长按识别器会赢下手势竞技场，包一层 `GestureDetector`
  // 在本机上是收不到回调的。这一页长按是为了记一条原话。

  /// 现在是否处在「长按说话」阶段：键盘没起、输入框空、没有在识别或保存。
  bool get _voiceAllowed =>
      !_inputFocus.hasFocus &&
      _input.text.isEmpty &&
      !_listening &&
      !_transcribing &&
      !_saving;

  void _onVoiceDown(Offset origin) {
    if (!_voiceAllowed) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _voiceHolding = true);
    // 录音和识别都走 `_listen` / `_endSpeech`，浮层只负责「按住中」的反馈。
    unawaited(_listen());
  }

  void _onVoiceUp() async {
    if (_listening) await _endSpeech(commit: true);
    if (mounted) setState(() => _voiceHolding = false);
  }

  void _onVoiceCancel() async {
    if (_listening) await _endSpeech(commit: false);
    if (mounted) setState(() => _voiceHolding = false);
  }

  /// 结束录音并走 FunASR 识别。
  ///
  /// 不再并行跑系统识别：两路结果会互相覆盖，而且系统识别对专有名词明显更差，
  /// 这一页是「原话记录」，宁可等一秒也要字对。
  Future<void> _endSpeech({required bool commit}) async {
    _voiceTicker?.cancel();
    final elapsed = _voice.elapsed;
    if (!_voice.isRecording) {
      _setListening(false);
      return;
    }
    if (!commit || isVoiceTooShort(elapsed)) {
      await _voice.cancel();
      if (!_closed) _setListening(false);
      return;
    }
    setState(() {
      _listening = false;
      _transcribing = true;
    });
    final bytes = await _voice.stop();
    if (!_closed && bytes != null) {
      await _applyTranscript(bytes);
    }
    if (!_closed) {
      setState(() {
        _transcribing = false;
        _transcribeError = null;
      });
    }
  }

  Future<void> _applyTranscript(Uint8List bytes) async {
    AsrOutcome outcome;
    try {
      outcome = await transcribeVoice(
        client: widget.controller.asr,
        baseUrl: widget.controller.baseUrl,
        token: widget.controller.token,
        bytes: bytes,
      );
    } on ApiException catch (error) {
      outcome = AsrOutcome(
        text: '',
        failure: AsrFailure(message: error.message, statusCode: error.statusCode),
      );
    } catch (error) {
      // 兜底：异常漏出去会让「正在识别」一直挂着，用户不知道发生了什么。
      outcome = AsrOutcome(
        text: '',
        failure: AsrFailure(message: '识别失败：$error', statusCode: 0),
      );
    }
    if (_closed) return;
    if (outcome.failure != null) {
      setState(() {
        _transcribing = false;
        _transcribeError = outcome.failure!.message;
        _transcribeClipId = outcome.failure!.clipId;
      });
      return;
    }
    // 静音/太短：什么都没有，安静收场，不弹错。
    if (outcome.isEmpty) {
      setState(() {
        _transcribing = false;
        _transcribeError = null;
      });
      return;
    }
    final next = appendTranscript(_voiceBase, outcome.text);
    _input.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _draft.text = next;
    _transcribeClipId = null;
    setState(() {
      _transcribing = false;
      _transcribeError = null;
    });
    // 人物页是「记录」：识别完直接存一条，不用再点发送。
    await _send();
  }

  /// 失败重试。服务端还留着那段音频，用户不用重说。
  Future<void> _retryTranscript() async {
    final clipId = _transcribeClipId;
    if (clipId == null) return;
    setState(() {
      _transcribing = true;
      _transcribeError = null;
    });
    AsrOutcome outcome;
    try {
      outcome = await widget.controller.asr.retry(
        widget.controller.baseUrl,
        token: widget.controller.token,
        clipId: clipId,
      );
    } on ApiException catch (error) {
      outcome = AsrOutcome(
        text: '',
        failure: AsrFailure(message: error.message, statusCode: error.statusCode, clipId: clipId),
      );
    }
    if (_closed) return;
    if (outcome.failure != null) {
      setState(() {
        _transcribing = false;
        _transcribeError = outcome.failure!.message;
        _transcribeClipId = outcome.failure!.clipId;
      });
      return;
    }
    if (outcome.isEmpty) {
      setState(() {
        _transcribing = false;
        _transcribeError = null;
      });
      return;
    }
    final next = appendTranscript(_voiceBase, outcome.text);
    _input.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _draft.text = next;
    setState(() {
      _transcribing = false;
      _transcribeError = null;
      _transcribeClipId = null;
    });
    await _send();
  }

  void _discardTranscript() {
    setState(() {
      _transcribeError = null;
      _transcribeClipId = null;
      _transcribing = false;
    });
  }

  void _setListening(bool value) {
    if (_closed) return;
    if (_listening != value) setState(() => _listening = value);
    if (value) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else {
      _pulse.stop();
      _pulse.value = 0;
      _soundLevel.value = 0;
    }
  }

  Future<void> _pickImages() async {
    widget.controller.ensureDraft();
    final config = widget.controller.config;
    final model = config?.findModel(
      widget.controller.draftProvider,
      widget.controller.draftModel,
    );
    if (model?.vision != true) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('请切换到视觉模型后再识别')));
      }
      return;
    }
    final files = await ImagePicker().pickMultiImage();
    if (files.isEmpty || !mounted) return;
    if (files.length > 20) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('一次最多 20 张')));
      return;
    }
    if (_input.text.trim().isNotEmpty) await _send();
    final images = <({String filename, Uint8List bytes, String mime})>[];
    for (final file in files) {
      final name = file.name;
      final lower = name.toLowerCase();
      final mime = lower.endsWith('.png')
          ? 'image/png'
          : lower.endsWith('.gif')
          ? 'image/gif'
          : lower.endsWith('.webp')
          ? 'image/webp'
          : 'image/jpeg';
      images.add((filename: name, bytes: await file.readAsBytes(), mime: mime));
    }
    try {
      final payload = await widget.controller.api.postMultipart(
        apiUri(
          widget.controller.baseUrl,
          '/api/people/${widget.personId}/recognize',
        ),
        token: widget.controller.token,
        fields: {
          'provider': widget.controller.draftProvider,
          'model': widget.controller.draftModel,
        },
        files: images,
      );
      final results = payload['results'];
      if (results is List && mounted) {
        final errors = [
          for (final item in results)
            if (item is Map && item['ok'] != true) '${item['error'] ?? '识别失败'}',
        ];
        if (errors.isNotEmpty) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(errors.join('、'))));
        }
      }
      await _load();
    } on ApiException catch (error) {
      if (mounted) {
        showApiError(context, error);
      }
    }
  }

  Future<void> _rename() async {
    final next = await showDialog<String>(
      context: context,
      builder: (context) =>
          _TextDialog(title: '称呼', initial: _name, action: '保存'),
    );
    if (next == null || next.trim().isEmpty) return;
    try {
      await widget.controller.api.sendJson(
        'PATCH',
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}'),
        token: widget.controller.token,
        body: {'name': next.trim()},
      );
      await _load();
    } on ApiException catch (error) {
      if (mounted) {
        showApiError(context, error);
      }
    }
  }

  Future<void> _editEntry(_RawEntry entry) async {
    // 键盘是一级事件：开着键盘时，点气泡只收起键盘，不改开编辑框。
    // 以前这条路径是「键盘消失 + 立刻弹修改窗 + 取消后又把键盘弹回来」，来回打架。
    if (_inputFocus.hasFocus) {
      _inputFocus.unfocus();
      return;
    }
    final saved = await showDialog<_EntryEdit>(
      context: context,
      builder: (context) => _EntryEditDialog(entry: entry),
    );
    if (saved == null) return;
    try {
      await widget.controller.api.sendJson(
        'PATCH',
        apiUri(
          widget.controller.baseUrl,
          '/api/people/${widget.personId}/entries/${entry.id}',
        ),
        token: widget.controller.token,
        body: {
          'text': saved.text,
          if (entry.kind == 'line') 'speaker': saved.speaker,
        },
      );
      await _load();
    } on ApiException catch (error) {
      if (mounted) {
        showApiError(context, error);
      }
    }
  }

  Future<void> _deleteEntry(_RawEntry entry) async {
    final ok = await confirmDestructive(
      context,
      title: '删除这条',
      message: '这条原文会从记录里移除，摘要不会因此重算。',
    );
    if (!ok) return;
    await widget.controller.api.sendJson(
      'DELETE',
      apiUri(
        widget.controller.baseUrl,
        '/api/people/${widget.personId}/entries/${entry.id}',
      ),
      token: widget.controller.token,
    );
    await _load();
  }

  String? _optionalString(Object? value) {
    final text = '$value'.trim();
    return text.isEmpty || text == 'null' ? null : text;
  }

  Future<Uint8List?> _pickAndCrop({required bool circular}) async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return null;
    final raw = await picked.readAsBytes();
    if (!mounted) return null;
    final cropped = await Navigator.of(context).push<CroppedImage>(
      MaterialPageRoute(
        builder: (_) => ImageCropPage(bytes: raw, circular: circular),
      ),
    );
    return cropped?.bytes;
  }

  Future<void> _pickAvatar() async {
    final bytes = await _pickAndCrop(circular: true);
    if (bytes == null || !mounted) return;
    try {
      final result = await widget.controller.api.postMultipartAllowError(
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}/avatar'),
        token: widget.controller.token,
        fields: const {},
        files: [(filename: 'avatar.jpg', bytes: bytes, mime: 'image/jpeg')],
        fileField: 'file',
      );
      if (result.statusCode >= 400) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${result.body['error'] ?? '头像上传失败'}')),
          );
        }
        return;
      }
      await _load();
    } on ApiException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  Future<void> _clearAvatar() async {
    final ok = await confirmDestructive(
      context,
      title: '删除头像',
      message: '会换成占位图。',
    );
    if (!ok || !mounted) return;
    try {
      await widget.controller.api.sendJson(
        'DELETE',
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}/avatar'),
        token: widget.controller.token,
      );
      await _load();
    } on ApiException catch (error) {
      if (mounted) showApiError(context, error);
    }
  }

  Future<void> _addAlbumPhoto() async {
    final bytes = await _pickAndCrop(circular: false);
    if (bytes == null || !mounted) return;
    try {
      final result = await widget.controller.api.postMultipartAllowError(
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}/photos'),
        token: widget.controller.token,
        fields: const {},
        files: [(filename: 'photo.jpg', bytes: bytes, mime: 'image/jpeg')],
        fileField: 'file',
      );
      if (result.statusCode >= 400) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${result.body['error'] ?? '上传失败'}')),
          );
        }
        return;
      }
      await _load();
    } on ApiException catch (error) {
      if (mounted) showApiError(context, error);
    }
  }

  Future<void> _replaceAlbumPhoto(PersonPhotoRef photo) async {
    final bytes = await _pickAndCrop(circular: false);
    if (bytes == null || !mounted) return;
    try {
      final result = await widget.controller.api.postMultipartAllowError(
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}/photos/${photo.id}'),
        token: widget.controller.token,
        fields: const {},
        files: [(filename: 'photo.jpg', bytes: bytes, mime: 'image/jpeg')],
        fileField: 'file',
      );
      if (result.statusCode >= 400) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${result.body['error'] ?? '替换失败'}')),
          );
        }
        return;
      }
      await _load();
    } on ApiException catch (error) {
      if (mounted) showApiError(context, error);
    }
  }

  Future<void> _patchAlbumPhoto(PersonPhotoRef photo, String note) async {
    try {
      await widget.controller.api.sendJson(
        'PATCH',
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}/photos/${photo.id}'),
        token: widget.controller.token,
        body: {'note': note},
      );
      await _load();
    } on ApiException catch (error) {
      if (mounted) showApiError(context, error);
    }
  }

  Future<void> _deleteAlbumPhoto(PersonPhotoRef photo) async {
    final ok = await confirmDestructive(
      context,
      title: '删除这张照片',
      message: '会从相册里移除，不影响原文里的聊天记录。',
    );
    if (!ok) return;
    try {
      await widget.controller.api.sendJson(
        'DELETE',
        apiUri(widget.controller.baseUrl, '/api/people/${widget.personId}/photos/${photo.id}'),
        token: widget.controller.token,
      );
      await _load();
    } on ApiException catch (error) {
      if (mounted) showApiError(context, error);
    }
  }

  Future<void> _manageAlbumPhoto(PersonPhotoRef photo) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_outlined),
              title: const Text('替换这张'),
              onTap: () => Navigator.pop(context, 'replace'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('改说明'),
              onTap: () => Navigator.pop(context, 'note'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
              title: Text('删除', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'replace') {
      await _replaceAlbumPhoto(photo);
      return;
    }
    if (action == 'delete') {
      await _deleteAlbumPhoto(photo);
      return;
    }
    final controller = TextEditingController(text: photo.note);
    final note = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('照片说明'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: '可选，例如场合或出处'),
          maxLines: 2,
          autofocus: true,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    controller.dispose();
    if (note == null || !mounted) return;
    await _patchAlbumPhoto(photo, note);
  }

  Future<void> _saveProfile(String markdown) async {
    try {
      await widget.controller.api.sendJson(
        'PUT',
        apiUri(widget.controller.baseUrl, '/api/documents/content'),
        token: widget.controller.token,
        body: {
          'path': 'people/${widget.personId}/profile.md',
          'content': markdown,
        },
      );
      // 存完就把键盘收掉：这一屏没有别的事可做，留着键盘只是挡内容。
      _profileFocus.unfocus();
      _disposeFieldEditors();
      if (mounted) setState(() => _editingProfile = false);
      await _load();
    } on ApiException catch (error) {
      if (mounted) {
        showApiError(context, error);
      }
    }
  }

  void _setPane(PersonPane pane) {
    // 切页先收键盘：留在别的页上的键盘挡内容，也分不清是给哪个输入框的。
    _inputFocus.unfocus();
    _profileFocus.unfocus();
    setState(() {
      _pane = pane;
      // 侧滑进对话页默认落在最近那条对话上，不用先开抽屉挑一条。
      if (pane == PersonPane.consult && _chatId == null && _chats.isNotEmpty) {
        _chatId = _chats.first.id;
      }
    });
    if (pane == PersonPane.consult) {
      if (_chatId != null) {
        widget.controller.adoptPersonSession(_chatId!);
      } else {
        // 进来就建一条，不等用户再点一次「新建对话」。
        //
        // 这个人还没有对话时，以前这里只显示空态；用户滑进对话页想直接说点什么，
        // 必须先按一下按钮。而这个会话本来就是要为他建的，懒在这一步没有意义。
        _ensureChat();
      }
    }
    _publish();
  }

  /// 确保这个人物有一条对话；没有就建一条并选中。
  ///
  /// 不会重复建：`_chatId` 已经有值、或者 `_chats` 里已有条目时直接复用。
  Future<void> _ensureChat() async {
    if (_chatId != null || _creatingChat) return;
    _creatingChat = true;
    try {
      final created = await widget.controller.createPersonSession(widget.personId);
      if (!mounted || created.id.isEmpty) return;
      setState(() {
        _chats = [created, ..._chats.where((session) => session.id != created.id)];
        _chatId = created.id;
      });
      widget.controller.adoptPersonSession(created.id);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } finally {
      _creatingChat = false;
    }
  }

  /// 侧滑循环里的四格，顺序就是「翻过去」的顺序：
  /// 档案 → 对话 → 摘要 → 原文 → 档案。
  ///
  /// 和宽屏页签行（档案 / 摘要 / 原文 / 对话）的顺序不同是故意的：
  /// 页签是「挑一类看」，从资料读到对话；侧滑是「一路翻下去」，
  /// 把对话紧挨在档案后面，才是「看完这个人就去问他」。
  List<PersonPane> get _swipeCycle => <PersonPane>[
    PersonPane.profile,
    if (widget.includeConsult || !widget.embedded) PersonPane.consult,
    PersonPane.digest,
    PersonPane.raw,
  ];

  /// 拖动中的横向位移（逻辑像素）。它直接决定整条轨道挪多少。  ///
  /// 这个值可以是负数（往左拖，去看右边那一屏），也可以超过一屏宽
  /// （一次拖过一屏半），吸附时会归到最近的整屏。
  var _swipeDx = 0.0;

  /// 轨道是不是该挂着。
  ///
  /// 手指按下到收尾动画结束都用轨道（三屏一起画）；一旦回位静止，就切回
  /// 只画当前页。静止时也挂三屏会让相邻页的列表白白重建。
  var _railArmed = false;

  /// 正在建人物对话。防止连点或快速反复侧滑建出多条空会话。
  var _creatingChat = false;

  /// 松手后的收尾动画。只有一段：从当前位移滑到最近的整屏。
  late final AnimationController _swipeSettle;
  double _settleFrom = 0;
  double _settleTo = 0;

  /// 收尾动画播完要做什么。null 表示「只是回位，不换页」。
  VoidCallback? _onSettleDone;

  void _animateSwipeTo({
    required double from,
    required double to,
    VoidCallback? onDone,
  }) {
    if (from == to) {
      onDone?.call();
      return;
    }
    _settleFrom = from;
    _settleTo = to;
    _onSettleDone = onDone;
    // 拖得越远给的时间越长一点，但仍在 240ms 内：一屏的距离大约是 iOS
    // 翻页的手感，太快会像被甩过去，太慢像黏住了。
    final distance = (to - from).abs();
    final screen = MediaQuery.sizeOf(context).width;
    final ms = (140 + 100 * (distance / screen).clamp(0.0, 1.0)).round();
    _swipeSettle.duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Duration(milliseconds: ms);
    _swipeSettle.forward(from: 0);
  }

  void _onPaneDragStart(DragStartDetails details) {
    _swipeSettle.stop();
    _onSettleDone = null;
    setState(() {
      _swipeDx = 0;
      _railArmed = true;
    });
  }

  void _onPaneDragUpdate(DragUpdateDetails details) {
    setState(() => _swipeDx += details.delta.dx);
  }

  void _onPaneDragCancel() {
    if (_swipeDx == 0) return;
    _animateSwipeTo(from: _swipeDx, to: 0);
  }

  /// 判定一次侧滑：位移够远，或者甩得够快。
  ///
  /// 两个门槛都有用：慢慢拖过去靠屏宽 22% 的位移，快速轻扫靠速度，
  /// 手指只是横向抖一下（选词、拖动光标）两个都不满足，就弹回原位不换页。
  void _onPaneDragEnd(DragEndDetails details) {
    final dx = _swipeDx;
    final vx = details.primaryVelocity ?? 0;
    // 抽屉开着时不切页：那是另一层界面，手指在它上面动不该换背后那页。
    if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
      _animateSwipeTo(from: dx, to: 0);
      return;
    }
    final width = MediaQuery.sizeOf(context).width;
    final threshold = width * 0.22;
    // 甩一下：不管拖了多远都算翻一屏。快速轻扫的手感靠它。
    final flingNext = vx < -350;
    final flingPrev = vx > 350;
    if (dx.abs() < threshold && !flingNext && !flingPrev) {
      _animateSwipeTo(from: dx, to: 0);
      return;
    }
    // 拖动看的是「拖过了几屏」；甩动至少一屏。两者取大，再按 1 屏吸附。
    // 这样「慢慢拖到一半松手」也会真的翻过去，而不是滑回去。
    final dragged = (dx / width).abs();
    final steps = (flingNext || flingPrev)
        ? math.max(1, dragged.round().clamp(1, 3))
        : dragged.round().clamp(1, 3);
    // 往左拖（dx<0）是去看右边那一屏：轨道整条往左挪（位移取负），
    // 换页是步进 +1。拖动看「拖过了几屏」，甩动至少一屏，两者取大。
    final forward = dx < 0 || flingNext;
    final signedSteps = forward ? steps : -steps;
    final target = (-signedSteps * width).clamp(-width, width);
    _animateSwipeTo(
      from: dx,
      to: target,
      onDone: () {
        if (!mounted) return;
        // 到点才真的换页，并把位移归零：新一页已经在屏幕中央，
        // 不需要再从别处滑回来（那正是上一次「两段感」的来源）。
        _setPane(_shiftPane(signedSteps));
        setState(() {
          _swipeDx = 0;
          _railArmed = false;
        });
      },
    );
  }

  /// 循环里相对当前页偏移 [steps] 的那一页（[steps] 可为负）。
  PersonPane _shiftPane(int steps) {
    final cycle = _swipeCycle;
    final index = cycle.indexOf(_pane);
    if (index < 0) return cycle.isEmpty ? PersonPane.profile : cycle.first;
    final next = (index + steps) % cycle.length;
    return cycle[next < 0 ? next + cycle.length : next];
  }

  /// 轨道上三个位置各放哪一页：左边一屏、中间（当前）、右边一屏。
  ///
  /// 这是「两屏预备着」的关键：拖动时左右两屏已经在轨道里画好了，
  /// 手指滑到一半看到的是**真的相邻页**，不是一块空底。
  /// 之前只画当前页、把它整块挪走，露出来的自然什么都没有。
  List<PersonPane> get _railPanes {
    final cycle = _swipeCycle;
    if (cycle.length < 2) return [_pane, _pane, _pane];
    final index = cycle.indexOf(_pane);
    final at = index < 0 ? 0 : index;
    int wrap(int offset) {
      final next = (at + offset) % cycle.length;
      return next < 0 ? next + cycle.length : next;
    }

    return [cycle[wrap(-1)], cycle[at], cycle[wrap(1)]];
  }

  Future<void> _loadChats() async {
    try {
      final list = await widget.controller.personSessions(widget.personId);
      if (!mounted || _closed) return;
      list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      setState(() {
        _chats = list;
        if (_chatId == null || !list.any((session) => session.id == _chatId)) {
          _chatId = list.isEmpty ? null : list.first.id;
        }
      });
      // 已有对话就顺手切过去：宽屏 iPad 右侧那一栏靠当前会话渲染。
      // 没有对话就不再自动建一条，等真的点开「对话」页签再说。
      if (_chatId != null) widget.controller.adoptPersonSession(_chatId!);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    }
  }

  void _selectChat(String id) {
    _closeDrawer();
    if (id.isEmpty) {
      setState(() => _chatId = null);
      return;
    }
    setState(() {
      _chatId = id;
      _pane = PersonPane.consult;
    });
    widget.controller.adoptPersonSession(id);
  }

  /// 新建一条会话并直接进入对话页。
  Future<void> _createChatAndOpen() async {
    try {
      final created = await widget.controller.createPersonSession(widget.personId);
      if (!mounted || created.id.isEmpty) return;
      setState(() {
        _chats = [created, ..._chats.where((session) => session.id != created.id)];
        _chatId = created.id;
        _pane = PersonPane.consult;
      });
      widget.controller.adoptPersonSession(created.id);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    }
  }

  /// 当前对话的标题。
  ///
  /// 优先读会话运行时里的 `title`：服务端在第一轮结束后会就地推一条
  /// `sessionTitle`，列表和顶栏要跟着立刻变，不能等下一次拉接口。
  /// 运行时还没有时退回本地列表，再没有就写「对话」。
  String get _chatTitle {
    final id = _chatId;
    if (id != null) {
      final live = widget.controller.machine.runtimeOf(id).title;
      if (live != null && live.isNotEmpty) return live;
    }
    for (final session in _chats) {
      if (session.id == _chatId) {
        return session.title.isEmpty ? '对话' : session.title;
      }
    }
    return '对话';
  }

  /// 原文 / 摘要 / 档案三页的顶栏：左边人物名（点一下改名），右边当前页按钮。
  AppBar _paneAppBar() {
    return AppBar(
      toolbarHeight: 48,
      title: GestureDetector(onTap: _rename, child: Text(_name)),
      actions: [_paneButton(), const SizedBox(width: AiSpace.half)],
    );
  }

  /// 对话页的顶栏。三种信息挤在一行里，优先级从高到低：
  ///
  /// 1. **左**：返回 + 人物名。你还知道自己在谁那儿，也能直接退出去。
  /// 2. **中**：对话标题。这是这一页真正的内容标识，居中才认得出是哪一条。
  /// 3. **右**：页切换按钮。顺带写着「对话」两个字，等于宣告当前在哪一页。
  ///
  /// 原来标题和「列表」按钮在导航栏下面又占了一整行，48pt 全用来重复
  /// 一条已经在抽屉里列着的标题。现在那一行没了，内容区多出一屏对话。
  AppBar _consultAppBar() {
    return AppBar(
      toolbarHeight: 48,
      // 不用默认返回箭头：这里要的是「返回 + 人物名」，一个整体。
      automaticallyImplyLeading: false,
      leadingWidth: 0,
      titleSpacing: 0,
      title: Row(
        children: [
          _backWithName(),
          const SizedBox(width: AiSpace.s1),
          Expanded(
            child: Text(
              _chatTitle,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ],
      ),
      actions: [_paneButton(withLabel: false), const SizedBox(width: AiSpace.half)],
    );
  }

  /// `[←] 人物名`。返回箭头和名字连在一起，点哪里都是退出。
  Widget _backWithName() {
    return InkWell(
      onTap: _closePerson,
      child: Padding(
        padding: const EdgeInsets.only(left: AiSpace.half, right: AiSpace.s1),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.arrow_back, size: 20),
            const SizedBox(width: AiSpace.half),
            // 名字太长时截断，但给一个下限：只留「…」看不出是谁。
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 96),
              child: Text(
                _name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 「你现在在哪一页」的按钮，点开抽屉换页。
  ///
  /// 对话页里只留图标：导航栏中间已经有标题、左边有人物名，再挤一段文字
  /// 会把标题压没。原文 / 摘要 / 档案三页空间宽裕，图文都留。
  Widget _paneButton({bool withLabel = true}) {
    final icon = Icon(personPaneIcon(_paneKey));
    final style = TextButton.styleFrom(
      foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    if (!withLabel) {
      return IconButton(
        onPressed: _openDrawer,
        icon: icon,
        tooltip: personPaneLabel(_paneKey),
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      );
    }
    return TextButton.icon(
      onPressed: _openDrawer,
      icon: icon,
      label: Text(personPaneLabel(_paneKey)),
      style: style,
    );
  }

  @override
  Widget build(BuildContext context) {
    final content = _error != null
        ? AiErrorState(message: _error!, onRetry: _load)
        : _body();
    // 抽屉同时是导航和会话列表：原文 / 摘要 / 档案 / 新建对话 四行，
    // 分割线下面是这个人的对话。手机上从右边缘往左滑即可拉出。
    final drawer = PersonDrawer(
      controller: widget.controller,
      personId: widget.personId,
      currentChatId: _chatId,
      currentPane: _paneKey,
      onSelectPane: (key) {
        _closeDrawer();
        _setPane(switch (key) {
          'profile' => PersonPane.profile,
          'digest' => PersonPane.digest,
          _ => PersonPane.raw,
        });
      },
      onSelectChat: _selectChat,
      onCreateChat: () {
        _closeDrawer();
        _createChatAndOpen();
      },
      footer: AutoOrganizeTile(
        controller: widget.controller,
        statusText: _organizeStatusText(),
        failed: _organizeFailed,
      ),
    );
    if (widget.embedded) {
      // iPad / 宽屏：中栏和右栏是并排的，页签仍留在顶部，不吃掉手势。
      // 抽屉只属于手机那一版（整页一个人、没有并排的会话栏）。
      return Column(
        children: [
          _paneBar(),
          Expanded(child: content),
        ],
      );
    }
    return Scaffold(
      key: _scaffoldKey,
      appBar: _pane == PersonPane.consult ? _consultAppBar() : _paneAppBar(),
      endDrawer: Drawer(width: MediaQuery.sizeOf(context).width * 0.75, child: drawer),
      // 右边缘不再负责拉抽屉：那个手势现在是「切换页签」。
      // 抽屉只从右上角那个按钮进（按钮本来就在，图标和文字写着当前页名）。
      endDrawerEnableOpenDragGesture: false,
      // 长按录音时盖一层浮层：手指压着屏幕，用户看不见自己在说什么，
      // 只能靠这层告诉他「按住了 / 松开发送 / 已经录了多久」。
      body: LayoutBuilder(
        builder: (context, constraints) => RawGestureDetector(
          // 从右边缘往左滑是下一格，往右滑是上一格，四格绕圈。
          // 用的不是 `GestureDetector`，而是把默认的横向识别器换成
          // `_PaneSwipeRecognizer`：只有贴着右边缘起手的拖拽才算，
          // 正文里的选词、输入框里拖光标都不受影响。
          // `translucent` 让底下的列表、输入框照常拿到指针。
          behavior: HitTestBehavior.translucent,
          gestures: <Type, GestureRecognizerFactory>{
            _PaneSwipeRecognizer: GestureRecognizerFactoryWithHandlers<_PaneSwipeRecognizer>(
              () => _PaneSwipeRecognizer(screenWidth: constraints.maxWidth),
              (recognizer) => recognizer
                ..onStart = _onPaneDragStart
                ..onUpdate = _onPaneDragUpdate
                ..onEnd = _onPaneDragEnd
                ..onCancel = _onPaneDragCancel,
            ),
          },
          child: Stack(
            children: [
              // 内容被推开时露出的底：比页面底色深一档，才看得出「这一页滑走了」。
              // 静止时和页面同色，看不见。
              Positioned.fill(
                child: ColoredBox(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                ),
              ),
              if (_railArmed && _swipeCycle.length > 1)
                _paneRail(constraints.maxWidth)
              else
                content,
              if (_voiceHolding || _listening)
                VoiceHoldOverlay(
                  elapsed: _voice.elapsed,
                  cancelling: false,
                  transcribing: _transcribing,
                  level: _voice.level,
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _openDrawer() {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold == null || !scaffold.hasEndDrawer || scaffold.isEndDrawerOpen) return;
    scaffold.openEndDrawer();
  }

  /// 当前页的短代号。抽屉、顶栏按钮都按它取图标和名称。
  String get _paneKey => switch (_pane) {
    PersonPane.raw => 'raw',
    PersonPane.digest => 'digest',
    PersonPane.profile => 'profile',
    PersonPane.consult => 'consult',
  };

  /// 关抽屉用 `ScaffoldState` 自己的方法。
  /// `Navigator.maybePop` 能关，但当页面本身是根路由时会把整个页面弹掉。
  void _closeDrawer() {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold == null || !scaffold.isEndDrawerOpen) return;
    scaffold.closeEndDrawer();
  }

  /// 退出这个人。嵌在宽屏中栏时没有可弹的路由，交给外面处理；
  /// 单独一页时就是普通的返回。
  void _closePerson() {
    if (widget.embedded) {
      // 宽屏是并排的，没有「返回上一页」这回事。
      _closeDrawer();
      return;
    }
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.maybePop();
      return;
    }
    // 作为根路由打开时（比如从外部深链进来），没有上一层可退。
    // 此时不给按钮假装能返回，什么也不做，避免把唯一一页弹掉。
  }

  /// 宽屏上的四个页签。图标和名称与抽屉、顶栏按钮取自同一张表。
  Widget _paneBar() {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 顺序与抽屉里的 segment 一致：档案 → 摘要 → 原文 → 对话。
        // 同一组页在两处用不同顺序，会让「默认停在哪」变成随机。
        final panes = <PersonPane>[
          PersonPane.profile,
          PersonPane.digest,
          PersonPane.raw,
          if (widget.includeConsult || !widget.embedded) PersonPane.consult,
        ];
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              children: [
                for (final pane in panes)
                  Padding(
                    padding: const EdgeInsets.only(right: AiSpace.half),
                    child: _paneChip(pane),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _paneChip(PersonPane pane) {
    final selected = _pane == pane;
    final key = switch (pane) {
      PersonPane.raw => 'raw',
      PersonPane.digest => 'digest',
      PersonPane.profile => 'profile',
      PersonPane.consult => 'consult',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AiSpace.half, vertical: AiSpace.half),
      child: ChoiceChip(
        avatar: Icon(personPaneIcon(key), size: 18),
        label: Text(personPaneLabel(key)),
        selected: selected,
        onSelected: (_) => _setPane(pane),
        labelStyle: TextStyle(
          fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
        ),
      ),
    );
  }

  Widget _body() {
    return switch (_pane) {
      PersonPane.digest => _digestPane(),
      PersonPane.profile => _profilePane(),
      PersonPane.consult => _consultPane(),
      PersonPane.raw => _rawPane(),
    };
  }

  /// 按指定页渲染内容（不改 `_pane`）。
  ///
  /// 侧滑要「两边各预备一屏」，轨道上那两屏就是靠它画的；直接复用 `_body()`
  /// 的话它们会全部画成当前页，看起来就是同一页并排三份。
  Widget _paneView(PersonPane pane) {
    return switch (pane) {
      PersonPane.digest => _digestPane(),
      PersonPane.profile => _profilePane(),
      PersonPane.consult => _consultPane(),
      PersonPane.raw => _rawPane(),
    };
  }

  /// 三屏轨道：左邻 | 当前 | 右邻，整体跟着手指横移。
  ///
  /// 为什么是三屏而不是只画当前页：只画一屏、把它整块挪走，露出来的就是一片
  /// 空底——用户滑到一半看见的是空白，而不是「下一页已经在那儿等着」。
  /// iOS 的分页之所以顺，是因为相邻两屏本来就在，拖动只是在移动视窗。
  ///
  /// 只有手指按住 / 收尾动画期间才建这条轨道（见 `_railArmed`）：静止时
  /// 相邻页维持着各自的 `ListView` 也会白白参与构建，切回 `content` 更省。
  Widget _paneRail(double width) {
    final panes = _railPanes;
    return ClipRect(
      child: Stack(
        children: [
          for (var slot = 0; slot < 3; slot++)
            Positioned(
              left: (slot - 1) * width + _swipeDx,
              top: 0,
              bottom: 0,
              width: width,
              // 渲染三屏里真正能看见的左右两屏就够了：中间那屏就是 `content`
              // 自己（slot == 1），只在拖动时才会从中心移开，所以也必须画。
              child: KeyedSubtree(
                key: ValueKey('pane-slot-$slot'),
                child: _paneView(panes[slot]),
              ),
            ),
        ],
      ),
    );
  }

  Widget _rawPane() {
    return Column(
      children: [
        // 点空白处只收键盘。键盘开着的时候输入框是焦点，任何点击都先让位给「收起键盘」，
        // 不要在这一下里顺带弹窗或改状态。
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () {
              if (_inputFocus.hasFocus) _inputFocus.unfocus();
            },
            child: _entryList(),
          ),
        ),
        _composer(),
      ],
    );
  }

  Widget _entryList() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final children = <Widget>[];
    if (_hasMore) {
      children.add(TextButton(onPressed: _loadOlder, child: const Text('更早')));
    }
    String? day;
    for (final entry in _entries) {
      final label = _dayLabel(entry.at);
      if (label != day) {
        day = label;
        // 日期分组用小号居中灰字，比一个「分组标题」更轻，不打断气泡节奏。
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AiSpace.s1),
            child: Center(
              child: Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: AiTokens.of(context).muted,
                ),
              ),
            ),
          ),
        );
      }
      final mine = entry.speaker == 'me';
      children.add(
        Align(
          alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
          child: GestureDetector(
            onTap: () => _editEntry(entry),
            onLongPress: () {
              setState(() {
                _selectedText = entry.text;
                _selectedPath =
                    'people/${widget.personId}/entries.jsonl';
              });
              _publish();
            },
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: AiSpace.half, horizontal: AiSpace.s2),
              padding: const EdgeInsets.fromLTRB(AiSpace.snug, AiSpace.s1, AiSpace.snug, AiSpace.s1),
              constraints: const BoxConstraints(maxWidth: 420),
              decoration: BoxDecoration(
                color: mine
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(AiRadius.card),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 说话人和删除放在同一行：删除不该单独占一行、把每个气泡撑高。
                  // 平时只露一个小号低对比图标，不抢正文注意力。
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          entry.kind == 'note'
                              ? '自述'
                              : mine
                              ? '自己'
                              : _name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: mine
                                ? scheme.onPrimaryContainer
                                : AiTokens.of(context).muted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 24,
                        height: 18,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _deleteEntry(entry),
                          iconSize: 14,
                          color: AiTokens.of(context).muted,
                          tooltip: '删除这条',
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(entry.text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return ListView(children: children);
  }

  Widget _micButton() {
    final color = Theme.of(context).colorScheme.primary;
    return IconButton(
      onPressed: _listen,
      icon: SizedBox(
        width: 24,
        height: 24,
        child: Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: [
            if (_listening)
              AnimatedBuilder(
                animation: Listenable.merge([_pulse, _soundLevel]),
                builder: (context, _) {
                  final wave = Curves.easeInOut.transform(_pulse.value);
                  final loud = speechLevel(_soundLevel.value);
                  final size = 22 + wave * 8 + loud * 10;
                  return Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color.withValues(alpha: 0.16 + loud * 0.28),
                    ),
                  );
                },
              ),
            Icon(
              _listening ? Icons.mic : Icons.mic_none,
              color: _listening ? color : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _composer() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AiSpace.s2, 0, AiSpace.s2, AiSpace.s1),
        child: Column(
          children: [
            // 「自己 / 对方 / 自述」是一个三选一，不是「开关 + 另一个开关」。
            // 以前用 Switch 加一个会变字的「自述」按钮，进自述时「自己」那一段
            // 还会整个消失，看不出当前处在哪一档。
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('自己')),
                  ButtonSegment(value: 1, label: Text('对方')),
                  ButtonSegment(value: 2, label: Text('自述')),
                ],
                selected: {_draft.note ? 2 : (_draft.mine ? 0 : 1)},
                showSelectedIcon: false,
                style: const ButtonStyle(
                  visualDensity: VisualDensity(horizontal: -2, vertical: -2),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onSelectionChanged: (value) {
                  final next = value.first;
                  setState(() {
                    _draft.note = next == 2;
                    // 切到自述时保留上一次站哪一边，切回来不用重选。
                    if (next != 2) _draft.mine = next == 0;
                  });
                },
              ),
            ),
            Row(
              children: [
                _micButton(),
                IconButton(
                  onPressed: _pickImages,
                  icon: const Icon(Icons.photo_outlined),
                ),
                Expanded(
                  child: VoiceHoldDetector(
                    enabled: _voiceAllowed,
                    onHoldStart: _onVoiceDown,
                    onHoldMove: (_) {},
                    onHoldEnd: _onVoiceUp,
                    onHoldCancel: _onVoiceCancel,
                    onTap: () => _inputFocus.requestFocus(),
                    child: TextField(
                      controller: _input,
                      focusNode: _inputFocus,
                      scrollController: _inputScroll,
                      minLines: 1,
                      maxLines: 5,
                      // 有字时能拖光标、能改中间的字；空输入框关掉它，长按
                      // 就不会弹放大镜压住录音浮层。两者之间的切换靠输入监听
                      // 重建，不能只在首次构建时算一次。
                      enableInteractiveSelection: _input.text.isNotEmpty,
                      // 三档不是「谁说的」三个并列选项：前两档是原话（标说话人），
                      // 自述是我写下的经过/想法。提示语按档变化，说清这一条会存成什么；
                      // 键盘没起来时先说清「轻点 / 长按」分别是什么。
                      decoration: InputDecoration(
                        hintText: _inputFocus.hasFocus
                            ? (_draft.note ? '写下经过、想法或情境' : '记一句原话')
                            : '轻点写字，长按说话',
                      ),
                    ),
                  ),
                ),
                IconButton(
                  onPressed: _saving ? null : _send,
                  icon: const Icon(Icons.send),
                ),
              ],
            ),
            // 识别中 / 失败都贴在输入框下面：
            // 放输入框里会和用户自己要打的字抢位置，放上方会把整行推上去。
            if (_transcribing)
              const Padding(
                padding: EdgeInsets.only(top: AiSpace.half, left: AiSpace.half),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TranscribingPlaceholder(),
                ),
              )
            else if (_transcribeError != null)
              Padding(
                padding: const EdgeInsets.only(top: AiSpace.half, left: AiSpace.half),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TranscribeFailure(
                    message: _transcribeError!,
                    onRetry: _transcribeClipId == null ? null : _retryTranscript,
                    onDiscard: _discardTranscript,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _digestPane() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.all(AiSpace.s2),
      children: [
        // 当前判断每轮都整篇注入模型，却一直看不见。放在摘要页顶部，
        // 可以核对「模型现在按什么标准在回这个人」。
        if (_current.trim().isNotEmpty) ...[
          // 用浅主色底代替默认 Card 的阴影：这是「重点提示」，不是可点的卡片。
          Container(
            margin: const EdgeInsets.only(bottom: AiSpace.s2),
            padding: const EdgeInsets.all(AiSpace.s2),
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(AiRadius.card),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.psychology_outlined, size: 18, color: scheme.onPrimaryContainer),
                    const SizedBox(width: 6),
                    Text(
                      '当前判断',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const Spacer(),
                    if (_organizing)
                      Text(
                        '整理中…',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: AiSpace.s1),
                SelectionArea(
                  child: MarkdownBody(
                    data: _current,
                    styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                      p: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onPrimaryContainer,
                        height: 1.6,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (_canOrganize)
          Container(
            margin: const EdgeInsets.only(bottom: AiSpace.s2),
            padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s1, AiSpace.s1),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(AiRadius.card),
            ),
            child: Row(
              children: [
                Icon(Icons.auto_awesome_outlined, size: 20, color: scheme.onSurfaceVariant),
                const SizedBox(width: AiSpace.snug),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '还有原文没写进摘要',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '整理之后，摘要末尾会多出一段。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AiSpace.s1),
                FilledButton.tonal(
                  onPressed: () {
                    _setPane(PersonPane.consult);
                    _organizePending = true;
                    widget.controller.sendChat(
                      '',
                      person: _currentConsult(),
                      organize: true,
                    );
                  },
                  child: const Text('整理'),
                ),
              ],
            ),
          ),
        // 摘要正文：按空行分段，每段一张浅卡。
        //
        // 以前是一整块裸 Markdown 直接铺在页面底色上，和上面「当前判断」的浅主色卡
        // 挨在一起，读起来像同一层内容的两种画法。分段成卡以后：
        // 每段是「一次整理写进去的一段」，卡片边界正好对应追加的边界。
        if (_digest.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AiSpace.s2),
            child: Text(
              '还没有摘要。记下几条原文后，点上面的「整理」写第一段。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: AiTokens.of(context).muted,
                height: 1.5,
              ),
            ),
          )
        else
          SelectionArea(
            onSelectionChanged: (content) {
              final text = content?.plainText.trim();
              if (text == null || text.isEmpty) return;
              _selectedText = text;
              _selectedPath = 'people/${widget.personId}/digest.md';
              _publish();
            },
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final paragraph in _digestParagraphs)
                  Container(
                    margin: const EdgeInsets.only(bottom: AiCardRow.gap),
                    padding: const EdgeInsets.fromLTRB(AiSpace.snug, AiSpace.s1, AiSpace.snug, AiSpace.s1),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(AiRadius.card),
                    ),
                    child: MarkdownBody(
                      data: paragraph,
                      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                        // 正文 15 / 行高 1.7：长文读起来才不挤（design/01 二·4）。
                        p: theme.textTheme.bodyMedium?.copyWith(height: 1.7),
                        pPadding: EdgeInsets.zero,
                        listBullet: theme.textTheme.bodyMedium?.copyWith(height: 1.7),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// 摘要按空行切段。
  ///
  /// `appendDigest` 每次整理追加一段、段间留一个空行，所以「空行」在这里
  /// 就是「一次整理」的真实边界。切不出来（整篇是一段）时就是一张卡。
  List<String> get _digestParagraphs {
    final blocks = _digest.split(RegExp(r'\n\s*\n'));
    final paragraphs = [for (final block in blocks) if (block.trim().isNotEmpty) block.trim()];
    return paragraphs.isEmpty ? [_digest] : paragraphs;
  }

  /// 档案正文有改动，或输入框聚焦时，底部才出现操作行：
  /// 聚焦时给「收起键盘」，有改动时给「取消 / 保存」。都没有时这一行不占高度。
  Widget _profileReadView(ParsedProfile parsed) {
    final howMet = parsed.basics['如何认识'];
    return ListView(
      padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s2, AiSpace.s2, AiSpace.s3),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _profileAvatar(),
            const Spacer(),
            if (_photos.length >= 3)
              TextButton(onPressed: _openAlbum, child: Text('更多 ${_photos.length}')),
          ],
        ),
        const SizedBox(height: AiSpace.s2),
        _albumRow(preview: true),
        Padding(
          padding: const EdgeInsets.only(top: AiSpace.s2, bottom: AiSpace.s1),
          child: Align(
            alignment: Alignment.centerRight,
            child: _editingProfile
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: _cancelProfileEdit,
                        style: _profileActionStyle,
                        child: const Text('取消'),
                      ),
                      if (_fieldsDirty)
                        FilledButton(onPressed: _saveFieldEdit, child: const Text('保存')),
                    ],
                  )
                : TextButton(
                    onPressed: _beginFieldEdit,
                    style: _profileActionStyle,
                    child: const Text('编辑'),
                  ),
          ),
        ),
        if (_editingProfile || _links.isNotEmpty) ...[
          const SizedBox(height: AiSpace.s2),
          _linksCard(),
        ],
        if (_editingProfile ||
            (_relation ?? '').isNotEmpty ||
            (_location ?? '').isNotEmpty ||
            (_role ?? '').isNotEmpty ||
            (_birthday ?? '').isNotEmpty ||
            (_contact ?? '').isNotEmpty ||
            (_nicknames.isNotEmpty) ||
            (_shortNames.isNotEmpty) ||
            _facts.isNotEmpty) ...[
          _profileCard(
            title: '基本信息',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_editingProfile || (_relation ?? '').isNotEmpty)
                  _profileField('关系', _relation ?? '', editor: _editRelation),
                if (_editingProfile || (_location ?? '').isNotEmpty)
                  _profileField('所在', _location ?? '', editor: _editLocation),
                if (_editingProfile || (_role ?? '').isNotEmpty)
                  _profileField('身份或工作', _role ?? '', editor: _editRole),
                if (_editingProfile || (_birthday ?? '').isNotEmpty)
                  _profileField('生日', _birthday ?? '', editor: _editBirthday),
                if (_editingProfile || (_contact ?? '').isNotEmpty)
                  _profileField('联系方式', _contact ?? '', editor: _editContact),
                if (_editingProfile || (howMet != null && howMet.isNotEmpty))
                  _profileField('如何认识', howMet ?? '', editor: _editHowMet, maxLines: 3),
                if (_editingProfile || _nicknames.isNotEmpty)
                  _profileField('昵称', _nicknames.join('、'), editor: _editingProfile ? _editNick : null),
                if (_editingProfile || _shortNames.isNotEmpty)
                  _profileField('简称', _shortNames.join('、'), editor: _editingProfile ? _editShort : null),
                if (!_editingProfile)
                  for (final fact in _facts) _profileField(fact.key, fact.value),
                if (_editingProfile)
                  for (final row in _editFacts ?? const <(TextEditingController, TextEditingController)>[])
                    Padding(
                      padding: const EdgeInsets.only(top: AiSpace.s2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _quietField(row.$1, hint: '名称'),
                          const SizedBox(height: AiSpace.s1),
                          _quietField(row.$2, hint: '内容'),
                        ],
                      ),
                    ),
                if (_editingProfile)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () {
                        setState(() {
                          final key = TextEditingController();
                          final value = TextEditingController();
                          _listenField(key);
                          _listenField(value);
                          _editFacts?.add((key, value));
                        });
                      },
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('添加一项'),
                    ),
                  ),
              ],
            ),
          ),
        ],
        if ((howMet != null && howMet.isNotEmpty) || _editingProfile) ...[
          // 「如何认识」已经是基本信息里的一个槽位，不再单独成卡：两处都显示
          // 同一句话，人会以为要改两遍。
        ],
        for (var i = 0; i < parsed.sections.length; i++) ...[
          const SizedBox(height: AiSpace.s2),
          _profileCard(
            title: parsed.sections[i].title,
            child: _profileField(
              parsed.sections[i].title,
              parsed.sections[i].body,
              editor: _editingProfile ? _editSections![i] : null,
              maxLines: 6,
              hideLabel: true,
            ),
          ),
        ],
      ],
    );
  }

  ButtonStyle get _profileActionStyle => TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: AiSpace.s1),
        minimumSize: Size.zero,
      );

  Widget _profileAvatar() {
    final scheme = Theme.of(context).colorScheme;
    final hasAvatar = (_avatarPath ?? '').trim().isNotEmpty;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        PersonAvatar(
          controller: widget.controller,
          name: _name,
          avatarPath: _avatarPath,
          size: 72,
          glyphPlaceholder: true,
          // 有图时点击看大图，占位时点击弹相册：图本身不该既当入口又当操作按钮。
          onTap: hasAvatar ? _viewAvatar : _pickAvatar,
          onLongPress: hasAvatar ? _replaceAvatar : null,
        ),
        Positioned(
          right: -2,
          bottom: -2,
          child: Tooltip(
            message: '更换头像',
            child: Material(
              color: scheme.primary,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: _pickAvatar,
                child: SizedBox(
                  width: 28,
                  height: 28,
                  child: Icon(Icons.photo_camera_outlined, size: 16, color: scheme.onPrimary),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _viewAvatar() {
    final path = _avatarPath?.trim();
    if (path == null || path.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => ImageViewerPage(
          controller: widget.controller,
          path: path,
          title: _name,
        ),
      ),
    );
  }

  /// 长按头像：替换或删除。占位时没有可删的，调用方不会走到这里。
  Future<void> _replaceAvatar() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_outlined),
              title: const Text('更换照片'),
              onTap: () => Navigator.pop(context, 'replace'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
              title: Text('删除头像', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'replace') {
      await _pickAvatar();
      return;
    }
    await _clearAvatar();
  }

  Widget _albumRow({required bool preview}) {
    final scheme = Theme.of(context).colorScheme;
    final photos = preview ? _photos.take(3).toList() : _photos;
    final showAdd = !preview || photos.length < 3;
    final filled = photos.length + (showAdd ? 1 : 0);
    // 空位也占一格宽度，这样一张图加一个占位时，格子仍是三分之一，不会被拉满整行。
    final columns = preview ? 3 : filled;
    return Row(
      children: [
        for (var i = 0; i < columns; i++)
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(right: i == columns - 1 ? 0 : AiSpace.s1),
              child: i >= filled
                  ? const SizedBox.shrink()
                  : AspectRatio(
                      aspectRatio: 1,
                      child: i < photos.length
                          ? _albumTile(photos[i])
                          : Material(
                              color: scheme.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(AiRadius.card),
                              child: InkWell(
                                onTap: _addAlbumPhoto,
                                borderRadius: BorderRadius.circular(AiRadius.card),
                                child: Icon(Icons.add_photo_alternate_outlined, color: scheme.onSurfaceVariant),
                              ),
                            ),
                    ),
            ),
          ),
      ],
    );
  }

  Widget _albumTile(PersonPhotoRef photo) {
    final uri = apiUri(widget.controller.baseUrl, '/api/image', {'path': photo.path});
    return GestureDetector(
      // 点击看大图；替换/改说明/删除都收进长按，避免「点一下就想换图」误触。
      onTap: () => _viewAlbumPhoto(photo),
      onLongPress: () => _manageAlbumPhoto(photo),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AiRadius.card),
        child: Image.network(
          uri.toString(),
          key: ValueKey(photo.path),
          headers: widget.controller.token.isEmpty
              ? null
              : {'Authorization': 'Bearer ${widget.controller.token}'},
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          errorBuilder: (context, error, stackTrace) => ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
          ),
        ),
      ),
    );
  }

  void _viewAlbumPhoto(PersonPhotoRef photo) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => ImageViewerPage(
          controller: widget.controller,
          path: photo.path,
          title: photo.note,
        ),
      ),
    );
  }

  void _openAlbum() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => ValueListenableBuilder<int>(
          valueListenable: _mediaTick,
          builder: (context, tick, _) => Scaffold(
            key: ValueKey(tick),
            appBar: AppBar(title: const Text('照片')),
            body: ListView(
              padding: const EdgeInsets.all(AiSpace.s2),
              children: [
                _profileAvatar(),
                const SizedBox(height: AiSpace.s2),
                _albumGrid(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _albumGrid() {
    final scheme = Theme.of(context).colorScheme;
    final count = _photos.length + 1;
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: AiSpace.s1,
        crossAxisSpacing: AiSpace.s1,
      ),
      itemCount: count,
      itemBuilder: (context, index) {
        if (index >= _photos.length) {
          return Material(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(AiRadius.card),
            child: InkWell(
              onTap: _addAlbumPhoto,
              borderRadius: BorderRadius.circular(AiRadius.card),
              child: Icon(Icons.add_photo_alternate_outlined, color: scheme.onSurfaceVariant),
            ),
          );
        }
        return _albumTile(_photos[index]);
      },
    );
  }

  Widget _profileField(
    String label,
    String value, {
    TextEditingController? editor,
    int maxLines = 1,
    bool hideLabel = false,
  }) {
    final theme = Theme.of(context);
    final tokens = AiTokens.of(context);
    final empty = value.trim().isEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: AiSpace.s2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!hideLabel)
            Text(label, style: theme.textTheme.bodySmall?.copyWith(color: tokens.muted)),
          if (!hideLabel) const SizedBox(height: AiSpace.s1),
          editor == null
              ? Text(
                  empty ? '未填写' : value,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    height: 1.5,
                    color: empty ? tokens.muted : null,
                  ),
                )
              : _quietField(editor, maxLines: maxLines),
        ],
      ),
    );
  }

  /// 编辑态输入：平时没有框，聚焦才出一条下划线。阅读态不要用这个。
  Widget _quietField(TextEditingController controller, {String? hint, int maxLines = 1}) {
    final scheme = Theme.of(context).colorScheme;
    return TextField(
      controller: controller,
      maxLines: maxLines,
      minLines: 1,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.5),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        contentPadding: const EdgeInsets.symmetric(vertical: 2),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: scheme.primary)),
      ),
    );
  }

  /// 直接关系：这个人还连着谁。只在有边或正在编辑时出现。
  ///
  /// 一行一行的「对方 · 类型」，有说明再补一行。读写走 `/links`，
  /// 不动档案表单——关系是两个人共用的一行，不属于谁的档案。
  Widget _linksCard() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_editingProfile) {
      return _profileCard(
        title: '直接关系',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < _editLinks.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: AiSpace.s2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          // 已保存的行有服务端给的名字；刚加的行用选人时记下的那个。
                          child: Text(
                            _links
                                .where((link) => link.personId == _editLinks[i].personId)
                                .map((link) => link.displayName)
                                .followedBy([_peerNames[_editLinks[i].personId] ?? ''])
                                .firstWhere((value) => value.isNotEmpty, orElse: () => _editLinks[i].personId),
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                        IconButton(
                          tooltip: '删除这条关系',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _removeLinkRow(i),
                          icon: Icon(Icons.close, size: 18, color: scheme.error),
                        ),
                      ],
                    ),
                    const SizedBox(height: AiSpace.s1),
                    Wrap(
                      spacing: AiSpace.s1,
                      children: [
                        for (final type in personLinkTypes)
                          ChoiceChip(
                            label: Text(type),
                            selected: _editLinks[i].type == type,
                            onSelected: (_) => setState(() {
                              _editLinks[i] = (
                                personId: _editLinks[i].personId,
                                type: type,
                                note: _editLinks[i].note,
                              );
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: AiSpace.s1),
                    _quietField(_editLinks[i].note, hint: '一句说明，例如最近一起做项目'),
                  ],
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _addLinkRow,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('添加一个人'),
              ),
            ),
          ],
        ),
      );
    }
    if (_links.isEmpty) return const SizedBox.shrink();
    final shown = _links.take(8).toList();
    return _profileCard(
      title: '直接关系',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final link in shown)
            Padding(
              padding: const EdgeInsets.only(bottom: AiSpace.s1),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${link.displayName} · ${link.type}',
                    style: theme.textTheme.bodyMedium,
                  ),
                  if (link.note.isNotEmpty)
                    Text(
                      link.note,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
          if (_links.length > shown.length)
            Padding(
              padding: const EdgeInsets.only(top: AiSpace.s1),
              child: Text(
                '还有 ${_links.length - shown.length} 条，只显示直接关系',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  Widget _profileCard({required String title, required Widget child}) {    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AiSpace.s2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AiRadius.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: AiSpace.s1),
          child,
        ],
      ),
    );
  }

  Widget _profilePane() {
    return _profileReadView(parsePersonProfile(_profile));
  }

  Widget _consultPane() {
    // 只认这个人物自己的会话。
    //
    // 这里原来写的是 `_chatId ?? machine.currentSessionId`——最后那个兜底是 bug：
    // 人物还没有任何对话时，它会拿「聊天」页当前那条会话顶上，于是从这个人的
    // 页面发出去的消息写进了别人的会话里。用户看到的正是「没建对话时变成聊天页
    // 的一个 session」。人物的对话必须属于这个人，没有就显示空态、按需新建。
    final sessionId = _chatId;
    if (sessionId == null) {
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AiSpace.s4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 空状态三行：淡色图标底 + 标题 + 一句下一步（design/04）。
              Container(
                width: 56,
                height: 56,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.forum_outlined, size: 26, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: AiSpace.s2),
              Text(
                '还没有对话',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: AiSpace.s1),
              Text(
                '带着这个人的档案和摘要，开一条新对话。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AiTokens.of(context).muted,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: AiSpace.s2),
              FilledButton.icon(
                onPressed: _createChatAndOpen,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('新建对话'),
              ),
            ],
          ),
        ),
      );
    }
    return ChatPage(
      controller: widget.controller,
      sessionId: sessionId,
      embedded: true,
      showAppBar: false,
      consult: _currentConsult(),
      onOrganizeSent: () => _organizePending = true,
    );
  }

  String _dayLabel(String at) {
    final time = DateTime.tryParse(at)?.toLocal();
    if (time == null) return '录入';
    final month = time.month.toString().padLeft(2, '0');
    final day = time.day.toString().padLeft(2, '0');
    return '录入 ${time.year}-$month-$day';
  }
}

class _TextDialog extends StatefulWidget {
  const _TextDialog({
    required this.title,
    required this.initial,
    required this.action,
  });

  final String title;
  final String initial;
  final String action;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final TextEditingController _text = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(controller: _text, autofocus: true),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _text.text),
          child: Text(widget.action),
        ),
      ],
    );
  }
}

class _EntryEdit {
  const _EntryEdit({required this.text, required this.speaker});

  final String text;
  final String speaker;
}

class _EntryEditDialog extends StatefulWidget {
  const _EntryEditDialog({required this.entry});

  final _RawEntry entry;

  @override
  State<_EntryEditDialog> createState() => _EntryEditDialogState();
}

class _EntryEditDialogState extends State<_EntryEditDialog> {
  late final TextEditingController _text = TextEditingController(
    text: widget.entry.text,
  );
  late var _speaker = widget.entry.speaker ?? 'them';

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('修改'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: _text, maxLines: 4),
          if (widget.entry.kind == 'line')
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('自己'),
              value: _speaker == 'me',
              onChanged: (value) =>
                  setState(() => _speaker = value ? 'me' : 'them'),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(
            context,
            _EntryEdit(text: _text.text, speaker: _speaker),
          ),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
