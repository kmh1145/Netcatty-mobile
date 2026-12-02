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

/// One command Catty ran (or tried to run) during a reply.
class AiAgentStep {
  AiAgentStep({
    required this.command,
    this.reason = '',
    this.risk = CommandRisk.change,
    this.status = AiAgentStepStatus.running,
    this.exitCode,
    this.output = '',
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
      );

  /// Output kept for display and history (the model sees more at run time).
  static const maxStoredOutput = 4000;

  final String command;
  final String reason;
  final CommandRisk risk;
  AiAgentStepStatus status;
  int? exitCode;
  String output;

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
      );

  Map<String, dynamic> toJson() => {
        'command': command,
        if (reason.isNotEmpty) 'reason': reason,
        'risk': risk.name,
        'status': status.name,
        if (exitCode != null) 'exitCode': exitCode,
        if (output.isNotEmpty) 'output': output,
      };
}
