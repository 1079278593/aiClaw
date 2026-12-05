import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';

/// 点图看大图。
///
/// 只做一件事：全屏展示一张图，支持双指缩放和拖动。不带删除、替换之类的操作——
/// 那些入口在相册的格子上（长按弹出），大图这一层只负责「看清楚」。
class ImageViewerPage extends StatelessWidget {
  const ImageViewerPage({
    super.key,
    required this.controller,
    required this.path,
    this.title,
  });

  final AppController controller;

  /// 相对数据根的路径，交给 `/api/image` 读。
  final String path;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final uri = apiUri(controller.baseUrl, '/api/image', {'path': path});
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: title == null || title!.trim().isEmpty ? null : Text(title!),
      ),
      body: InteractiveViewer(
        minScale: 1,
        maxScale: 4,
        child: Center(
          child: Image.network(
            uri.toString(),
            headers: controller.token.isEmpty
                ? null
                : {'Authorization': 'Bearer ${controller.token}'},
            fit: BoxFit.contain,
            loadingBuilder: (context, child, progress) {
              if (progress == null) return child;
              return const SizedBox(
                width: 32,
                height: 32,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white54),
              );
            },
            errorBuilder: (context, error, stackTrace) => const Center(
              child: Icon(Icons.broken_image_outlined, color: Colors.white38, size: 48),
            ),
          ),
        ),
      ),
    );
  }
}
