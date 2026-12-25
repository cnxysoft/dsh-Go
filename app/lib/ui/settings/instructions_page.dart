import 'dart:async';

import 'package:dsh_client/dsh_client.dart' hide SettingsSection;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../share_code/guest_fs.dart';
import '../../share_code/share_models.dart';
import '../../state/android_features.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/read_list_identity.dart';
import '../../state/workspaces_state.dart';
import '../common/brief_notice.dart';
import '../common/discard_guard.dart';
import '../common/list_page_row.dart';
import '../features/schedule_editor/schedule_pickers.dart';
import '../providers/provider_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'instructions_preview.dart';
import 'reply_prefs_page.dart';
import 'settings_widgets.dart';

final canEditInstructionsProvider = Provider<bool>(
  (ref) => ref.watch(operatingSystemProvider) == 'android' && ref.watch(activeHostProvider).isLocal,
);

// The active host and its live connection can change independently during a switch.
final _engineProvider = Provider.autoDispose((ref) {
  if (!ref.watch(canEditInstructionsProvider)) return null;
  final connection = readListConnection(ref.watch(activeConnectionProvider), HostRef.local);
  if (connection == null || !connection.isLocal) return null;
  return (client: connection.client, registry: ref.watch(workspacesProvider), prefs: ref.watch(workspacePrefsProvider));
});

class _Draft {
  final input = TextEditingController();
  InstructionFile? saved;
  Object? error;
  bool loading = false;
  bool saving = false;

  bool get busy => loading || saving;
  bool get dirty => saved != null && input.text != saved!.text;
  bool get conflict => error is DshRemoteException && (error as DshRemoteException).code == 'instructions/conflict';

  void reset(InstructionFile? file) {
    saved = file;
    error = null;
    input.text = file?.text ?? '';
  }
}

String _problem(L10n l, Object error, String fallback) => switch (error) {
  DshRemoteException(code: 'instructions/conflict') => l.hubInstructionsConflict,
  DshRemoteException(code: 'instructions/unsupported') => l.hubInstructionsUnsupported,
  DshRemoteException(code: 'instructions/too-large') => l.hubInstructionsTooLarge,
  DshRemoteException(code: 'instructions/unavailable') => l.hubInstructionsUnavailable,
  _ => fallback,
};

class InstructionsPage extends ConsumerStatefulWidget {
  const InstructionsPage({super.key});

  @override
  ConsumerState<InstructionsPage> createState() => _InstructionsPageState();
}

class _InstructionsPageState extends ConsumerState<InstructionsPage> {
  final _global = _Draft();
  final _work = _Draft();
  late final _edits = Listenable.merge([_global.input, _work.input]);
  Workspace? _workspace;
  bool _picked = false;
  bool _previewing = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual(canEditInstructionsProvider, (_, allowed) {
      if (allowed && _global.saved == null && !_global.busy) unawaited(_sync(_global));
    }, fireImmediately: true);

    // Seed once from the drawer, even if its preferences arrive after the registry.
    ref.listenManual(_engineProvider, (_, engine) {
      if (_picked || engine == null || !engine.registry.ready || !engine.prefs.loaded) return;
      _select(engine.registry.byId(engine.prefs.selected));
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _global.input.dispose();
    _work.input.dispose();
    super.dispose();
  }

  void _select(Workspace? workspace) {
    setState(() {
      _picked = true;
      _workspace = workspace;
      _work.reset(null);
    });
    if (workspace != null) unawaited(_sync(_work));
  }

  Future<void> _pickWorkspace(List<Workspace> workspaces) async {
    final l = context.l10n;
    final selected = _workspace?.workspaceId ?? '';
    final id = await showChoiceSheet<String>(
      context,
      title: l.hubInstructionsSelect,
      selected: selected,
      choices: [
        Choice('', l.hubInstructionsGlobalOnly, icon: AppIcons.document),
        for (final w in workspaces)
          Choice(w.workspaceId, workspaceTitle(w), subtitle: w.path, icon: AppIcons.workspace),
      ],
    );
    if (!mounted || id == null || id == selected) return;
    if (_work.dirty && !await DiscardGuard.confirmLeave(context)) return;
    if (!mounted) return;
    final registry = ref.read(_engineProvider)?.registry;
    if (registry == null || !registry.ready) return;
    final next = registry.byId(id);
    if (id.isNotEmpty && next == null) {
      _notice(l.remoteWorkspaceErrNotFound);
      return;
    }
    _select(next);
  }

  String get _globalText => _global.input.text.trim().isEmpty ? '' : _global.input.text;

  Future<InstructionFile> _globalFile(bool save) async {
    final fs = await ref.read(guestFsProvider.future);
    if (fs == null) throw const DshRemoteException('instructions/unavailable', '');
    final current = await fs.readImportedAgentsMd();
    // GuestFs also returns null on read failure. Never replace an unreadable file as if absent.
    if (current == null && fs.file(GuestFs.importedAgentsMd).existsSync()) {
      throw const DshRemoteException('instructions/unavailable', '');
    }
    // Local revisions are the exact previous contents, including null for a missing file.
    if (!save) return InstructionFile(text: current ?? '', version: current);
    if (current != _global.saved!.version) throw const DshRemoteException('instructions/conflict', '');
    if (!mounted || !ref.read(canEditInstructionsProvider)) {
      throw const DshRemoteException('instructions/unavailable', '');
    }
    final text = _globalText;
    if (text.length > ProfileShare.maxAgentsMdChars) throw const DshRemoteException('instructions/too-large', '');
    if (text.isEmpty) {
      await fs.deleteImportedAgentsMd();
    } else {
      await fs.writeImportedAgentsMd(text);
    }
    if (mounted) ref.invalidate(replyPrefsProvider);
    return InstructionFile(text: text, version: text.isEmpty ? null : text);
  }

  Future<InstructionFile> _workspaceFile(bool save) {
    final client = ref.read(_engineProvider)!.client;
    final id = _workspace!.workspaceId;
    return save
        ? client.writeWorkspaceInstructions(id, text: _work.input.text, version: _work.saved!.version)
        : client.readWorkspaceInstructions(id);
  }

  Future<void> _sync(_Draft draft, {bool save = false}) async {
    if (save) FocusScope.of(context).unfocus();
    setState(() {
      draft.saving = save;
      draft.loading = !save;
    });
    try {
      final file = await (draft == _global ? _globalFile(save) : _workspaceFile(save));
      if (!mounted) return;
      draft.reset(file);
      if (save) _notice(context.l10n.commonSaved);
    } catch (error) {
      draft.error = error;
    } finally {
      if (mounted) {
        setState(() {
          draft.saving = false;
          draft.loading = false;
        });
      }
    }
  }

  Future<void> _reload(_Draft draft) async {
    if (draft.dirty && !await DiscardGuard.confirmLeave(context)) return;
    if (!mounted || !ref.read(canEditInstructionsProvider)) return;
    if (draft == _global) {
      if (ref.read(guestFsProvider).value == null) ref.invalidate(guestFsProvider);
      ref.invalidate(replyPrefsProvider);
    } else if (ref.read(_engineProvider) == null) {
      return;
    }
    await _sync(draft);
  }

  Future<void> _preview(DshClient client) async {
    FocusScope.of(context).unfocus();
    setState(() => _previewing = true);
    try {
      final result = await client.previewInstructions(
        workspaceId: _workspace?.workspaceId,
        globalDraft: _global.dirty ? _globalText : null,
        workspaceDraft: _work.dirty ? _work.input.text : null,
      );
      if (!mounted || ref.read(_engineProvider)?.client != client || ModalRoute.of(context)?.isCurrent != true) return;
      _open(InstructionsPreview.merged(result));
    } catch (error) {
      if (mounted) _notice(_problem(context.l10n, error, context.l10n.hubInstructionsPreviewFailed));
    } finally {
      if (mounted) setState(() => _previewing = false);
    }
  }

  void _open(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  void _notice(String message) {
    const aboveBar = EdgeInsets.fromLTRB(16, 8, 16, FormBottomBar.height);
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(briefNoticeBar(message, margin: aboveBar));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return DiscardGuard(
      listenable: _edits,
      isDirty: () => _global.dirty || _work.dirty,
      child: ref.watch(canEditInstructionsProvider)
          ? _editor(l)
          : AppPage.list(title: l.hubInstructions, subtitle: Text(l.hubInstructionsLocalOnly), children: const []),
    );
  }

  Widget _editor(L10n l) {
    final engine = ref.watch(_engineProvider);
    final registry = engine?.registry ?? const WorkspacesState();
    final target = _workspace;
    final found = target == null || registry.byId(target.workspaceId)?.path == target.path;
    final available = registry.ready && found;
    final canPreview =
        registry.status != WorkspacesStatus.offline &&
        !_global.busy &&
        !_work.busy &&
        !_previewing &&
        (target == null || available && _work.saved != null);
    final hint = switch (registry.status) {
      WorkspacesStatus.offline => l.hubInstructionsOffline,
      WorkspacesStatus.loading => l.commonInProgress,
      WorkspacesStatus.failed => l.remoteWorkspaceErrLoad,
      WorkspacesStatus.ready when !found => l.remoteWorkspaceErrNotFound,
      WorkspacesStatus.ready when registry.workspaces.isEmpty => l.remoteWorkspaceEmpty,
      WorkspacesStatus.ready => null,
    };

    return Stack(
      children: [
        AppPage.list(
          title: l.hubInstructions,
          subtitle: Text(l.hubInstructionsTiming),
          children: [
            SettingsSection(
              title: l.hubInstructionsGlobal,
              children: [_field(_global, '~/.agents/AGENTS.md', enabled: true)],
            ),
            SettingsSection(
              title: l.hubInstructionsWorkspace,
              children: [
                if (hint != null)
                  ListPageRow(
                    title: hint,
                    titleMaxLines: 4,
                    trailing: registry.status == WorkspacesStatus.failed
                        ? TextButton(onPressed: () => ref.invalidate(workspacesProvider), child: Text(l.commonRetry))
                        : null,
                  ),
                if (registry.ready && (registry.workspaces.isNotEmpty || target != null))
                  ListPageRow(
                    key: const ValueKey('instructions-picker'),
                    icon: AppIcons.workspace,
                    title: target == null ? l.hubInstructionsSelect : workspaceTitle(target),
                    subtitle: target == null ? l.hubInstructionsGlobalOnly : null,
                    onTap: !_picked || _work.busy || _previewing ? null : () => _pickWorkspace(registry.workspaces),
                  ),
                if (target != null) _field(_work, '${target.path}/AGENTS.md', enabled: available),
              ],
            ),
            const SizedBox(height: FormBottomBar.height),
          ],
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: MediaQuery.viewInsetsOf(context).bottom,
          child: FormBottomBar(
            child: FilledButton.icon(
              key: const ValueKey('instructions-preview'),
              onPressed: engine != null && canPreview ? () => _preview(engine.client) : null,
              icon: const Icon(AppIcons.preview),
              label: Text(_previewing ? l.commonInProgress : l.hubInstructionsMerged),
            ),
          ),
        ),
      ],
    );
  }

  Widget _field(_Draft draft, String path, {required bool enabled}) {
    final l = context.l10n;
    final scope = draft == _global ? 'global' : 'workspace';
    final file = draft.saved;
    final editable = enabled && !draft.busy && !_previewing;
    final error = draft.error;
    return FormFieldGroup(
      children: [
        FormFieldBlock(
          label: path,
          helper: draft == _global
              ? l.hubInstructionsGlobalHint
              : file != null && file.version == null
              ? l.agentInstructionNew
              : null,
          error: error == null
              ? null
              : _problem(l, error, file == null ? l.agentInstructionLoadFailed : l.commonSaveFailedRetry),
          trailing: file == null
              ? null
              : FormSmallButton(
                  label: l.hubInstructionsRaw,
                  onPressed: _previewing ? null : () => _open(InstructionsPreview.raw(path, draft.input.text)),
                ),
          below: ValueListenableBuilder(
            valueListenable: draft.input,
            builder: (context, _, _) => Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                if (file != null && !draft.conflict)
                  TextButton(
                    key: ValueKey('instructions-restore-$scope'),
                    onPressed: editable && draft.dirty ? () => setState(() => draft.reset(file)) : null,
                    child: Text(l.hubInstructionsRestore),
                  ),
                if (error != null && (file == null || draft.conflict))
                  TextButton(
                    onPressed: editable ? () => _reload(draft) : null,
                    child: Text(file == null ? l.commonRetry : l.hubInstructionsReload),
                  )
                else if (file != null)
                  FilledButton(
                    key: ValueKey('instructions-save-$scope'),
                    onPressed: editable && draft.dirty ? () => _sync(draft, save: true) : null,
                    child: Text(draft.saving ? l.pluginsSaving : l.commonSave),
                  ),
              ],
            ),
          ),
          child: file == null
              ? draft.loading
                    ? const LinearProgressIndicator()
                    : const SizedBox.shrink()
              : TextField(
                  key: ValueKey('instructions-$scope'),
                  controller: draft.input,
                  onChanged: error != null && !draft.conflict ? (_) => setState(() => draft.error = null) : null,
                  readOnly: !editable,
                  minLines: 5,
                  maxLines: 10,
                  autocorrect: false,
                  enableSuggestions: false,
                  style: AppType.mono(size: 13.5, color: Theme.of(context).colorScheme.onSurface, height: 1.5),
                  decoration: InputDecoration(hintText: l.agentInstructionPlaceholder),
                ),
        ),
      ],
    );
  }
}
