import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../generation/generation_runner.dart';
import '../../state/app_state.dart';
import '../../state/cell_model.dart';
import '../../state/project_session.dart';
import '../theme.dart';
import 'number_field.dart';

/// The exact prompts and parameters a cell sends, with where each part of the prompts comes from:
/// the global addition from the app settings (or the project's override of it), the project
/// prompt and the cell prompt.
class PromptPreview extends StatelessWidget {
  const PromptPreview({super.key, required this.session, required this.cell});

  final ProjectSession session;
  final CellModel cell;

  @override
  Widget build(BuildContext context) {
    // Rebuilds when the global additions change in the settings.
    final prefs = context.select<AppState, (String, String)>(
      (app) => (app.preferences.globalCommonPrompt, app.preferences.globalNegativePrompt),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([session, cell]),
      builder: (context, _) {
        final colors = context.colors;
        final settings = session.settings;
        final context0 = session.createContext([cell.snapshot()], 1);
        final request = GenerationRunner.buildRequest(context0, cell.snapshot());
        final note = context.text.bodySmall?.copyWith(color: colors.onSurfaceVariant);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Positive', style: context.text.labelLarge),
            const SizedBox(height: 4),
            SelectableText(request.prompt.isEmpty ? '—' : request.prompt, style: context.text.bodySmall),
            const SizedBox(height: 6),
            _Source(
              label: 'Global addition',
              value: context0.globalCommonPrompt,
              origin: _origin(settings.overrideGlobalCommonPrompt, prefs.$1),
            ),
            _Source(label: 'Project prompt', value: settings.commonPrompt),
            _Source(label: 'Cell prompt', value: cell.prompt),
            const SizedBox(height: 12),
            Text('Negative', style: context.text.labelLarge),
            const SizedBox(height: 4),
            SelectableText(request.negativePrompt ?? '—', style: context.text.bodySmall),
            const SizedBox(height: 6),
            _Source(
              label: 'Global addition',
              value: context0.globalNegativePrompt,
              origin: _origin(settings.overrideGlobalNegativePrompt, prefs.$2),
            ),
            _Source(label: 'Project negative', value: settings.negativePrompt),
            _Source(label: 'Cell negative', value: cell.overrideNegativePrompt),
            const SizedBox(height: 12),
            Text(
              '${session.isImg2Img ? 'img2img · denoise ${NumberField.format(request.denoisingStrength, 2)} · '
                        '${request.resizeMode} · ' : ''}'
              '${request.steps} steps · CFG ${NumberField.format(request.cfgScale, 2)} · '
              '${_sizeText(request.width, request.height)} · '
              '${request.samplerName ?? ''} ${request.scheduler ?? ''}',
              style: note,
            ),
          ],
        );
      },
    );
  }

  static String _origin(bool overridden, String global) {
    if (overridden) {
      return global.trim().isEmpty
          ? 'this project\'s override'
          : 'this project\'s override replaces the one in Settings';
    }

    return 'from Settings';
  }

  String _sizeText(int width, int height) {
    final sourceSized = session.isImg2Img && session.settings.useSourceImageSize;
    if (!sourceSized || (cell.overrideWidth != null && cell.overrideHeight != null)) {
      return '$width×$height';
    }

    return cell.overrideWidth == null && cell.overrideHeight == null ? 'source size' : 'source size with overrides';
  }
}

class _Source extends StatelessWidget {
  const _Source({required this.label, required this.value, this.origin});

  final String label;
  final String value;
  final String? origin;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final empty = value.trim().isEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$label${origin == null ? '' : ' ($origin)'}: ',
              style: TextStyle(fontWeight: FontWeight.w600, color: colors.onSurfaceVariant),
            ),
            TextSpan(
              text: empty ? 'none' : value.trim(),
              style: TextStyle(
                color: empty ? colors.outline : colors.onSurfaceVariant,
                fontStyle: empty ? FontStyle.italic : null,
              ),
            ),
          ],
        ),
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: context.text.bodySmall,
      ),
    );
  }
}
