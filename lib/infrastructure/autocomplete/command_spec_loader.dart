import 'dart:convert';

import 'package:flutter/services.dart';

class LocalizedDesc {
  const LocalizedDesc({required this.en, this.zhCN});

  factory LocalizedDesc.fromJson(Object? value) {
    if (value is String) return LocalizedDesc(en: value);
    if (value is Map) {
      return LocalizedDesc(
        en: value['en']?.toString() ?? '',
        zhCN: value['zhCN']?.toString(),
      );
    }
    return const LocalizedDesc(en: '');
  }

  final String en;
  final String? zhCN;

  String resolve(String locale) {
    if (locale.startsWith('zh') && zhCN != null && zhCN!.isNotEmpty) {
      return zhCN!;
    }
    return en;
  }
}

class CommandArgSuggestion {
  const CommandArgSuggestion({required this.names, this.desc});

  factory CommandArgSuggestion.fromJson(Object? value) {
    if (value is String) {
      return CommandArgSuggestion(names: [value]);
    }
    if (value is Map) {
      final rawName = value['name'];
      final names = rawName is List
          ? rawName.map((e) => e.toString()).toList(growable: false)
          : [rawName?.toString() ?? ''];
      return CommandArgSuggestion(
        names: names,
        desc: value['desc'] != null
            ? LocalizedDesc.fromJson(value['desc'])
            : null,
      );
    }
    return const CommandArgSuggestion(names: []);
  }

  final List<String> names;
  final LocalizedDesc? desc;
}

class CommandArgSpec {
  const CommandArgSpec({
    this.suggestions = const [],
    this.templates = const [],
    this.isOptional = true,
  });

  factory CommandArgSpec.fromJson(Map<String, dynamic> json) {
    final rawTemplate = json['template'];
    final templates = rawTemplate is List
        ? rawTemplate.map((e) => e.toString()).toList(growable: false)
        : rawTemplate is String && rawTemplate.isNotEmpty
            ? [rawTemplate]
            : const <String>[];
    final rawSuggestions = json['suggestions'] as List? ?? const [];
    return CommandArgSpec(
      suggestions: rawSuggestions
          .map(CommandArgSuggestion.fromJson)
          .where((s) => s.names.isNotEmpty && s.names.first.isNotEmpty)
          .toList(growable: false),
      templates: templates,
      isOptional: json['isOptional'] != false,
    );
  }

  final List<CommandArgSuggestion> suggestions;
  final List<String> templates;
  final bool isOptional;
}

class CommandOptionSpec {
  const CommandOptionSpec({
    required this.names,
    this.desc,
    this.args = const [],
    this.optionalArgAttached = false,
  });

  factory CommandOptionSpec.fromJson(Map<String, dynamic> json) {
    final rawName = json['name'];
    final names = rawName is List
        ? rawName.map((e) => e.toString()).toList(growable: false)
        : [rawName?.toString() ?? ''];
    return CommandOptionSpec(
      names: names,
      desc: json['desc'] != null ? LocalizedDesc.fromJson(json['desc']) : null,
      args: _parseArgsList(json['args']),
      optionalArgAttached: json['optionalArgAttached'] == true,
    );
  }

  final List<String> names;
  final LocalizedDesc? desc;
  final List<CommandArgSpec> args;
  final bool optionalArgAttached;
}

class CommandSubcommandSpec {
  const CommandSubcommandSpec({
    required this.names,
    this.osFilter,
    this.desc,
    this.subcommands = const [],
    this.options = const [],
    this.args = const [],
  });

  factory CommandSubcommandSpec.fromJson(Map<String, dynamic> json) {
    final rawName = json['name'];
    final names = rawName is List
        ? rawName.map((e) => e.toString()).toList(growable: false)
        : [rawName?.toString() ?? ''];
    final rawOs = json['os'];
    final osFilter = rawOs is List
        ? rawOs.map((e) => e.toString().toLowerCase()).toSet()
        : null;
    return CommandSubcommandSpec(
      names: names,
      osFilter: osFilter,
      desc: json['desc'] != null ? LocalizedDesc.fromJson(json['desc']) : null,
      subcommands: (json['subcommands'] as List? ?? const [])
          .whereType<Map>()
          .map(
            (e) => CommandSubcommandSpec.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .toList(growable: false),
      options: (json['options'] as List? ?? const [])
          .whereType<Map>()
          .map(
            (e) => CommandOptionSpec.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
          .toList(growable: false),
      args: _parseArgsList(json['args']),
    );
  }

  final List<String> names;
  final Set<String>? osFilter;
  final LocalizedDesc? desc;
  final List<CommandSubcommandSpec> subcommands;
  final List<CommandOptionSpec> options;
  final List<CommandArgSpec> args;
}

List<CommandArgSpec> _parseArgsList(Object? rawArgs) {
  if (rawArgs is List) {
    return rawArgs
        .whereType<Map>()
        .map((e) => CommandArgSpec.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false);
  }
  if (rawArgs is Map) {
    return [CommandArgSpec.fromJson(Map<String, dynamic>.from(rawArgs))];
  }
  return const [];
}

class CommandSpecLoader {
  CommandSpecLoader({
    Future<String> Function(String path)? loadAsset,
  }) : _loadAsset = loadAsset ?? rootBundle.loadString;

  static const assetPath = 'assets/autocomplete/command_specs.json';
  static final CommandSpecLoader instance = CommandSpecLoader();

  final Future<String> Function(String path) _loadAsset;
  List<CommandSubcommandSpec>? _specs;
  Future<List<CommandSubcommandSpec>>? _inFlight;

  Future<List<CommandSubcommandSpec>> _ensureLoaded() {
    if (_specs != null) return Future.value(_specs!);
    if (_inFlight != null) return _inFlight!;
    final future = () async {
      try {
        final raw = await _loadAsset(assetPath);
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['commands'] is List) {
          final loaded = (decoded['commands'] as List)
              .whereType<Map>()
              .map(
                (entry) => CommandSubcommandSpec.fromJson(
                  Map<String, dynamic>.from(entry),
                ),
              )
              .where((spec) => spec.names.isNotEmpty)
              .toList(growable: false);
          _specs = loaded;
          return loaded;
        }
      } catch (_) {
        // Leave uncached so a later call can retry if bundle wasn't ready.
      } finally {
        _inFlight = null;
      }
      return const <CommandSubcommandSpec>[];
    }();
    _inFlight = future;
    return future;
  }

  Future<void> preload() async {
    await _ensureLoaded();
  }

  static String normalizeCommandName(String rawCommand) {
    final parts = rawCommand.split(RegExp(r'[/\\]'));
    var name = parts.isEmpty ? rawCommand : parts.last;
    name = name.replaceFirst(
      RegExp(r'\.(exe|cmd|bat|sh|bash|zsh|fish)$', caseSensitive: false),
      '',
    );
    return name.toLowerCase();
  }

  static String normalizeHostOs(String? platformOrOs) {
    final lower = (platformOrOs ?? 'linux').toLowerCase();
    if (lower.contains('darwin') || lower.contains('mac')) return 'macos';
    if (lower.contains('win')) return 'windows';
    return 'linux';
  }

  Future<List<CommandSubcommandSpec>> getAvailableSpecs(String os) async {
    final all = await _ensureLoaded();
    final normalizedOs = normalizeHostOs(os);
    return all
        .where(
          (spec) =>
              spec.osFilter == null || spec.osFilter!.contains(normalizedOs),
        )
        .toList(growable: false);
  }

  Future<CommandSubcommandSpec?> loadSpec(String commandName, String os) async {
    final normalized = normalizeCommandName(commandName);
    if (normalized.isEmpty) return null;
    final available = await getAvailableSpecs(os);
    for (final spec in available) {
      if (spec.names.any((name) => name.toLowerCase() == normalized)) {
        return spec;
      }
    }
    return null;
  }
}
