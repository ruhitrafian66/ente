import "package:flutter/material.dart";

/// Offline fork: a static picture. Upstream played a Rive animation here;
/// the fork has no Rive library.
class EmptyStateIllustration extends StatelessWidget {
  const EmptyStateIllustration({
    required this.assetPath,
    required this.size,
    super.key,
  });

  final String assetPath;
  final Size size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size.width,
      height: size.height,
      child: Image.asset(assetPath, fit: BoxFit.contain),
    );
  }
}
