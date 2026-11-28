import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/app_updates.dart';
import '../../services/update_installer.dart';
import '../../state/update_controller.dart';
import '../theme.dart';

/// Makes the app's [UpdateController] available below it; absent in tests and local tools.
class UpdateScope extends InheritedNotifier<UpdateController> {
  const UpdateScope({super.key, required UpdateController controller, required super.child})
    : super(notifier: controller);

  static UpdateController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<UpdateScope>()?.notifier;
}

Future<void> showUpdateDialog(BuildContext context, UpdateController controller) => showDialog<void>(
  context: context,
  builder: (_) => UpdateDialog(controller: controller),
);

/// Shows what a new release brings and downloads and installs it.
class UpdateDialog extends StatelessWidget {
  const UpdateDialog({super.key, required this.controller});

  final UpdateController controller;

  static String outcomeText(InstallOutcome outcome, UpdateTarget? target) => switch (outcome) {
    InstallOutcome.started => 'The installer is open. Confirm the update there.',
    InstallOutcome.needsPermission =>
      'Allow Multiplex to install apps in the settings that just opened, then come back and tap Install again.',
    InstallOutcome.opened => switch (target) {
      UpdateTarget.macos => 'The disk image is open. Drag Multiplex to Applications and replace the old version.',
      UpdateTarget.linuxPackage =>
        'The package is open. Install it with your software installer, then restart Multiplex.',
      _ => 'The installer is open. It closes Multiplex and installs the new version.',
    },
    InstallOutcome.revealed =>
      'The download is shown in its folder. Quit Multiplex and unpack it over the current folder; '
          'your projects are kept.',
  };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final release = controller.latest;
        final colors = context.colors;
        if (release == null) {
          return const SizedBox.shrink();
        }

        final busy = controller.isBusy;
        final outcome = controller.lastOutcome;
        final downloading = controller.status == UpdateStatus.downloading;
        final highlights = release.highlights.replaceAll(RegExp(r'^#+\s*', multiLine: true), '');
        return AlertDialog(
          icon: const Icon(Icons.system_update_alt),
          title: Text('Multiplex ${release.version}'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'You have ${controller.currentLabel}.',
                  style: context.text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                ),
                if (highlights.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Flexible(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(12),
                        child: Text(highlights, style: context.text.bodySmall),
                      ),
                    ),
                  ),
                ],
                if (downloading || controller.status == UpdateStatus.installing) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: downloading ? controller.progress : null),
                  const SizedBox(height: 6),
                  Text(
                    downloading
                        ? 'Downloading${controller.progress == null ? '…' : ' ${(controller.progress! * 100).round()}%'}'
                        : 'Opening the installer…',
                    style: context.text.bodySmall,
                  ),
                ],
                if (controller.status == UpdateStatus.failed && controller.error != null) ...[
                  const SizedBox(height: 12),
                  Text(controller.error!, style: context.text.bodySmall?.copyWith(color: colors.error)),
                ],
                if (outcome != null && !busy) ...[
                  const SizedBox(height: 12),
                  Text(
                    outcomeText(outcome, controller.target),
                    style: context.text.bodySmall?.copyWith(color: colors.primary),
                  ),
                ],
                if (!controller.canInstallDirectly) ...[
                  const SizedBox(height: 12),
                  Text(
                    controller.target == UpdateTarget.ios
                        ? 'iOS builds are sideloaded: download the new .ipa from the release page and install it '
                              'with AltStore or Sideloadly.'
                        : 'This release has no file for this platform. Open the release page to see what it offers.',
                    style: context.text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => unawaited(controller.openReleasePage()), child: const Text('Release page')),
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Later')),
            if (controller.canInstallDirectly)
              FilledButton(
                onPressed: busy ? null : () => unawaited(controller.install()),
                child: Text(
                  outcome == InstallOutcome.needsPermission
                      ? 'Install'
                      : controller.target?.isPortable == true
                      ? 'Download'
                      : 'Download and install',
                ),
              ),
          ],
        );
      },
    );
  }
}

/// The "Updates" card of the settings page.
class UpdateSettingsSection extends StatelessWidget {
  const UpdateSettingsSection({
    super.key,
    required this.controller,
    required this.checkAutomatically,
    required this.onCheckAutomaticallyChanged,
  });

  final UpdateController controller;
  final bool checkAutomatically;
  final ValueChanged<bool> onCheckAutomaticallyChanged;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final colors = context.colors;
        final latest = controller.latest;
        final status = switch (controller.status) {
          UpdateStatus.checking => 'Checking for updates…',
          UpdateStatus.failed => controller.error ?? 'The check failed.',
          _ when controller.updateAvailable => 'Multiplex ${latest!.version} is available.',
          UpdateStatus.upToDate => 'Multiplex is up to date.',
          _ => controller.current == null ? 'This is a development build.' : 'Not checked yet.',
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Version ${controller.currentLabel}', style: context.text.titleSmall),
            const SizedBox(height: 2),
            Text(
              status,
              style: context.text.bodySmall?.copyWith(
                color: controller.status == UpdateStatus.failed ? colors.error : colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (controller.updateAvailable)
                  FilledButton.icon(
                    onPressed: () => showUpdateDialog(context, controller),
                    icon: const Icon(Icons.system_update_alt),
                    label: Text('Update to ${latest!.version}'),
                  ),
                OutlinedButton.icon(
                  onPressed: controller.isBusy ? null : () => unawaited(controller.check()),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Check for updates'),
                ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Check for updates at startup'),
              subtitle: const Text('Looks for a new release on GitHub at most twice a day'),
              value: checkAutomatically,
              onChanged: onCheckAutomaticallyChanged,
            ),
          ],
        );
      },
    );
  }
}
