/// How Catty may run commands on its own.
enum AiApprovalMode {
  /// No tools: Catty only suggests a command for you to paste or run.
  suggest('suggest'),

  /// Every command waits for your approval.
  confirm('confirm'),

  /// Read-only diagnostics run automatically; changes wait for approval.
  readOnly('readonly'),

  /// Everything runs automatically except dangerous commands.
  auto('auto');

  const AiApprovalMode(this.id);
  final String id;

  static AiApprovalMode fromId(String? id) => values.firstWhere(
        (mode) => mode.id == id,
        orElse: () => AiApprovalMode.readOnly,
      );
}

/// What a command could do to the server.
enum CommandRisk {
  /// Only reads state (ls, df, journalctl, systemctl status, …).
  readOnly,

  /// May change something (install, restart a service, edit a file, …).
  change,

  /// Destructive or hard to undo (rm, mkfs, reboot, firewall flush, …).
  dangerous,
}

/// Whether [risk] needs the user's approval under [mode].
bool commandNeedsApproval(AiApprovalMode mode, CommandRisk risk) =>
    switch (mode) {
      AiApprovalMode.suggest || AiApprovalMode.confirm => true,
      AiApprovalMode.readOnly => risk != CommandRisk.readOnly,
      AiApprovalMode.auto => risk == CommandRisk.dangerous,
    };

enum AiAgentStepStatus {
  /// Waiting for the user to allow or deny it.
  awaitingApproval,
  running,

  /// Finished (any exit code).
  done,

  /// Stopped after its timeout.
  timedOut,

  /// The user denied it.
  denied,

  /// Refused before running (placeholder, control characters, …).
  blocked,

  /// Could not run (connection lost, …).
  failed,
}

/// User's decision for a pending agent step.
class AiStepDecision {
  const AiStepDecision({
    required this.allowed,
    this.editedCommand,
    this.allowSimilarInSession = false,
  });

  const AiStepDecision.allow({
    this.editedCommand,
    this.allowSimilarInSession = false,
  }) : allowed = true;

  const AiStepDecision.deny()
      : allowed = false,
        editedCommand = null,
        allowSimilarInSession = false;

  final bool allowed;
  final String? editedCommand;
  final bool allowSimilarInSession;
}

/// One command or structured tool call Catty ran (or tried to run).
class AiAgentStep {
  AiAgentStep({
    required this.command,
    this.reason = '',
    this.risk = CommandRisk.change,
    this.status = AiAgentStepStatus.running,
    this.exitCode,
    this.output = '',
    this.startedAt,
    this.durationMs,
    this.liveTail = '',
    this.toolName,
    this.diffPath,
    this.diffBefore,
    this.diffAfter,
  });

  factory AiAgentStep.fromJson(Map<String, dynamic> json) => AiAgentStep(
        command: json['command']?.toString() ?? '',
        reason: json['reason']?.toString() ?? '',
        risk: CommandRisk.values.firstWhere(
          (risk) => risk.name == json['risk'],
          orElse: () => CommandRisk.change,
        ),
        status: AiAgentStepStatus.values.firstWhere(
          (status) => status.name == json['status'],
          orElse: () => AiAgentStepStatus.done,
        ),
        exitCode: (json['exitCode'] as num?)?.toInt(),
        output: json['output']?.toString() ?? '',
        durationMs: (json['durationMs'] as num?)?.toInt(),
        toolName: json['toolName']?.toString(),
        diffPath: json['diffPath']?.toString(),
        diffBefore: json['diffBefore']?.toString(),
        diffAfter: json['diffAfter']?.toString(),
      );

  /// Output kept for display and history (the model sees more at run time).
  static const maxStoredOutput = 4000;
  static const maxStoredDiffChars = 6000;

  String command;
  final String reason;
  CommandRisk risk;
  AiAgentStepStatus status;
  int? exitCode;
  String output;
  DateTime? startedAt;
  int? durationMs;

  /// Transient last lines streamed while the command is still running.
  String liveTail;
  final String? toolName;
  final String? diffPath;
  final String? diffBefore;
  final String? diffAfter;

  bool get isFilePatch => toolName == 'patch_remote_file' && diffPath != null;

  bool get finished => switch (status) {
        AiAgentStepStatus.awaitingApproval ||
        AiAgentStepStatus.running =>
          false,
        _ => true,
      };

  /// One line for the conversation history sent on later turns.
  String get historyLine => switch (status) {
        AiAgentStepStatus.done => 'exit ${exitCode ?? '?'}',
        AiAgentStepStatus.timedOut => 'timed out',
        AiAgentStepStatus.denied => 'denied by the user',
        AiAgentStepStatus.blocked => 'blocked',
        AiAgentStepStatus.failed => 'failed to run',
        _ => 'not finished',
      };

  AiAgentStep copyWith({String Function(String)? filter}) => AiAgentStep(
        command: filter == null ? command : filter(command),
        reason: filter == null ? reason : filter(reason),
        risk: risk,
        status: status,
        exitCode: exitCode,
        output: filter == null ? output : filter(output),
        startedAt: startedAt,
        durationMs: durationMs,
        liveTail: filter == null ? liveTail : filter(liveTail),
        toolName: toolName,
        diffPath:
            diffPath == null || filter == null ? diffPath : filter(diffPath!),
        diffBefore: diffBefore == null || filter == null
            ? diffBefore
            : filter(diffBefore!),
        diffAfter: diffAfter == null || filter == null
            ? diffAfter
            : filter(diffAfter!),
      );

  static String? _capDiff(String? text) {
    if (text == null) return null;
    if (text.length <= maxStoredDiffChars) return text;
    return '${text.substring(0, maxStoredDiffChars)}\n…';
  }

  Map<String, dynamic> toJson() => {
        'command': command,
        if (reason.isNotEmpty) 'reason': reason,
        'risk': risk.name,
        'status': status.name,
        if (exitCode != null) 'exitCode': exitCode,
        if (output.isNotEmpty) 'output': output,
        if (durationMs != null) 'durationMs': durationMs,
        if (toolName != null) 'toolName': toolName,
        if (diffPath != null) 'diffPath': diffPath,
        if (diffBefore != null) 'diffBefore': _capDiff(diffBefore),
        if (diffAfter != null) 'diffAfter': _capDiff(diffAfter),
      };
}
