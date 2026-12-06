import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import '../src/reflection_body.dart';
import 'reflections_chat_sheet.dart';
import 'ai_theme.dart';
import 'voice_input.dart';
import 'widgets/ai_dialogs.dart';
import 'image_crop_page.dart';
import 'widgets/ai_states.dart';

class ReflectionPage extends StatefulWidget {
  const ReflectionPage({
    super.key,
    required this.controller,
    this.path,
    this.folder = 'inbox',
  });

  final AppController controller;
  final String? path;
  final String folder;

  @override
  State<ReflectionPage> createState() => _ReflectionPageState();
}

class _ReflectionPageState extends State<ReflectionPage> {
  final _title = TextEditingController();
  final _body = TextEditingController();
  final _titleFocus = FocusNode();
  /// 正文每一段文字自己的焦点节点。
  ///
  /// 以前只有第一段拿到显式 `FocusNode`，其余交给 `TextField` 内部创建。片段
  /// 数量一变（删掉一张图、插入一条录音），子节点按位置重排，内部节点头就跟着
  /// 错位，键盘会在「删完附件」这一下直接掉下去。节点由页面持有、按段的下标
  /// 对齐，重排后焦点还在原来那一段上。
  final List<FocusNode> _pieceFocusNodes = [];
  final _recorder = AudioRecorder();
  final _player = AudioPlayer();
  final _picker = ImagePicker();

  String _path = '';
  String? _error;
  var _loading = false;
  var _dirty = false;
  var _saving = false;
  var _saveFailed = false;
  var _recording = false;
  var _uploadingMedia = false;
  /// 这一条录音正在识别。
  var _transcribing = false;
  String? _transportSrc;
  String? _loadedSrc;
  StreamSubscription<PlayerState>? _playerSub;
  Timer? _debounce;
  List<ReflectionPiece> _pieces = [ReflectionPiece.text('')];
  List<TextEditingController> _pieceControllers = [];
  int _pieceKey = 0;

  /// 附件右侧那个看不见的字符位。
  ///
  /// 备忘录里图片/录音是 `NSTextAttachment`，在文字流里占一个字符位，
  /// 所以「光标放在附件右边按删除」能删掉它。Flutter 的软键盘没有这个概念：
  /// iOS 的 `deleteBackward` 只在输入框非空且光标不在 0 时才发编辑事件
  /// （flutter/flutter#191015），光标正好卡在附件后面时，按删除什么都不会发生。
  ///
  /// 折中办法是给「紧跟在附件后面的那段文字」开头补一个零宽空格：它在视觉上
  /// 不存在，但在文字流里是一个真字符，删除键能吃掉它，于是我们能收到一次
  /// 文本变更，用它等价地表示「用户删到了附件边界」。存盘前一律去掉。
  static const _sentinel = '\u200b';

  /// 已经「被删除键选中」的附件（存 raw，片段重排后仍能对上），等第二次删除。
  String? _armedAttachment;
  Timer? _armedReset;
  bool _restoringSentinel = false;
  /// 每段文字上一次的控制器内容，用来判断「这次是不是正好删掉了占位字符」。
  List<String> _lastTexts = [];
  final Map<String, String> _localAudio = {};
  final Map<String, Duration> _audioDuration = {};
  final Map<String, Uint8List> _imageBytes = {};
  final Set<String> _imageLoading = {};
  static const _autosaveDelay = Duration(milliseconds: 1000);
  static final _audioBlockRe = RegExp(
    r'^:::aiclaw-audio\[([^\]]*)\]\r?\n([\s\S]*?)^:::[ \t]*$',
    multiLine: true,
  );

  @override
  void initState() {
    super.initState();
    _path = widget.path ?? '';
    _title.addListener(_onEdited);
    _body.addListener(_onEdited);
    _titleFocus.addListener(_onFocusChanged);
    _playerSub = _player.playerStateStream.listen((_) {
      if (mounted) setState(() {});
    });
    _reloadPieces();
    if (_path.isNotEmpty) {
      _load();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _armedReset?.cancel();
    _playerSub?.cancel();
    _title.removeListener(_onEdited);
    _body.removeListener(_onEdited);
    _titleFocus.removeListener(_onFocusChanged);
    for (final controller in _pieceControllers) {
      controller.dispose();
    }
    for (final node in _pieceFocusNodes) {
      node.dispose();
    }
    unawaited(_recorder.dispose());
    unawaited(_player.dispose());
    _title.dispose();
    _body.dispose();
    _titleFocus.dispose();
    super.dispose();
  }

  /// 正文里还有没有光标。用它决定顶栏显示「完成」还是「拿去问」。
  var _editing = false;

  /// 正文第一段的焦点节点。其余段落由 [_focusNodeAt] 按需创建。
  FocusNode get _bodyFocus => _focusNodeAt(0);

  FocusNode _focusNodeAt(int index) {
    while (_pieceFocusNodes.length <= index) {
      final node = FocusNode();
      node.addListener(_onFocusChanged);
      _pieceFocusNodes.add(node);
    }
    return _pieceFocusNodes[index];
  }

  void _onFocusChanged() {
    final editing = _titleFocus.hasFocus || _pieceFocusNodes.any((node) => node.hasFocus);
    if (editing == _editing) return;
    if (mounted) setState(() => _editing = editing);
  }

  /// 收起键盘，把整页还给正文。
  ///
  /// 以前这个页面只能靠「点右上角返回 / 离开页面」来收键盘，因为在页面里
  /// 长按、滑动、点空白都不会丢焦点：正文不是居中的单行输入框，
  /// 用户想读完一段就得先离开。这里补三条主流做法里最不占地方的那些
  /// （见 `mobile/docs/client_surfaces.md`）：
  /// 1. 滚动正文时收键盘（`NotificationListener`）；
  /// 2. 点正文之外的留白（`onTapOutside`）；
  /// 3. 键盘上方那个「完成」（`TextInputAction.done`）。
  void _dismissKeyboard() {
    _titleFocus.unfocus();
    for (final node in _pieceFocusNodes) {
      node.unfocus();
    }
  }

  void _onEdited() {
    if (_loading) return;
    _dirty = true;
    _saveFailed = false;
    if (mounted) setState(() {});
    _debounce?.cancel();
    _debounce = Timer(_autosaveDelay, () {
      unawaited(_save(quiet: true));
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final payload = await widget.controller.api.getJson(
        apiUri(widget.controller.baseUrl, '/api/reflections/content', {
          'path': _path,
        }),
        token: widget.controller.token,
      );
      final reflection = payload['reflection'];
      if (reflection is! Map) throw ApiException(500, '无效响应');
      final map = Map<String, Object?>.from(reflection);
      if (!mounted) return;
      _title.removeListener(_onEdited);
      _body.removeListener(_onEdited);
      setState(() {
        _path = '${map['path'] ?? _path}';
        _title.text = '${map['title'] ?? ''}';
        _body.text = '${map['body'] ?? ''}';
        _loading = false;
        _dirty = false;
        _saveFailed = false;
      });
      _title.addListener(_onEdited);
      _body.addListener(_onEdited);
      _reloadPieces();
      if (mounted) setState(() {});
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  Future<bool> _flush() async {
    _debounce?.cancel();
    _debounce = null;
    if (!_dirty && !_saving) return true;
    return _save(quiet: true);
  }

  Future<bool> _save({required bool quiet}) async {
    _syncBodyFromPieceControllers();
    final rawTitle = _title.text.trim();
    final body = _body.text;
    final title = rawTitle.isNotEmpty
        ? rawTitle
        : (body.trim().isNotEmpty ? '未命名心得' : '');
    if (title.isEmpty && body.trim().isEmpty) {
      _dirty = false;
      if (mounted) setState(() {});
      return true;
    }
    if (_saving) {
      while (_saving) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (!_dirty) return !_saveFailed;
    }
    if (!mounted) return false;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      final creating = _path.isEmpty;
      final payload = await widget.controller.api.sendJson(
        creating ? 'POST' : 'PUT',
        apiUri(
          widget.controller.baseUrl,
          creating ? '/api/reflections' : '/api/reflections/content',
        ),
        token: widget.controller.token,
        body: {
          if (!creating) 'path': _path,
          'title': title,
          'body': body,
          if (creating)
            'folder': widget.folder.isEmpty ? 'inbox' : widget.folder,
        },
      );
      final reflection = payload['reflection'];
      if (reflection is Map) {
        _path = '${reflection['path'] ?? _path}';
        final savedTitle = '${reflection['title'] ?? title}';
        if (_title.text.trim().isEmpty && savedTitle.isNotEmpty) {
          _title.removeListener(_onEdited);
          _title.text = savedTitle;
          _title.addListener(_onEdited);
        }
      }
      _dirty = false;
      if (!mounted) return true;
      setState(() {});
      return true;
    } on ApiException catch (error) {
      _saveFailed = true;
      if (!mounted) return false;
      setState(() {});
      if (!quiet) {
        showApiError(context, error);
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<String?> _ensurePath() async {
    await _flush();
    if (_path.isNotEmpty) return _path;
    if (_title.text.trim().isEmpty) {
      _title.removeListener(_onEdited);
      _title.text = '未命名心得';
      _title.addListener(_onEdited);
    }
    _dirty = true;
    final ok = await _save(quiet: false);
    if (!ok || _path.isEmpty) return null;
    return _path;
  }

  void _insertAtCaret(String text) {
    final value = _body.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : start;
    final before = value.text.substring(0, start);
    final after = value.text.substring(end);
    var prefix = '';
    if (before.isNotEmpty && !before.endsWith('\n\n')) {
      prefix = before.endsWith('\n') ? '\n' : '\n\n';
    }
    final suffix = after.startsWith('\n') ? '' : '\n\n';
    final inserted = '$prefix$text$suffix';
    final next = '$before$inserted$after';
    final cursor = before.length + inserted.length;
    _body.removeListener(_onEdited);
    _body.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: cursor),
    );
    _body.addListener(_onEdited);
    _reloadPieces();
    _onEdited();
  }

  void _reloadPieces() {
    final next = splitReflectionBody(_body.text);
    final key = reflectionPiecesKey(next);
    _pieces = next;
    final textPieces = next.where((piece) => piece.kind == 'text').toList();
    if (key == _pieceKey && _pieceControllers.length == textPieces.length) {
      for (var index = 0; index < textPieces.length; index++) {
        final desired = _controllerTextFor(index, textPieces[index]);
        final current = _pieceControllers[index].text;
        if (_stripSentinel(current) != _stripSentinel(desired)) {
          _setControllerText(_pieceControllers[index], desired);
        }
        _lastTexts[index] = _pieceControllers[index].text;
      }
      return;
    }
    final retired = _pieceControllers;
    _pieceKey = key;
    _pieceControllers = [];
    _lastTexts = [];
    for (var index = 0; index < textPieces.length; index++) {
      final controller = TextEditingController(text: _controllerTextFor(index, textPieces[index]));
      controller.addListener(() => _onPieceText(controller));
      _pieceControllers.add(controller);
      _lastTexts.add(controller.text);
    }
    for (final piece in next.where((piece) => piece.kind == 'audio')) {
      unawaited(_ensureDuration(piece));
    }
    for (final piece in next.where((piece) => piece.kind == 'image')) {
      unawaited(_ensureImageBytes(piece));
    }
    if (retired.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final controller in retired) {
        if (!_pieceControllers.contains(controller)) controller.dispose();
      }
    });
  }

  /// 第 [textIndex] 段文字前面紧挨着的那张附件。没有就是 null。
  ///
  /// 只有紧贴附件的那一段文字才需要占位字符，别处不要动，否则每一段都多一个
  /// 光标位，正文的换行与缩进就会凭空变样。
  ReflectionPiece? _attachmentBefore(int textIndex) {
    var seen = 0;
    ReflectionPiece? previous;
    for (final piece in _pieces) {
      if (piece.kind == 'text') {
        if (seen == textIndex) {
          return previous != null && previous.kind != 'text' ? previous : null;
        }
        seen += 1;
      }
      previous = piece;
    }
    return null;
  }

  /// 控制器里应该放什么：需要挡删除键的那一段，前面补一个零宽空格。
  String _controllerTextFor(int textIndex, ReflectionPiece piece) {
    final text = _stripSentinel(piece.text);
    if (_attachmentBefore(textIndex) == null) return text;
    return '$_sentinel$text';
  }

  static String _stripSentinel(String raw) =>
      raw.startsWith(_sentinel) ? raw.substring(1) : raw;

  void _setControllerText(TextEditingController controller, String text) {
    _restoringSentinel = true;
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _restoringSentinel = false;
  }

  void _syncBodyFromPieceControllers() {
    if (_pieceControllers.isEmpty) return;
    var textIndex = 0;
    final next = <ReflectionPiece>[];
    for (final piece in _pieces) {
      if (piece.kind != 'text') {
        next.add(piece);
        continue;
      }
      final controller =
          textIndex < _pieceControllers.length ? _pieceControllers[textIndex] : null;
      textIndex += 1;
      next.add(controller != null ? piece.withText(_stripSentinel(controller.text)) : piece);
    }
    _pieces = next;
    final composed = composeReflectionBody(next);
    if (composed.trim().isEmpty && _body.text.trim().isNotEmpty) return;
    if (_body.text == composed) return;
    _body.removeListener(_onEdited);
    _body.text = composed;
    _body.addListener(_onEdited);
  }

  void _onPieceText(TextEditingController controller) {
    if (!_pieceControllers.contains(controller)) return;
    if (_restoringSentinel) return;
    final index = _pieceControllers.indexOf(controller);
    final raw = controller.text;
    final before = index < _lastTexts.length ? _lastTexts[index] : '';
    if (raw == before) {
      // 文字没变，只是光标动了。段首那一格让给占位字符，见 `_nudgeCaret`。
      _nudgeCaret(controller);
      return;
    }
    _lastTexts[index] = raw;
    final preceding = _attachmentBefore(index);

    // 占位字符被吃掉了 = 删除键按到了附件边界。
    // 只认「正好少一个字符、且少的是开头那个」这一种，整段选中删除不算。
    if (preceding != null && before.startsWith(_sentinel) && raw == before.substring(1)) {
      final armed = _armedAttachment;
      if (armed != null && armed == preceding.raw) {
        // 第二次：真的删掉，与备忘录「再次点删除才移除」一致。
        _clearArmed();
        _removeAttachment(preceding);
        return;
      }
      _armAttachment(preceding);
      _restoreSentinel(index, controller, raw);
      _onPieceTextChanged();
      return;
    }

    if (_armedAttachment != null) _clearArmed();
    // 整段清空、选中删除、或输入法组词期间，占位字符也可能一起没了：补回去，
    // 否则这一段从此再也接不到「删到边界」这一下。组词中不能动文本（会把候选
    // 打断），所以等这一轮输入落定后再补。
    if (preceding != null && !raw.startsWith(_sentinel)) {
      if (controller.value.composing.isValid) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _restoringSentinel) return;
          if (!_pieceControllers.contains(controller)) return;
          if (controller.value.composing.isValid) return;
          if (controller.text.startsWith(_sentinel)) return;
          if (_attachmentBefore(_pieceControllers.indexOf(controller)) == null) return;
          _restoreSentinel(
            _pieceControllers.indexOf(controller),
            controller,
            controller.text,
          );
        });
      } else {
        _restoreSentinel(index, controller, raw);
      }
    }
    _onPieceTextChanged();
  }

  /// 光标落在段首时往右挪一格，站到占位字符后面。
  ///
  /// 零宽空格不占视觉位置，所以往后挪一格，看起来什么也没变（它仍在第一个
  /// 可见字符之前）；但光标在它前面按删除，iOS 什么都不会发生（偏移 0 没有
  /// 可删的字符）。挪过去以后，这一下删除正好落在占位字符上，等同于「删到了
  /// 附件边界」。
  void _nudgeCaret(TextEditingController controller) {
    if (!controller.text.startsWith(_sentinel)) return;
    final selection = controller.selection;
    if (!selection.isValid || !selection.isCollapsed) return;
    if (selection.baseOffset != 0) return;
    controller.selection = const TextSelection.collapsed(offset: 1);
  }

  /// 把零宽占位字符补回段首，光标跟着往右挪一位，位置看起来没变。
  void _restoreSentinel(int index, TextEditingController controller, String text) {
    final selection = controller.selection;
    final base = selection.isValid ? selection.baseOffset : text.length;
    final restored = '$_sentinel$text';
    _restoringSentinel = true;
    controller.value = TextEditingValue(
      text: restored,
      selection: TextSelection.collapsed(offset: (base + 1).clamp(0, restored.length)),
    );
    _restoringSentinel = false;
    _lastTexts[index] = controller.text;
  }

  void _onPieceTextChanged() {
    var textIndex = 0;
    final next = <ReflectionPiece>[];
    for (final piece in _pieces) {
      if (piece.kind != 'text') {
        next.add(piece);
        continue;
      }
      final current = textIndex < _pieceControllers.length ? _pieceControllers[textIndex] : null;
      textIndex += 1;
      next.add(current != null ? piece.withText(_stripSentinel(current.text)) : piece);
    }
    _pieces = next;
    final composed = composeReflectionBody(next);
    if (_body.text == composed) return;
    _body.removeListener(_onEdited);
    _body.text = composed;
    _body.addListener(_onEdited);
    _onEdited();
  }

  /// 附件被删除键选中：画出选中态，等第二次删除或超时自己松手。
  void _armAttachment(ReflectionPiece piece) {
    _armedReset?.cancel();
    _armedReset = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      _armedReset = null;
      if (_armedAttachment == null) return;
      setState(() => _armedAttachment = null);
    });
    setState(() => _armedAttachment = piece.raw);
  }

  void _clearArmed() {
    _armedReset?.cancel();
    _armedReset = null;
    if (_armedAttachment == null) return;
    if (mounted) {
      setState(() => _armedAttachment = null);
    } else {
      _armedAttachment = null;
    }
  }

  /// 删除键触发的移除：不留确认框。选中态本身就是那一次确认。
  void _removeAttachment(ReflectionPiece piece) {
    if (piece.kind == 'audio') {
      unawaited(_removeAudioPiece(piece));
    } else if (piece.kind == 'image') {
      unawaited(_removeImagePiece(piece));
    }
  }

  /// 附件没了以后把光标捡回来。
  ///
  /// 删掉一张图/一条录音，前后的两段文字会合成一段：段落下标整体前移，
  /// 原来那个 `FocusNode` 不在树上了，键盘就会跟着掉下去。这里按删除点
  /// 重新找到「现在该是哪一段」，把焦点和光标都放回去。
  void _focusBodyAt(int offset) {
    var cursor = offset < 0 ? 0 : offset;
    var textIndex = 0;
    for (final piece in _pieces) {
      if (piece.kind != 'text') continue;
      final length = piece.text.length;
      final inThis = cursor <= length;
      if (inThis && textIndex < _pieceControllers.length) {
        final controller = _pieceControllers[textIndex];
        final leading = controller.text.startsWith(_sentinel) ? 1 : 0;
        final at = (cursor + leading).clamp(0, controller.text.length);
        final node = _focusNodeAt(textIndex);
        node.requestFocus();
        controller.selection = TextSelection.collapsed(offset: at);
        return;
      }
      cursor -= length;
      textIndex += 1;
    }
  }

  String _resolveMediaPath(String src) {
    final normalized = src.replaceAll('\\', '/').trim();
    if (normalized.isEmpty || _path.isEmpty) return '';
    if (normalized.startsWith('reflections/')) return normalized;
    final slash = _path.lastIndexOf('/');
    final dir = slash == -1 ? '' : _path.substring(0, slash + 1);
    if (normalized.startsWith('./')) return '$dir${normalized.substring(2)}';
    return '$dir$normalized';
  }

  Future<void> _pickImage() async {
    final picked = await _picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 2048,
      maxHeight: 2048,
      imageQuality: 88,
    );
    if (picked == null) return;
    final raw = await picked.readAsBytes();
    if (raw.length > 20 * 1024 * 1024) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('图片太大（超过 20MB）')),
      );
      return;
    }
    if (!mounted) return;
    final cropped = await Navigator.of(context).push<CroppedImage>(
      MaterialPageRoute<CroppedImage>(
        builder: (_) => ImageCropPage(bytes: raw, mime: 'image/jpeg'),
      ),
    );
    if (cropped == null || !mounted) return;
    final notePath = await _ensurePath();
    if (notePath == null) return;
    setState(() => _uploadingMedia = true);
    try {
      final payload = await widget.controller.api.postMultipart(
        apiUri(widget.controller.baseUrl, '/api/reflections/media'),
        token: widget.controller.token,
        fields: {'path': notePath, 'kind': 'image'},
        files: [
          (
            filename: cropped.mime == 'image/png' ? 'image.png' : 'image.jpg',
            bytes: cropped.bytes,
            mime: cropped.mime,
          ),
        ],
        fileField: 'file',
      );
      final marker = '${payload['marker'] ?? ''}';
      if (marker.isEmpty) throw ApiException(500, '上传失败');
      _insertAtCaret(marker);
    } on ApiException catch (error) {
      if (!mounted) return;
      showApiError(context, error);
    } finally {
      if (mounted) setState(() => _uploadingMedia = false);
    }
  }

  Future<void> _toggleRecord() async {
    if (_recording) {
      await _stopRecord();
      return;
    }
    final notePath = await _ensurePath();
    if (notePath == null) return;
    final hasMic = await _recorder.hasPermission();
    if (!hasMic) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('需要麦克风权限')));
      return;
    }
    final dir = await getTemporaryDirectory();
    final filePath =
        '${dir.path}/reflection_${DateTime.now().millisecondsSinceEpoch}.m4a';
    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 64000,
        numChannels: 1,
      ),
      path: filePath,
    );
    if (!mounted) return;
    setState(() => _recording = true);
  }

  Future<void> _stopRecord() async {
    final recordedPath = await _recorder.stop();
    if (!mounted) return;
    setState(() => _recording = false);
    if (recordedPath == null || recordedPath.isEmpty) return;
    final notePath = await _ensurePath();
    if (notePath == null) return;
    setState(() => _uploadingMedia = true);
    try {
      final bytes = await File(recordedPath).readAsBytes();
      // 先识别再上传：识别结果要跟音频一起落库（`transcript` 字段），
      // 顺序反过来的话就得先传音频、再补写一次，多一次请求且中间状态不一致。
      //
      // 识别失败不阻塞音频上传：录音本身是有价值的，字可以以后再补，
      // 但用户按了录音却发现「什么都没存上」会直接丢掉这段内容。
      final transcript = await _transcribeForReflection(bytes);
      final payload = await widget.controller.api.postMultipart(
        apiUri(widget.controller.baseUrl, '/api/reflections/media'),
        token: widget.controller.token,
        fields: {
          'path': notePath,
          'kind': 'audio',
          if (transcript.isNotEmpty) 'transcript': transcript,
        },
        files: [
          (
            filename: 'voice.m4a',
            bytes: Uint8List.fromList(bytes),
            mime: 'audio/mp4',
          ),
        ],
        fileField: 'file',
      );
      final marker = '${payload['marker'] ?? ''}';
      if (marker.isEmpty) throw ApiException(500, '上传失败');
      _insertAtCaret(marker);
    } on ApiException catch (error) {
      if (!mounted) return;
      showApiError(context, error);
    } finally {
      try {
        await File(recordedPath).delete();
      } catch (_) {}
      if (mounted) {
        setState(() {
          _uploadingMedia = false;
          _transcribing = false;
        });
      }
    }
  }

  /// 心得页的识别：失败只提示，返回空字符串让音频照常上传。
  Future<String> _transcribeForReflection(Uint8List bytes) async {
    setState(() => _transcribing = true);
    try {
      final outcome = await transcribeVoice(
        client: widget.controller.asr,
        baseUrl: widget.controller.baseUrl,
        token: widget.controller.token,
        bytes: bytes,
      );
      if (outcome.isEmpty) return '';
      return outcome.text;
    } on ApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('语音识别失败：${error.message}，音频已保存')),
        );
      }
      return '';
    } catch (error) {
      // 音频本身还有价值：识别这条路出事也要放行上传，别让整条记录丢掉。
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('语音识别失败：$error，音频已保存')),
        );
      }
      return '';
    } finally {
      if (mounted) setState(() => _transcribing = false);
    }
  }

  Future<void> _usePlaybackSession() async {
    final session = await AudioSession.instance;
    // defaultToSpeaker 只能配 playAndRecord。配在 playback 上会得到 OSStatus -50。
    await session.configure(const AudioSessionConfiguration(
      avAudioSessionCategory: AVAudioSessionCategory.playback,
      avAudioSessionMode: AVAudioSessionMode.spokenAudio,
    ));
    await session.setActive(true);
  }

  Future<String?> _ensureAudioFile(ReflectionPiece item) async {
    final cached = _localAudio[item.src];
    if (cached != null && File(cached).existsSync()) return cached;
    final mediaPath = _resolveMediaPath(item.src);
    if (mediaPath.isEmpty) return null;
    final bytes = await widget.controller.api.getBytes(
      apiUri(widget.controller.baseUrl, '/api/reflections/media', {'path': mediaPath}),
      token: widget.controller.token,
      errorMessage: '语音加载失败',
    );
    if (bytes.length < 32) throw ApiException(500, '录音文件是空的');
    final dir = await getTemporaryDirectory();
    final safeId = item.id.isEmpty ? '${item.src.hashCode}' : item.id;
    final file = File('${dir.path}/reflection_$safeId.m4a');
    await file.writeAsBytes(bytes, flush: true);
    _localAudio[item.src] = file.path;
    return file.path;
  }

  Future<void> _ensureDuration(ReflectionPiece item) async {
    if (_audioDuration.containsKey(item.src)) return;
    try {
      final path = await _ensureAudioFile(item);
      if (path == null) return;
      final probe = AudioPlayer();
      try {
        await probe.setFilePath(path);
        final duration = probe.duration;
        if (duration != null) _audioDuration[item.src] = duration;
      } finally {
        await probe.dispose();
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  /// 图片只按 src 取一次，之后重绘直接用内存里的字节，避免每次 setState 重下载。
  Future<void> _ensureImageBytes(ReflectionPiece item) async {
    if (_imageBytes.containsKey(item.src) || _imageLoading.contains(item.src)) return;
    final mediaPath = _resolveMediaPath(item.src);
    if (mediaPath.isEmpty) return;
    _imageLoading.add(item.src);
    try {
      final bytes = await widget.controller.api.getBytes(
        apiUri(widget.controller.baseUrl, '/api/reflections/media', {
          'path': mediaPath,
        }),
        token: widget.controller.token,
        errorMessage: '图片加载失败',
      );
      if (!mounted) return;
      setState(() => _imageBytes[item.src] = bytes);
    } catch (_) {
      // 下次重建还能再试
    } finally {
      _imageLoading.remove(item.src);
    }
  }

  Future<void> _loadSource(ReflectionPiece item, String path) async {
    if (_loadedSrc == item.src && _player.duration != null) return;
    await _player.setFilePath(path);
    _loadedSrc = item.src;
    final duration = _player.duration;
    if (duration != null) _audioDuration[item.src] = duration;
  }

  Future<void> _togglePlay(ReflectionPiece item) async {
    _transportSrc = item.src;
    if (_loadedSrc == item.src && _player.playing) {
      await _player.pause();
      if (mounted) setState(() {});
      return;
    }
    try {
      await _usePlaybackSession();
      final path = await _ensureAudioFile(item);
      if (path == null) throw ApiException(404, '找不到录音');
      await _loadSource(item, path);
      await _player.play();
      if (mounted) setState(() {});
    } catch (error) {
      if (!mounted) return;
      final message = error is ApiException ? error.message : '无法播放：$error';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _seekBy(ReflectionPiece item, int seconds) async {
    _transportSrc = item.src;
    try {
      await _usePlaybackSession();
      final path = await _ensureAudioFile(item);
      if (path == null) throw ApiException(404, '找不到录音');
      await _loadSource(item, path);
      final duration = _player.duration ?? _audioDuration[item.src] ?? Duration.zero;
      var next = _player.position + Duration(seconds: seconds);
      if (next < Duration.zero) next = Duration.zero;
      if (duration > Duration.zero && next > duration) next = duration;
      await _player.seek(next);
      if (!_player.playing) await _player.play();
      if (mounted) setState(() {});
    } catch (error) {
      if (!mounted) return;
      final message = error is ApiException ? error.message : '无法播放：$error';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _ask() async {
    final ok = await _flush();
    if (!ok || _path.isEmpty) {
      if (mounted && _path.isEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('请先写下内容')));
      }
      return;
    }
    // 把这篇挂成「正在看」的上下文。
    //
    // 原来这里借道 `openDocumentAt`，那条路走 `/api/documents/content`，只认
    // `knowledge_base/` 与 `distill/`；心得文件必然返回「Document path not allowed」，
    // 于是点「拿去问」只见一句「无法附带该心得」。改成直接挂上下文，不碰文档预览。
    //
    // 会话也用心得那个固定会话：这一屏的「问」是接着心得对话往下说，
    // 不是另起一个新会话——否则用户会看到两个互不相干的聊天记录。
    await widget.controller.attachReflectionContext(
      _path,
      title: _title.text.trim(),
    );
    try {
      final sessionId = await widget.controller.openReflectionsSession();
      if (!mounted) return;
      if (sessionId == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法打开心得对话')));
        return;
      }
      await showReflectionsChat(context, widget.controller);
    } on ApiException catch (error) {
      if (!mounted) return;
      showApiError(context, error);
    }
  }

  String get _statusText {
    if (_recording) return '录音中…';
    if (_uploadingMedia) return '上传中…';
    if (_saving) return '保存中…';
    if (_saveFailed) return '保存失败';
    if (_dirty) return '未保存';
    if (_path.isNotEmpty) return '已保存';
    return '';
  }

  /// 保存状态文字的颜色：只有失败才升级成错误色，其余都用最浅一档灰。
  Color _statusColor(BuildContext context) {
    if (_saveFailed) return Theme.of(context).colorScheme.error;
    return AiTokens.of(context).muted;
  }

  /// 边缘侧滑是否放行。
  ///
  /// 不能直接写 `canPop: false`：Flutter 的 `CupertinoRouteTransitionMixin`
  /// 把 `popGestureEnabled` 与 `canPop` 绑在一起，`canPop` 为假时**整个手势都
  /// 不识别**——表现为「这一页没有侧滑返回」，而不是「滑了会被拦下」。
  /// 于是它成了几种页面里唯一不能侧滑的那一个，看起来像被刻意区别对待。
  ///
  /// 也不能写成 `!_dirty`：这个页面每敲一个字就 `_dirty = true`，而「正在
  /// 编辑」恰好是最常见的状态。那样写等于「只要在打字就还是滑不动」。
  ///
  /// 唯一要拦住的是**正在录音**：录音必须走到 [_stopRecord] 才会停并上传，
  /// 手势放行会让这半段声音直接没了。除此之外一律放行，和别的页面一致。
  bool get _canPopSwipe => !_recording;

  /// 收尾并离开：停录音、落盘、失败时再问一句。只在不放行手势的那种情形
  /// （正在录音）才会走到这里。
  Future<void> _leave(Object? result) async {
    if (_recording) await _stopRecord();
    final ok = await _flush();
    if (!mounted) return;
    final leave = ok ? true : await _confirmLeave();
    if (!mounted || !leave) return;
    Navigator.of(context).pop(result);
  }

  /// 手势/返回键已经把这页 pop 掉了：再补一次落盘。
  ///
  /// 这一条是放开侧滑的代价，必须补上。手势是系统直接完成的 pop，不会等
  /// [_leave]；而 [_autosaveDelay] 有 1 秒，用户敲完立刻滑走的话，最后那点
  /// 输入还在 debounce 里，随 `dispose` 一起被丢掉。
  ///
  /// 不能复用 [_save]：它开头就 `if (!mounted) return false`，还要靠
  /// `setState` 更新状态栏——页面都不在了，这些都没意义。这里只把当前文本
  /// 发出去，成败都不再打扰用户（想看到「失败」的，是留在本页的情形）。
  Future<void> _saveOnDetach() async {
    if (!_dirty) return;
    _debounce?.cancel();
    _syncBodyFromPieceControllers();
    final body = _body.text;
    final rawTitle = _title.text.trim();
    final title = rawTitle.isNotEmpty
        ? rawTitle
        : (body.trim().isNotEmpty ? '未命名心得' : '');
    if (title.isEmpty && body.trim().isEmpty) return;
    final creating = _path.isEmpty;
    try {
      await widget.controller.api.sendJson(
        creating ? 'POST' : 'PUT',
        apiUri(
          widget.controller.baseUrl,
          creating ? '/api/reflections' : '/api/reflections/content',
        ),
        token: widget.controller.token,
        body: {
          if (!creating) 'path': _path,
          'title': title,
          'body': body,
          if (creating) 'folder': widget.folder.isEmpty ? 'inbox' : widget.folder,
        },
      );
      _dirty = false;
    } on ApiException {
      // 页面已经走了，没有地方能报错。下一次进来仍能看到文件里的旧内容。
    }
  }

  void _onPopInvoked(bool didPop, Object? result) {
    if (didPop) {
      unawaited(_saveOnDetach());
      return;
    }
    unawaited(_leave(result));
  }

  @override
  Widget build(BuildContext context) {
    final titleStyle = Theme.of(context).textTheme.headlineSmall;
    final bodyStyle = Theme.of(context).textTheme.bodyMedium;
    return PopScope(
      canPop: _canPopSwipe,
      onPopInvokedWithResult: _onPopInvoked,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 48,
          title: Text(_title.text.trim().isEmpty ? '心得' : _title.text.trim()),
          actions: [
            if (_statusText.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: AiSpace.half),
                child: Center(
                  // 保存状态是「事实」，不该用和正文同级的灰。用最浅一档
                  // 小字，失败时才升级成错误色（见 _statusColor）。
                  child: Text(
                    _statusText,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: _statusColor(context),
                        ),
                  ),
                ),
              ),
            // 正在打字时顶栏只留「完成」：这一屏的下一步是「把键盘收起来把正文
            // 读完」，而不是插图/录音/拿去问。编辑时再多几个图标，
            // 手指在输入行上，反而点不到、也读不清。
            if (_editing)
              Padding(
                padding: const EdgeInsets.only(right: AiSpace.s1),
                child: TextButton(
                  onPressed: _dismissKeyboard,
                  child: const Text('完成'),
                ),
              )
            else ...[
              IconButton(
                onPressed: _uploadingMedia ? null : _pickImage,
                tooltip: '插入图片',
                icon: const Icon(Icons.image_outlined),
              ),
              IconButton(
                onPressed: _uploadingMedia ? null : _toggleRecord,
                tooltip: _recording ? '结束录音' : '录音',
                icon: Icon(_recording ? Icons.stop_circle_outlined : Icons.mic_none),
                color: _recording ? Theme.of(context).colorScheme.error : null,
              ),
              IconButton(
                onPressed: _ask,
                tooltip: '拿去问',
                icon: const Icon(Icons.chat_bubble_outline),
              ),
            ],
          ],
        ),
        body: _loading
            ? const AiLoading()
            : _error != null
                ? AiErrorState(message: _error!, onRetry: _load)
                : NotificationListener<ScrollNotification>(
                    // 滚动就是在读，不是在写：一滑就收键盘（主流阅读类 App 的做法）。
                    //
                    // 但**只能认用户自己拖出来的滚动**。键盘弹起时视口变矮，
                    // 框架会调 `ensureVisible` 把光标那一行滚进可视区；那也是一次
                    // `ScrollStartNotification`/`ScrollUpdateNotification`，同样会冒泡
                    // 到这里。不加区分时就是死循环：点正文 → 键盘弹起 → 框架滚动
                    // → 这里收键盘 → 键盘落下。表现正是「刚要弹起来又退回去」。
                    //
                    // `dragDetails` 只在手指拖动时非空，框架发起的滚动是 null，
                    // 用它能干净地区分这两件事。
                    onNotification: (notification) {
                      if (notification.depth != 0) return false;
                      if (notification.metrics.axis != Axis.vertical) return false;
                      // `dragDetails` 只在这两种通知上有，且只在手指拖动时非空。
                      final dragged = switch (notification) {
                        ScrollStartNotification(:final dragDetails) =>
                          dragDetails != null,
                        ScrollUpdateNotification(:final dragDetails) =>
                          dragDetails != null,
                        _ => false,
                      };
                      if (!dragged) return false;
                      if (notification is ScrollUpdateNotification ||
                          notification is ScrollStartNotification) {
                        if (FocusManager.instance.primaryFocus != null) {
                          _dismissKeyboard();
                        }
                      }
                      return false;
                    },
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(
                          AiSpace.s2 + AiSpace.half, AiSpace.s1, AiSpace.s2 + AiSpace.half, AiSpace.s4),
                      children: [
                        TextField(
                          controller: _title,
                          focusNode: _titleFocus,
                          style: titleStyle,
                          decoration: aiBorderlessInput(hintText: '标题'),
                          textInputAction: TextInputAction.next,
                          // 点输入框以外的地方收键盘。
                          onTapOutside: (_) => _dismissKeyboard(),
                          onSubmitted: (_) => _bodyFocus.requestFocus(),
                          onChanged: (_) => setState(() {}),
                        ),
                        ..._bodyPieces(bodyStyle),
                        // 录完才识别，所以这里显示的是「正在识别」而不是实时草稿。
                        if (_transcribing)
                          const Padding(
                            padding: EdgeInsets.only(top: AiSpace.s1),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: TranscribingPlaceholder(label: '正在识别这段录音'),
                            ),
                          ),
                        // 正文底部留一块空白可点区：页面比一屏长时，最后一段后面
                        // 没有落脚点，用户想收键盘只能滚到顶栏去点「完成」。
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _dismissKeyboard,
                          child: const SizedBox(height: 120, width: double.infinity),
                        ),
                      ],
                    ),
                  ),
      ),
    );
  }

  List<Widget> _bodyPieces(TextStyle? bodyStyle) {
    var textIndex = 0;
    final children = <Widget>[];
    for (final piece in _pieces) {
      if (piece.kind == 'text') {
        if (textIndex >= _pieceControllers.length) break;
        final controller = _pieceControllers[textIndex];
        final node = _focusNodeAt(textIndex);
        textIndex += 1;
        children.add(TextField(
          controller: controller,
          focusNode: node,
          style: bodyStyle,
          decoration: aiBorderlessInput(
            hintText: textIndex == 1 ? '正文' : null,
            // 非首段是正文中的续段，不要额外内边距把它们撑开。
            contentPadding: textIndex == 1 ? null : EdgeInsets.zero,
          ),
          keyboardType: TextInputType.multiline,
          maxLines: null,
          minLines: textIndex == 1 && _pieces.length == 1 ? 12 : 1,
          // 正文最后一段用「完成」而不是回车换行：键盘上必须有一个能收键盘的键，
          // 否则只能靠去顶栏点，或者离开页面。中间段回车仍然是换行。
          textInputAction: textIndex == _pieceControllers.length
              ? TextInputAction.done
              : TextInputAction.newline,
          onSubmitted: (_) => _dismissKeyboard(),
          onTapOutside: (_) => _dismissKeyboard(),
        ));
      } else if (piece.kind == 'audio') {
        children.add(_audioCard(piece));
      } else if (piece.kind == 'image') {
        children.add(_imageBlock(piece));
      }
    }
    return children;
  }

  Widget _audioCard(ReflectionPiece item) {
    final scheme = Theme.of(context).colorScheme;
    final playing = _loadedSrc == item.src && _player.playing;
    final showTransport = _transportSrc == item.src;
    final when = audioRecordedLabel(item.id);
    final length = formatAudioLength(_audioDuration[item.src]);
    final excerpt = item.transcript.isEmpty ? '无' : item.transcript;
    final small = Theme.of(context).textTheme.bodySmall;
    final armed = _armedAttachment == item.raw;
    return GestureDetector(
      onLongPress: () => unawaited(_showAudioMenu(item)),
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: AiSpace.s1),
        padding: const EdgeInsets.fromLTRB(AiSpace.snug, AiSpace.s1, AiSpace.s1, AiSpace.s1),
        decoration: BoxDecoration(
          // 音频块是「附件」，用真正的卡片色，不要自己判断明暗主题后写死
          // 黑白两种底色——那在切主题时必然会有一方错。
          color: armed
              ? scheme.errorContainer
              : (Theme.of(context).cardTheme.color ?? scheme.surfaceContainerLow),
          borderRadius: BorderRadius.circular(AiRadius.card),
          border: Border.all(
            color: armed ? scheme.error : scheme.outlineVariant,
            width: armed ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.audioTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      if (when.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(when, style: small),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(length, style: small),
                      ),
                    ],
                  ),
                ),
                if (!showTransport)
                  IconButton(
                    tooltip: '播放',
                    onPressed: () => unawaited(_togglePlay(item)),
                    icon: const Icon(Icons.play_arrow_rounded, size: 32),
                  )
                else
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _seekButton(item, -15, Icons.replay_rounded),
                      IconButton(
                        tooltip: playing ? '暂停' : '播放',
                        onPressed: () => unawaited(_togglePlay(item)),
                        icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 32),
                      ),
                      _seekButton(item, 15, Icons.forward_rounded),
                    ],
                  ),
              ],
            ),
            Divider(height: 16, color: scheme.onSurface.withValues(alpha: 0.2)),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('听写文本', style: Theme.of(context).textTheme.labelLarge),
                      const SizedBox(height: 2),
                      Text(
                        excerpt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
                // 长按是「知道了才会用」的手势：录音最常做的事是删掉重录，
                // 藏起来就等于做不到。给一个看得见的入口，长按继续保留。
                IconButton(
                  tooltip: '录音操作',
                  onPressed: () => unawaited(_showAudioMenu(item)),
                  icon: const Icon(Icons.more_horiz, size: 20),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _seekButton(ReflectionPiece item, int seconds, IconData icon) {
    final label = seconds.abs().toString();
    return IconButton(
      tooltip: seconds < 0 ? '倒退 $label 秒' : '前进 $label 秒',
      onPressed: () => unawaited(_seekBy(item, seconds)),
      icon: SizedBox(
        width: 32,
        height: 32,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Icon(icon, size: 28),
            // 这 9 是刻意留在排版阶梯之外的：它不是文字，是嵌在 28px 图标
            // 圆心里的刻度（15 / 30），用 labelSmall 的 11 会盖住箭头。
            Text(label, style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }

  Widget _imageBlock(ReflectionPiece item) {
    final mediaPath = _resolveMediaPath(item.src);
    final bytes = _imageBytes[item.src];
    if (mediaPath.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AiSpace.s1),
        child: Text(item.alt.isEmpty ? '图片' : item.alt),
      );
    }
    if (bytes == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AiSpace.s1),
        child: SizedBox(
          height: 120,
          child: Center(
            child: _imageLoading.contains(item.src)
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('图片无法加载'),
          ),
        ),
      );
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final targetWidth =
        (MediaQuery.sizeOf(context).width * dpr).round().clamp(320, 2048);
    final armed = _armedAttachment == item.raw;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AiSpace.s1),
      child: GestureDetector(
        onLongPress: () => unawaited(_showImageMenu(item)),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AiRadius.card),
            border: armed
                ? Border.all(color: Theme.of(context).colorScheme.error, width: 3)
                : null,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AiRadius.card),
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              cacheWidth: targetWidth,
              gaplessPlayback: true,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showImageMenu(ReflectionPiece item) async {
    final scheme = Theme.of(context).colorScheme;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.delete_outline, color: scheme.error),
              title: Text('删除图片', style: TextStyle(color: scheme.error)),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (action != 'delete' || !mounted) return;
    await _deleteImage(item);
  }

  Future<void> _deleteImage(ReflectionPiece item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除图片'),
        content: const Text('图片会从正文里去掉，文件一起删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _removeImagePiece(item);
  }

  /// 真正移除一张图片（菜单里确认过、或删除键第二次按下）。
  Future<void> _removeImagePiece(ReflectionPiece item) async {
    final body = _body.text;
    final target = item.raw;
    final index = body.indexOf(target);
    if (index == -1) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('找不到对应图片')),
        );
      }
      return;
    }
    // 必须在动正文之前记：图片两侧的两段文字会合成一段，原来那段的焦点节点
    // 从树上掉下来，焦点当场就丢了，之后再问「刚才是不是在编辑」已经问不出来。
    final wasEditing = _titleFocus.hasFocus || _pieceFocusNodes.any((node) => node.hasFocus);
    final next = body.replaceRange(index, index + target.length, '');
    _body.removeListener(_onEdited);
    _body.value = TextEditingValue(text: next);
    _body.addListener(_onEdited);
    _imageBytes.remove(item.src);
    _reloadPieces();
    _onEdited();
    // 同上：片段重排把焦点节点换掉了，把光标送回删除点。
    if (wasEditing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _focusBodyAt(index);
      });
    }
    await _flush();
    final mediaPath = _resolveMediaPath(item.src);
    if (mediaPath.isEmpty) return;
    try {
      await widget.controller.api.sendJson(
        'DELETE',
        apiUri(widget.controller.baseUrl, '/api/reflections/media', {
          'path': mediaPath,
        }),
        token: widget.controller.token,
      );
    } on ApiException catch (error) {
      if (!mounted) return;
      showApiError(context, error);
    }
  }

  /// 改一条语音标记的转写或名称；标记原文变了，界面片段一起重画。
  bool _rewriteAudioMarker(ReflectionPiece item, {String? name, String? transcript}) {
    final body = _body.text;
    RegExpMatch? match;
    for (final candidate in _audioBlockRe.allMatches(body)) {
      final attrs = parseReflectionAttrs(candidate.group(1) ?? '');
      final hit = item.id.isNotEmpty ? attrs['id'] == item.id : attrs['src'] == item.src;
      if (hit) {
        match = candidate;
        break;
      }
    }
    if (match == null) return false;
    final attrs = parseReflectionAttrs(match.group(1) ?? '');
    final replacement = formatAudioBlock(
      id: attrs['id'] ?? item.id,
      src: attrs['src'] ?? item.src,
      name: name ?? attrs['name'] ?? item.name,
      transcript: transcript ?? (match.group(2) ?? '').trim(),
    );
    _body.removeListener(_onEdited);
    _body.value = TextEditingValue(
      text: body.replaceRange(match.start, match.end, replacement),
    );
    _body.addListener(_onEdited);
    _reloadPieces();
    _onEdited();
    return true;
  }

  Future<void> _showAudioMenu(ReflectionPiece item) async {
    final scheme = Theme.of(context).colorScheme;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('重命名'),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.text_fields),
              title: const Text('编辑听写文本'),
              onTap: () => Navigator.pop(context, 'transcript'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: scheme.error),
              title: Text('删除', style: TextStyle(color: scheme.error)),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'rename') await _renameAudio(item);
    if (action == 'transcript') await _editTranscript(item);
    if (action == 'delete') await _deleteAudio(item);
  }

  Future<void> _renameAudio(ReflectionPiece item) async {
    final controller = TextEditingController(text: item.name);
    final next = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('录音名称'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '录音',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (next == null || !mounted) return;
    if (!_rewriteAudioMarker(item, name: next.trim())) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('找不到对应语音块')),
      );
    }
  }

  Future<void> _deleteAudio(ReflectionPiece item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除录音'),
        content: const Text('录音和听写文本都会删掉，原声文件一起删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _removeAudioPiece(item);
  }

  /// 真正移除一条录音（菜单里确认过、或删除键第二次按下）。不再问第二遍。
  Future<void> _removeAudioPiece(ReflectionPiece item) async {
    final body = _body.text;
    RegExpMatch? match;
    for (final candidate in _audioBlockRe.allMatches(body)) {
      final attrs = parseReflectionAttrs(candidate.group(1) ?? '');
      final hit = item.id.isNotEmpty ? attrs['id'] == item.id : attrs['src'] == item.src;
      if (hit) {
        match = candidate;
        break;
      }
    }
    if (match == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('找不到对应语音块')),
        );
      }
      return;
    }
    // 删掉标记即可：占位字符只活在控制器里，正文本身从不写它。
    final wasEditing = _titleFocus.hasFocus || _pieceFocusNodes.any((node) => node.hasFocus);
    final start = match.start;
    final end = match.end;
    final next = body.replaceRange(start, end, '');
    _body.removeListener(_onEdited);
    _body.value = TextEditingValue(text: next);
    _body.addListener(_onEdited);
    if (_loadedSrc == item.src) {
      await _player.stop();
      _loadedSrc = null;
      _transportSrc = null;
    }
    _localAudio.remove(item.src);
    _audioDuration.remove(item.src);
    _reloadPieces();
    _onEdited();
    // 片段重排后原来的焦点节点不在树上了，把光标送回删除点，键盘不掉。
    if (wasEditing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _focusBodyAt(start);
      });
    }
    await _flush();
    final mediaPath = _resolveMediaPath(item.src);
    if (mediaPath.isEmpty) return;
    try {
      await widget.controller.api.sendJson(
        'DELETE',
        apiUri(widget.controller.baseUrl, '/api/reflections/media', {'path': mediaPath}),
        token: widget.controller.token,
      );
    } on ApiException catch (error) {
      if (!mounted) return;
      showApiError(context, error);
    }
  }

  Future<void> _editTranscript(ReflectionPiece item) async {
    final controller = TextEditingController(text: item.transcript);
    final next = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('改转写草稿'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '系统 Speech 无法对已存录音自动重转。可手改草稿，或再录一条。云端精转见后续。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: AiSpace.snug),
            TextField(
              controller: controller,
              maxLines: 4,
              decoration: const InputDecoration(
                hintText: '转写草稿',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (next == null || !mounted) return;
    if (!_rewriteAudioMarker(item, transcript: next.trim())) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('找不到对应语音块')),
      );
    }
  }

  Future<bool> _confirmLeave() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('尚未保存'),
        content: const Text('自动保存尚未完成或失败，离开可能丢失修改。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('留下'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('仍要离开'),
          ),
        ],
      ),
    );
    return result == true;
  }
}
