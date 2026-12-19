import 'package:material_ui/material_ui.dart';

import '../core/badge_pack.dart';

class SourceBadge extends StatelessWidget {
  const SourceBadge(this.label, this.pack, {super.key});
  final String label;
  final BadgePack pack;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: pack,
    builder: (context, _) {
      final id = badgeFiles[label]!;
      final height = MediaQuery.textScalerOf(context).scale(21);
      Widget bundled() => Image.asset(
        'assets/badges/$id.webp',
        height: height,
        semanticLabel: label,
        errorBuilder: (_, _, _) => Text(label),
      );
      final file = pack.image(id);
      return file == null
          ? bundled()
          : Image.file(
              file,
              height: height,
              semanticLabel: label,
              errorBuilder: (_, _, _) => bundled(),
            );
    },
  );
}
