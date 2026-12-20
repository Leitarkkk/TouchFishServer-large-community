import 'package:flutter/material.dart';

import '../constants/app_constants.dart';
import '../l10n/app_localizations.dart';
import '../models/server_info.dart';
import '../services/api/tf_crypto.dart';
import '../services/community_service.dart';
import '../services/directory_resolver.dart';
import '../services/server_branding_service.dart';
import '../theme/tokens.dart';
import 'app_alert_dialog.dart';
import 'code_block.dart';

export '../models/server_info.dart';

/// Shared by the login page and the account tab. No private copy of the list:
/// notification-driven selection must update the very same surface.
class ServerSelector extends StatelessWidget {
  const ServerSelector({super.key, this.onServerChanged, this.resolveCode});
  final Future<DirectoryRecord> Function(String code)? resolveCode;
  final VoidCallback? onServerChanged;

  @override
  Widget build(BuildContext context) {
    final service = CommunityService.instance;
    final branding = ServerBrandingService.instance;
    final l10n = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: Listenable.merge([service, branding]),
      builder: (context, _) {
        final current = service.active;
        return ActionChip(
          tooltip: l10n.communityTitle,
          avatar: Icon(
            current?.locked == true
                ? Icons.lock_outline
                : branding.isOnline
                ? Icons.check_circle_outline
                : Icons.dns_outlined,
          ),
          label: Text(
            current?.name ?? l10n.communityTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onPressed: service.switching
              ? null
              : () async {
                  await showModalBottomSheet<void>(
                    context: context,
                    useSafeArea: true,
                    isScrollControlled: true,
                    builder: (_) => _Communities(
                      resolveCode ?? DirectoryResolver().resolve,
                    ),
                  );
                  if (context.mounted && current != service.active) {
                    onServerChanged?.call();
                  }
                },
        );
      },
    );
  }
}

class _Communities extends StatefulWidget {
  const _Communities(this.resolveCode);
  final Future<DirectoryRecord> Function(String code) resolveCode;
  @override
  State<_Communities> createState() => _CommunitiesState();
}

class _CommunitiesState extends State<_Communities> {
  final service = CommunityService.instance;
  bool _busy = false;
  String? _error;
  AppLocalizations get l10n => AppLocalizations.of(context)!;

  Future<void> _run(Future<void> Function() task, {bool lookup = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await task();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = lookup
              ? l10n.communityResolveError
              : l10n.communityError,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _select(String key) async {
    await service.switchTo(key);
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  Future<bool> _confirmChange(Community old, Community next) async {
    if (!mounted) return false;
    String fingerprint(Community c) => c.publicKey == null
        ? '—'
        : TfCrypto.rsaPublicKeyFingerprint(c.publicKey!);
    return await showTouchFishErrorDialog<bool>(
          context,
          title: l10n.communityReplace,
          message:
              '${l10n.communityChangeWarning}\n\n${old.key}\n${fingerprint(old)}\n↓\n${next.key}\n${fingerprint(next)}',
          actions: [
            TouchFishDialogAction(label: l10n.cancel, result: false),
            TouchFishDialogAction(
              label: l10n.communityReplaceAction,
              result: true,
              isPrimary: true,
              isDestructive: true,
            ),
          ],
        ) ==
        true;
  }

  Future<void> _resolve([String? savedCode]) async {
    var input = '';
    final code =
        savedCode ??
        await showDialog<String>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(l10n.communityCode),
            content: TextField(
              autofocus: true,
              autocorrect: false,
              textCapitalization: TextCapitalization.characters,
              onChanged: (text) => input = text,
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, input),
                child: Text(l10n.communityResolve),
              ),
            ],
          ),
        );
    if (!mounted || code == null) return;
    final record = await widget.resolveCode(code);
    if (!mounted) return;
    final proposed = Community.direct(record.baseUrl, name: record.name);
    final sha = TfCrypto.rsaPublicKeyFingerprint(record.publicKey);
    final join = await showTouchFishInfoDialog<bool>(
      context,
      title: l10n.communityJoin,
      message:
          '${record.name} · ${record.code}\n${record.baseUrl}\n${l10n.rsaKeySha}\n$sha',
      actions: [
        TouchFishDialogAction(label: l10n.cancel, result: false),
        TouchFishDialogAction(
          label: l10n.communityJoin,
          result: true,
          isPrimary: true,
        ),
      ],
    );
    if (join != true || !mounted) return;
    final existing = service.communities
        .where((item) => item.code == record.code)
        .firstOrNull;
    if (existing != null &&
        existing.publicKey != null &&
        !record.changedFrom(existing.key, existing.publicKey!) &&
        existing.name == record.name) {
      await _select(existing.key);
      return;
    }
    // The preview above is not sufficient for a changed origin or key.
    final saved = await service.save(
      proposed,
      code: record.code,
      publicKey: record.publicKey,
      confirmChange: _confirmChange,
    );
    if (saved != null) await _select(saved.key);
  }

  Future<void> _direct([Community? old]) async {
    final result = await showDialog<({Community item, String? pem})>(
      context: context,
      builder: (_) => _DirectForm(old),
    );
    if (result == null || !mounted) return;
    final saved = await service.save(
      result.item,
      editing: old,
      publicKey: result.pem,
      confirmChange: _confirmChange,
    );
    if (saved != null && (old == null || old.key == service.activeKey)) {
      await _select(saved.key);
    }
  }

  Future<void> _delete(Community item) async {
    final accepted = await showTouchFishErrorDialog<bool>(
      context,
      title: l10n.serverDelete,
      message: '${item.name}\n${item.key}\n\n${l10n.communityRemoveWarning}',
      actions: [
        TouchFishDialogAction(label: l10n.cancel, result: false),
        TouchFishDialogAction(
          label: l10n.serverDelete,
          result: true,
          isPrimary: true,
          isDestructive: true,
        ),
      ],
    );
    if (accepted != true || !mounted) return;
    final active = item.key == service.activeKey;
    await service.remove(item.key);
    if (active && mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: FractionallySizedBox(
      heightFactor: 0.72,
      child: ListenableBuilder(
        listenable: service,
        builder: (context, _) => AbsorbPointer(
          absorbing: _busy || service.switching,
          child: ListView(
            padding: const EdgeInsets.all(TFSpace.lg),
            children: [
              Text(
                l10n.communityTitle,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: TFSpace.md),
              Wrap(
                spacing: TFSpace.sm,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () => _run(_resolve, lookup: true),
                    icon: const Icon(Icons.tag),
                    label: Text(l10n.communityCode),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _run(_direct),
                    icon: const Icon(Icons.add),
                    label: Text(l10n.serverAdd),
                  ),
                ],
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              for (final item in service.communities)
                ListTile(
                  selected: item.key == service.activeKey,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    item.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      if (item.code != null) item.code!,
                      item.key,
                      if (item.locked) l10n.communityLocked,
                    ].join('\n'),
                  ),
                  onTap: () => _run(() => _select(item.key)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        onPressed: () => item.code == null
                            ? _run(() => _direct(item))
                            : _run(() => _resolve(item.code), lookup: true),
                        icon: Icon(
                          item.code == null
                              ? Icons.edit_outlined
                              : Icons.refresh,
                        ),
                        tooltip: item.code == null
                            ? l10n.serverEdit
                            : l10n.communityResolve,
                      ),
                      IconButton(
                        onPressed: () => _run(() => _delete(item)),
                        icon: const Icon(Icons.delete_outline),
                        tooltip: l10n.serverDelete,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _DirectForm extends StatefulWidget {
  const _DirectForm(this.old);
  final Community? old;
  @override
  State<_DirectForm> createState() => _DirectFormState();
}

class _DirectFormState extends State<_DirectForm> {
  late final _name = TextEditingController(text: widget.old?.name);
  late final _address = TextEditingController(text: widget.old?.server.address);
  late final _apiPort = TextEditingController(text: widget.old?.server.apiPort);
  late final _tcpPort = TextEditingController(text: widget.old?.server.tcpPort);
  late final _pem = TextEditingController(text: widget.old?.publicKey);
  late bool _https =
      widget.old?.server.useHttps ?? AppConstants.defaultUseHttps;
  late bool _wss = widget.old?.server.tryWss ?? AppConstants.defaultTryWss;
  late bool _auto =
      widget.old?.server.autoDetectTcpPort ??
      AppConstants.defaultAutoDetectTcpPort;
  bool _valid = true;
  String? _error;

  @override
  void dispose() {
    for (final input in [_name, _address, _apiPort, _tcpPort, _pem]) {
      input.dispose();
    }
    super.dispose();
  }

  void _submit() {
    if (!_valid) return;
    final l10n = AppLocalizations.of(context)!;
    final address = _address.text.trim();
    final name = _name.text.trim();
    final api = _apiPort.text.trim();
    final tcp = _auto ? '' : _tcpPort.text.trim();
    bool invalidPort(String text) {
      final n = int.tryParse(text);
      return text.isNotEmpty && (n == null || n <= 0 || n > 65535);
    }

    if ([api, tcp].any(invalidPort)) {
      setState(() => _error = l10n.serverErrorInvalidPort);
      return;
    }
    try {
      final fromUrl = address.contains('://')
          ? Community.direct(address).server
          : null;
      if (fromUrl != null && api.isNotEmpty && api != fromUrl.apiPort) {
        throw const FormatException();
      }
      final server = ServerInfo(
        displayName: name.isNotEmpty ? name : fromUrl?.displayName ?? address,
        address: fromUrl?.address ?? address,
        apiPort: fromUrl?.apiPort ?? api,
        tcpPort: tcp,
        useHttps: fromUrl?.useHttps ?? _https,
        tryWss: _wss,
        autoDetectTcpPort: _auto,
      );
      final item = Community.fromServer(server);
      if (tcp.isNotEmpty && int.parse(tcp) == Uri.parse(item.key).port) {
        setState(() => _error = l10n.serverErrorDuplicatePort);
        return;
      }
      final pem = _pem.text.trim();
      Navigator.pop(context, (item: item, pem: pem.isEmpty ? null : pem));
    } on FormatException {
      setState(() => _error = l10n.serverErrorInvalidAddress);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final editing = widget.old != null;
    return AlertDialog(
      title: Text(editing ? l10n.serverEdit : l10n.serverAdd),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: TFSpace.md,
        children: [
          TextField(
            controller: _name,
            decoration: InputDecoration(labelText: l10n.serverDisplayName),
          ),
          TextField(
            key: const Key('community-address'),
            controller: _address,
            autocorrect: false,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: l10n.serverAddress,
              hintText: 'https://example.org',
            ),
          ),
          TextField(
            controller: _apiPort,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: l10n.serverApiPort,
              hintText: l10n.serverApiPortHint,
            ),
          ),
          SwitchListTile(
            title: Text(l10n.serverUseHttps),
            subtitle: Text(
              _https ? l10n.serverUseHttpsOn : l10n.serverUseHttpsOff,
            ),
            contentPadding: EdgeInsets.zero,
            value: _https,
            onChanged: (value) => setState(() => _https = value),
          ),
          SwitchListTile(
            title: Text(l10n.serverAutoDetectTcpPort),
            contentPadding: EdgeInsets.zero,
            value: _auto,
            onChanged: (value) => setState(() => _auto = value),
          ),
          if (!_auto)
            TextField(
              controller: _tcpPort,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: l10n.serverTcpPort,
                hintText: l10n.serverTcpPortHint,
              ),
            ),
          SwitchListTile(
            title: Text(l10n.serverTryWss),
            contentPadding: EdgeInsets.zero,
            value: _wss,
            onChanged: (value) => setState(() => _wss = value),
          ),
          _RsaPemField(
            controller: _pem,
            onValidityChanged: (valid) => _valid = valid,
          ),
        ],
      ),
      actions: [
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(editing ? l10n.serverSave : l10n.serverAddServer),
        ),
      ],
    );
  }
}

/// 服务器配置中的可选 RSA 公钥绑定输入框（不通过服务器拉取）。
class _RsaPemField extends StatefulWidget {
  final TextEditingController controller;
  final ValueChanged<bool> onValidityChanged;

  const _RsaPemField({
    required this.controller,
    required this.onValidityChanged,
  });

  @override
  State<_RsaPemField> createState() => _RsaPemFieldState();
}

class _RsaPemFieldState extends State<_RsaPemField> {
  bool _valid = true;

  @override
  void initState() {
    super.initState();
    _valid = _isValidPem(widget.controller.text);
    widget.onValidityChanged(_valid);
  }

  static bool _isValidPem(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return true;
    try {
      TfCrypto.parseRsaPublicKey(trimmed);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _onChanged(String text) {
    setState(() => _valid = _isValidPem(text));
    widget.onValidityChanged(_valid);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    String? sha;
    final text = widget.controller.text.trim();
    if (text.isNotEmpty && _valid) {
      try {
        sha = TfCrypto.rsaPublicKeyFingerprint(text);
      } catch (_) {
        sha = null;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: widget.controller,
          minLines: 3,
          maxLines: 6,
          style: const TextStyle(
            fontFamily: codeFontFamily,
            fontFamilyFallback: codeFontFamilyFallback,
            fontSize: 12,
          ),
          decoration: InputDecoration(
            labelText: l10n.rsaPemFieldLabel,
            hintText: l10n.rsaPemFieldHint,
            border: const OutlineInputBorder(),
            errorText: text.isNotEmpty && !_valid ? l10n.rsaInvalidPem : null,
            alignLabelWithHint: true,
          ),
          onChanged: _onChanged,
        ),
        if (sha != null) ...[
          const SizedBox(height: 8),
          Text(
            '${l10n.rsaKeySha}:',
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          CodeBlock(text: sha, fontSize: 11),
        ],
      ],
    );
  }
}
