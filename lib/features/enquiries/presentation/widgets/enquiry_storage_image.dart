import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/enquiry_image_urls.dart';

/// An enquiry reference image from a Storage path (`imagePaths`) or a legacy
/// download URL (`images`); see [enquiryImageUrlProvider].
class EnquiryStorageImage extends ConsumerWidget {
  const EnquiryStorageImage({super.key, required this.imageRef, this.fit = BoxFit.cover});

  final String imageRef;
  final BoxFit fit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    Widget broken() => Icon(Icons.broken_image_outlined, color: color);
    const spinner = Center(child: CircularProgressIndicator(strokeWidth: 2));
    return ref
        .watch(enquiryImageUrlProvider(imageRef))
        .when(
          data: (url) => Image.network(
            url,
            fit: fit,
            loadingBuilder: (context, child, progress) => progress == null ? child : spinner,
            errorBuilder: (context, error, stackTrace) => broken(),
          ),
          loading: () => spinner,
          error: (error, stackTrace) => broken(),
        );
  }
}
