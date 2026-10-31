import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/http_service.dart';

/// 封面圖：走 HttpService（帶 cookie/UA，twkan 的圖有 Cloudflare 保護）
class CoverImage extends StatefulWidget {
  final String? url;
  final String userAgent;
  const CoverImage({super.key, this.url, this.userAgent = HttpService.desktopUa});

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage> {
  static final Map<String, Uint8List> _cache = {};

  Future<Uint8List?> _fetch() async {
    final url = widget.url;
    if (url == null || url.isEmpty) return null;
    final cached = _cache[url];
    if (cached != null) return cached;
    try {
      final http = Provider.of<HttpService>(context, listen: false);
      final bytes = await http.getBytes(url, userAgent: widget.userAgent);
      _cache[url] = bytes;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _fetch(),
      builder: (context, snap) {
        if (snap.hasData && snap.data != null && snap.data!.isNotEmpty) {
          return Image.memory(
            snap.data!,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _placeholder(),
          );
        }
        if (snap.connectionState == ConnectionState.waiting) {
          return Container(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        return _placeholder();
      },
    );
  }

  Widget _placeholder() => Container(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: const Icon(Icons.book, size: 36),
      );
}
