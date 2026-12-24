import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:wayfork/app/model/app_model.dart';
import 'package:wayfork/core/diagnostics/connection_check.dart';

class CheckConnectionButton extends StatelessWidget {
  const CheckConnectionButton(this.model, {super.key});
  final AppModel model;

  @override
  Widget build(BuildContext context) => Button(
    onPressed: () => showDialog<void>(
      context: context,
      builder: (_) => ConnectionCheckDialog(model: model),
    ),
    child: const Text('Check connection'),
  );
}

class ConnectionCheckDialog extends StatefulWidget {
  const ConnectionCheckDialog({
    required this.model,
    this.createChecks = ConnectionChecks.new,
    super.key,
  });
  final AppModel model;
  final ConnectionChecks Function() createChecks;

  @override
  State<ConnectionCheckDialog> createState() => _ConnectionCheckDialogState();
}

class _ConnectionCheckDialogState extends State<ConnectionCheckDialog> {
  String? _tunnel;
  ConnectionChecks? _run;
  ConnectionReport? _report;
  bool _copied = false;

  @override
  void initState() {
    super.initState();
    final model = widget.model;
    _tunnel =
        model.effectiveDefaultTunnel?.id ??
        model.store.tunnels.where((t) => t.isEnabled).firstOrNull?.id;
    unawaited(_check());
  }

  @override
  void dispose() {
    _run?.close();
    super.dispose();
  }

  Future<void> _check() async {
    final checks = widget.createChecks();
    _run = checks;
    setState(() {
      _report = null;
      _copied = false;
    });
    ConnectionReport report;
    try {
      report = await widget.model.checkConnection(_tunnel, checks);
    } on Object {
      report = ConnectionReport(const [
        CheckRow(
          'Check',
          CheckState.failed,
          'Could not read the network state',
        ),
      ], 'Retry after the connection settles.');
    } finally {
      checks.close();
    }
    if (!mounted || _run != checks) return;
    setState(() {
      _report = report;
      _run = null;
    });
  }

  Future<void> _copy(ConnectionReport report) async {
    await Clipboard.setData(ClipboardData(text: report.plainText));
    if (mounted && _report == report) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final tunnels = widget.model.store.tunnels.where((t) => t.isEnabled);
    return ContentDialog(
      constraints: const BoxConstraints(maxWidth: 560),
      title: const Text('Connection check'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Checks cp.cloudflare.com under current rules, then compares the selected tunnel. Node DNS uses the first endpoint.',
            ),
            const SizedBox(height: 12),
            if (tunnels.isNotEmpty)
              ComboBox<String>(
                isExpanded: true,
                placeholder: const Text('Choose a tunnel'),
                value: tunnels.any((t) => t.id == _tunnel) ? _tunnel : null,
                items: [
                  for (final t in tunnels)
                    ComboBoxItem(
                      value: t.id,
                      child: Text(
                        t.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: report == null
                    ? null
                    : (value) {
                        _tunnel = value;
                        unawaited(_check());
                      },
              ),
            const SizedBox(height: 12),
            if (report == null) ...[
              const ProgressBar(),
              const SizedBox(height: 8),
              const Text('Checking DNS, TCP, TLS and tunnel reachability…'),
            ] else ...[
              for (final row in report.rows) _CheckLine(row),
              const SizedBox(height: 12),
              Text(
                report.advice,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              const Text(
                'The copied summary omits names, addresses and raw logs.',
              ),
            ],
          ],
        ),
      ),
      actions: [
        Button(
          onPressed: report == null ? null : () => _copy(report),
          child: Text(_copied ? 'Copied' : 'Copy summary'),
        ),
        Button(
          onPressed: report == null ? null : _check,
          child: const Text('Run again'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _CheckLine extends StatelessWidget {
  const _CheckLine(this.row);
  final CheckRow row;
  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final (icon, colour) = switch (row.state) {
      CheckState.passed => (
        FluentIcons.accept,
        theme.resources.systemFillColorSuccess,
      ),
      CheckState.failed => (
        FluentIcons.error_badge,
        theme.resources.systemFillColorCritical,
      ),
      CheckState.warning => (
        FluentIcons.warning,
        theme.resources.systemFillColorCaution,
      ),
      CheckState.skipped => (
        FluentIcons.remove,
        theme.resources.textFillColorSecondary,
      ),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: colour, size: 15, semanticLabel: row.state.name),
          const SizedBox(width: 8),
          SizedBox(
            width: 98,
            child: Text(
              row.title,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(child: Text(row.message)),
        ],
      ),
    );
  }
}
