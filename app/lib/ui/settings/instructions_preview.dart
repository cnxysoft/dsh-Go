import 'package:dsh_client/dsh_client.dart' show InstructionPreview;
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';
import 'settings_widgets.dart';

/// Keep the engine's text literal: Markdown rendering would hide parts of the instructions.
class InstructionsPreview extends StatelessWidget {
  const InstructionsPreview.raw(this.path, this.text, {super.key}) : preview = null;

  InstructionsPreview.merged(InstructionPreview result, {super.key})
    : path = null,
      text = result.text,
      preview = result;

  final String? path;
  final String text;
  final InstructionPreview? preview;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final merged = preview;
    final style = AppType.mono(size: 13.5, color: Theme.of(context).colorScheme.onSurface, height: 1.5);

    Widget block(String title, String content) => SettingsSection(
      title: title,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: content.isEmpty ? Text(l.hubInstructionsEmpty) : SelectableText(content, style: style),
        ),
      ],
    );

    return AppPage.list(
      title: merged == null ? l.hubInstructionsRaw : l.hubInstructionsMerged,
      subtitle: merged == null ? null : Text(l.hubInstructionsPreviewHint),
      children: [
        if (merged != null)
          for (final (title, paths) in [
            (l.hubInstructionsSources, merged.sources),
            (l.hubInstructionsOmitted, merged.omitted),
            (l.hubInstructionsTruncated, merged.truncated),
          ])
            if (paths.isNotEmpty) block(title, paths.join('\n')),
        block(path ?? l.hubInstructionsFullText, text),
      ],
    );
  }
}
