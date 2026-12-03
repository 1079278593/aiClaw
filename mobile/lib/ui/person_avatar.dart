import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
/// 人物头像：有图用圆图，没有则用首字（与人物列表一致）。
class PersonAvatar extends StatelessWidget {
  const PersonAvatar({
    super.key,
    required this.controller,
    required this.name,
    this.avatarPath,
    this.bytes,
    this.size = 38,
    this.onTap,
    this.onLongPress,
    this.glyphPlaceholder = false,
  });

  final AppController controller;
  final String name;
  final String? avatarPath;
  final Uint8List? bytes;
  final double size;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 档案头像空态用图标，不用名字首字。列表仍用首字。
  final bool glyphPlaceholder;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final trimmed = name.trim();
    final initial = trimmed.isEmpty ? '?' : String.fromCharCode(trimmed.runes.first);
    final child = ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: _image(context, initial) ??
            (glyphPlaceholder ? _glyph(scheme) : _initial(context, initial, scheme)),
      ),
    );
    if (onTap == null && onLongPress == null) return child;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        customBorder: const CircleBorder(),
        child: child,
      ),
    );
  }

  Widget _glyph(ColorScheme scheme) {
    return ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Icon(Icons.person_outline, size: size * 0.46, color: scheme.onSurfaceVariant),
    );
  }

  Widget _initial(BuildContext context, String initial, ColorScheme scheme) {
    return ColoredBox(
      color: scheme.primaryContainer,
      child: Center(
        child: Text(
          initial,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: scheme.onPrimaryContainer,
                fontSize: size * 0.38,
              ),
        ),
      ),
    );
  }

  Widget? _image(BuildContext context, String initial) {
    if (bytes != null) {
      return Image.memory(bytes!, fit: BoxFit.cover);
    }
    final path = avatarPath?.trim();
    if (path == null || path.isEmpty || controller.baseUrl.isEmpty) return null;
    final uri = apiUri(controller.baseUrl, '/api/image', {'path': path});
    final scheme = Theme.of(context).colorScheme;
    return Image.network(
      uri.toString(),
      key: ValueKey(path),
      headers: controller.token.isEmpty ? null : {'Authorization': 'Bearer ${controller.token}'},
      fit: BoxFit.cover,
      errorBuilder: (context, error, stackTrace) =>
          glyphPlaceholder ? _glyph(scheme) : _initial(context, initial, scheme),
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return ColoredBox(
          color: scheme.surfaceContainerHighest,
          child: const Center(child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))),
        );
      },
    );
  }
}

class PersonFactRow {
  PersonFactRow(this.key, this.value);
  final String key;
  final String value;

  static List<PersonFactRow> fromJson(Object? raw) {
    if (raw is! List) return const [];
    final out = <PersonFactRow>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final key = '${item['key'] ?? ''}'.trim();
      final value = '${item['value'] ?? ''}'.trim();
      if (key.isEmpty || value.isEmpty) continue;
      out.add(PersonFactRow(key, value));
    }
    return out;
  }
}

class PersonPhotoRef {
  PersonPhotoRef.fromJson(Map<String, Object?> json)
      : id = '${json['id'] ?? ''}',
        path = '${json['path'] ?? ''}',
        note = '${json['note'] ?? ''}'.trim();

  final String id;
  final String path;
  final String note;
}