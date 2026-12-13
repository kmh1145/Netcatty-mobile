import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:xterm2/xterm.dart';

import '../domain/models/host.dart';
import '../infrastructure/autocomplete/command_history_store.dart';
import '../infrastructure/autocomplete/command_spec_loader.dart';
import '../infrastructure/autocomplete/completion_engine.dart';
import '../infrastructure/autocomplete/prompt_detector.dart';
import '../infrastructure/autocomplete/remote_path_completer.dart';
import '../infrastructure/autocomplete/shell_tokenizer.dart';
import '../infrastructure/autocomplete/terminal_prompt_security.dart';
import '../infrastructure/ssh/ssh_service.dart';

enum AutocompleteKeyAction {
  arrowUp,
  arrowDown,
  arrowLeft,
  arrowRight,
  ctrlOrAltArrowRight,
  enter,
  tab,
  escape,
}

class AutocompleteSettingsData {
  const AutocompleteSettingsData({
    this.enabled = false,
    this.showGhostText = false,
    this.showPopupMenu = true,
    this.historyScope = 'host',
    this.showSnippets = true,
    this.locale = 'zh-CN',
    this.debounceMs = 100,
    this.minChars = 1,
    this.maxSuggestions = 50,
    this.fastTypingThresholdMs = 40,
  });

  final bool enabled;
  final bool showGhostText;
  final bool showPopupMenu;
  final String historyScope;
  final bool showSnippets;
  final String locale;
  final int debounceMs;
  final int minChars;
  final int maxSuggestions;
  final int fastTypingThresholdMs;

  bool get effectiveShowGhostText => showPopupMenu ? false : showGhostText;
  bool get shouldQueryCompletions => showPopupMenu || effectiveShowGhostText;

  AutocompleteSettingsData copyWith({
    bool? enabled,
    bool? showGhostText,
    bool? showPopupMenu,
    String? historyScope,
    bool? showSnippets,
    String? locale,
  }) =>
      AutocompleteSettingsData(
        enabled: enabled ?? this.enabled,
        showGhostText: showGhostText ?? this.showGhostText,
        showPopupMenu: showPopupMenu ?? this.showPopupMenu,
        historyScope: historyScope ?? this.historyScope,
        showSnippets: showSnippets ?? this.showSnippets,
        locale: locale ?? this.locale,
        debounceMs: debounceMs,
        minChars: minChars,
        maxSuggestions: maxSuggestions,
        fastTypingThresholdMs: fastTypingThresholdMs,
      );

  @override
  bool operator ==(Object other) =>
      other is AutocompleteSettingsData &&
      enabled == other.enabled &&
      showGhostText == other.showGhostText &&
      showPopupMenu == other.showPopupMenu &&
      historyScope == other.historyScope &&
      showSnippets == other.showSnippets &&
      locale == other.locale;

  @override
  int get hashCode => Object.hash(
        enabled,
        showGhostText,
        showPopupMenu,
        historyScope,
        showSnippets,
        locale,
      );
}

class AutocompleteState {
  const AutocompleteState({
    this.suggestions = const [],
    this.selectedIndex = -1,
    this.popupVisible = false,
    this.ghostFullSuggestion = '',
    this.ghostInput = '',
    this.ghostCursorAdvanceCells = 0,
    this.subDirPanels = const [],
    this.subDirFocusLevel = -1,
  });

  static const empty = AutocompleteState();

  final List<CompletionSuggestion> suggestions;
  final int selectedIndex;
  final bool popupVisible;
  final String ghostFullSuggestion;
  final String ghostInput;
  final int ghostCursorAdvanceCells;
  final List<SubDirPanel> subDirPanels;
  final int subDirFocusLevel;

  String get ghostText {
    if (ghostFullSuggestion.isEmpty ||
        !ghostFullSuggestion.startsWith(ghostInput)) {
      return '';
    }
    return ghostFullSuggestion.substring(ghostInput.length);
  }

  bool get hasGhostText => ghostText.isNotEmpty;

  AutocompleteState copyWith({
    List<CompletionSuggestion>? suggestions,
    int? selectedIndex,
    bool? popupVisible,
    String? ghostFullSuggestion,
    String? ghostInput,
    int? ghostCursorAdvanceCells,
    List<SubDirPanel>? subDirPanels,
    int? subDirFocusLevel,
  }) =>
      AutocompleteState(
        suggestions: suggestions ?? this.suggestions,
        selectedIndex: selectedIndex ?? this.selectedIndex,
        popupVisible: popupVisible ?? this.popupVisible,
        ghostFullSuggestion: ghostFullSuggestion ?? this.ghostFullSuggestion,
        ghostInput: ghostInput ?? this.ghostInput,
        ghostCursorAdvanceCells:
            ghostCursorAdvanceCells ?? this.ghostCursorAdvanceCells,
        subDirPanels: subDirPanels ?? this.subDirPanels,
        subDirFocusLevel: subDirFocusLevel ?? this.subDirFocusLevel,
      );
}

class TerminalAutocompleteController extends ChangeNotifier {
  TerminalAutocompleteController({
    required ActiveTerminalSession session,
    required CommandHistoryStore historyStore,
    AutocompleteSettingsData settings = const AutocompleteSettingsData(),
    List<CommandSnippet> snippets = const [],
    CompletionEngine? engine,
    RemoteDirectoryLister? directoryLister,
    DateTime Function()? now,
  })  : _session = session,
        _historyStore = historyStore,
        _settings = settings,
        _snippets = snippets,
        _engine = engine ?? CompletionEngine(historyStore: historyStore),
        _directoryLister = directoryLister ??
            (session.sshClient != null
                ? createSshDirectoryLister(session.sshClient!)
                : null),
        _now = now ?? DateTime.now {
    _bindSession(_session);
    _clearedSub = _historyStore.onCleared.listen((_) => _onHistoryCleared());
  }

  static const int _echoValidationMaxWaitMs = 3000;

  ActiveTerminalSession _session;
  final CommandHistoryStore _historyStore;
  final CompletionEngine _engine;
  RemoteDirectoryLister? _directoryLister;
  final DateTime Function() _now;
  late final StreamSubscription<void> _clearedSub;

  AutocompleteSettingsData _settings;
  List<CommandSnippet> _snippets;
  AutocompleteState _state = AutocompleteState.empty;

  String _typedInputBuffer = '';
  bool _typedBufferReliable = true;
  String _previewBaseline = '';
  bool _previewActive = false;
  String? _lastAcceptedCommand;
  bool _suppressNextEnterRecord = false;

  Timer? _debounceTimer;
  DateTime? _lastKeystrokeAt;
  String? _echoValidationTyped;
  DateTime? _echoValidationStartedAt;
  PromptDetectionResult? _lastPrompt;

  int _fetchVersion = 0;
  int _subDirFetchVersion = 0;
  bool _disposed = false;

  AutocompleteState get state => _state;
  AutocompleteSettingsData get settings => _settings;
  ActiveTerminalSession get session => _session;

  String get _hostOs => CommandSpecLoader.normalizeHostOs(
      _session.systemInfo?.platform ?? _session.host.distro);

  bool get _isNetworkDevice => false;

  void _bindSession(ActiveTerminalSession target) {
    final sink = target.outputSink;
    if (sink != null) {
      sink.onUserInput = handleUserInput;
    }
  }

  void _unbindSession(ActiveTerminalSession target) {
    final sink = target.outputSink;
    if (sink != null && sink.onUserInput == handleUserInput) {
      sink.onUserInput = null;
    }
  }

  void updateSession(
    ActiveTerminalSession nextSession, {
    RemoteDirectoryLister? directoryLister,
  }) {
    if (identical(_session, nextSession)) return;
    _unbindSession(_session);
    _session = nextSession;
    _directoryLister = directoryLister ??
        (nextSession.sshClient != null
            ? createSshDirectoryLister(nextSession.sshClient!)
            : null);
    _bindSession(_session);
    _typedInputBuffer = '';
    _typedBufferReliable = true;
    _previewBaseline = '';
    _previewActive = false;
    _lastAcceptedCommand = null;
    clearState();
  }

  void updateSettings(AutocompleteSettingsData nextSettings) {
    if (_settings == nextSettings) return;
    final wasEnabled = _settings.enabled;
    _settings = nextSettings;
    if (!nextSettings.enabled || !nextSettings.shouldQueryCompletions) {
      if (wasEnabled) {
        _typedInputBuffer = '';
        _typedBufferReliable = true;
        _previewActive = false;
        _lastAcceptedCommand = null;
      }
      clearState();
      return;
    }
    if (!nextSettings.showPopupMenu && _state.popupVisible) {
      _setState(_state.copyWith(
        popupVisible: false,
        suggestions: const [],
        selectedIndex: -1,
        subDirPanels: const [],
        subDirFocusLevel: -1,
      ));
    }
    if (!nextSettings.effectiveShowGhostText && _state.hasGhostText) {
      _setState(_state.copyWith(
        ghostFullSuggestion: '',
        ghostInput: '',
        ghostCursorAdvanceCells: 0,
      ));
    }
  }

  void updateSnippets(List<CommandSnippet> snippets) {
    _snippets = snippets;
  }

  void _setState(AutocompleteState next) {
    if (_disposed) return;
    _state = next;
    notifyListeners();
  }

  void clearState() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _echoValidationTyped = null;
    _echoValidationStartedAt = null;
    _fetchVersion++;
    _subDirFetchVersion++;
    if (_state.popupVisible ||
        _state.suggestions.isNotEmpty ||
        _state.hasGhostText ||
        _state.subDirPanels.isNotEmpty) {
      _setState(AutocompleteState.empty);
    }
  }

  void closePopup() {
    if (_previewActive) {
      _renderPreviewSelection(-1);
      _previewActive = false;
    }
    clearState();
  }

  void onTerminalChanged() {
    if (_disposed || !_settings.enabled) return;
    if (_session.terminal.isUsingAltBuffer) {
      if (_state.popupVisible || _state.hasGhostText) {
        clearState();
      }
      return;
    }
    if (_state.hasGhostText) {
      final advance = _computeGhostCursorAdvanceCells(
        _session.terminal,
        _state.ghostInput,
      );
      if (advance != _state.ghostCursorAdvanceCells) {
        _setState(_state.copyWith(ghostCursorAdvanceCells: advance));
      }
    }
  }

  void handleUserInput(String data) {
    if (_disposed || !_settings.enabled || data.isEmpty) return;

    final now = _now();
    final elapsedMs = _lastKeystrokeAt != null
        ? now.difference(_lastKeystrokeAt!).inMilliseconds
        : 1000;
    _lastKeystrokeAt = now;

    if (data == '\r' || data == '\n') {
      if (_suppressNextEnterRecord) {
        _suppressNextEnterRecord = false;
      } else {
        final accepted = _lastAcceptedCommand;
        if (accepted != null && accepted.isNotEmpty) {
          _historyStore.recordCommand(
            accepted,
            hostId: _session.host.id,
            os: _hostOs,
          );
        } else {
          final aligned = getAlignedPrompt(
            _session.terminal,
            _typedInputBuffer,
            _typedBufferReliable,
          );
          final cmd = getCommandToRecordOnEnter(
            aligned.prompt,
            aligned.alignedTyped,
            _typedInputBuffer,
            _typedBufferReliable,
          );
          if (cmd != null && cmd.isNotEmpty) {
            _historyStore.recordCommand(
              cmd,
              hostId: _session.host.id,
              os: _hostOs,
            );
          }
        }
        _lastAcceptedCommand = null;
      }
      _typedInputBuffer = '';
      _typedBufferReliable = true;
      _previewBaseline = '';
      _previewActive = false;
      clearState();
      return;
    }

    if (data == '\x03' || data == '\x15') {
      _typedInputBuffer = '';
      _typedBufferReliable = true;
      _previewBaseline = '';
      _previewActive = false;
      _lastAcceptedCommand = null;
      clearState();
      return;
    }

    if (data == '\x7f' || data == '\b') {
      if (_typedInputBuffer.isNotEmpty) {
        final chars = _typedInputBuffer.runes.toList();
        chars.removeLast();
        _typedInputBuffer = String.fromCharCodes(chars);
      }
    } else if (data == '\x17') {
      _typedInputBuffer =
          _typedInputBuffer.replaceFirst(RegExp(r'\s*\S+\s*$'), '');
    } else if (data.startsWith('\x1b[200~')) {
      const prefix = '\x1b[200~';
      const suffix = '\x1b[201~';
      final endIdx = data.indexOf(suffix);
      final content = endIdx >= 0
          ? data.substring(prefix.length, endIdx)
          : data.substring(prefix.length);
      _typedInputBuffer += content;
      _lastAcceptedCommand = null;
      clearState();
      return;
    } else if (data.startsWith('\x1b') && data != '\x1b') {
      _typedInputBuffer = '';
      _typedBufferReliable = false;
      _lastAcceptedCommand = null;
      clearState();
      return;
    } else if (data.length == 1 && data.codeUnitAt(0) >= 32) {
      _typedInputBuffer += data;
    } else if (data.length > 1 && !data.startsWith('\x1b')) {
      final lastCr = data.lastIndexOf('\r');
      final lastLf = data.lastIndexOf('\n');
      final nlIdx = math.max(lastCr, lastLf);
      if (nlIdx >= 0) {
        _typedInputBuffer = data.substring(nlIdx + 1);
        _typedBufferReliable = true;
        _lastAcceptedCommand = null;
        clearState();
        return;
      }
      _typedInputBuffer += data;
    } else if (data.length == 1 && data.codeUnitAt(0) < 32) {
      _typedInputBuffer = '';
      _typedBufferReliable = false;
      _lastAcceptedCommand = null;
      clearState();
      return;
    }

    _lastAcceptedCommand = null;
    _previewActive = false;
    if (_typedBufferReliable) {
      _previewBaseline = _typedInputBuffer;
    }

    if (_settings.showPopupMenu) {
      final currentInput = _typedBufferReliable ? _typedInputBuffer : null;
      _syncPopupToInput(
        currentInput != null && currentInput.length >= _settings.minChars
            ? currentInput
            : null,
      );
    }

    if (_settings.effectiveShowGhostText) {
      if (_typedBufferReliable) {
        _adjustGhostToInput(_typedInputBuffer);
      } else {
        _applyGhostKeystroke(data);
      }
    }

    final isFastTyping = elapsedMs < _settings.fastTypingThresholdMs;
    _debounceTimer?.cancel();
    final delayMs =
        isFastTyping ? _settings.debounceMs * 3 : _settings.debounceMs;
    _debounceTimer = Timer(Duration(milliseconds: delayMs), () {
      _debounceTimer = null;
      unawaited(fetchSuggestions());
    });
  }

  void _syncPopupToInput(String? input) {
    if (!_state.popupVisible || _state.suggestions.isEmpty) return;
    if (input == null) {
      _setState(AutocompleteState.empty);
      return;
    }
    final normalizedInput = input.toLowerCase();
    final inputCtx = CompletionEngine.parseCommandLine(input);
    final allowFuzzy = input.length >= 2 && inputCtx.wordIndex == 0;
    final filtered = _state.suggestions.where((suggestion) {
      if (suggestion.source == SuggestionSource.snippet) return false;
      if (suggestion.source != SuggestionSource.history) return true;
      final text = suggestion.text.toLowerCase();
      if (suggestion.historyMatch == 'path-argument') {
        final sugCtx = CompletionEngine.parseCommandLine(suggestion.text);
        final currentArg = _stripQuotes(inputCtx.currentWord).toLowerCase();
        final sugArg = _stripQuotes(sugCtx.currentWord).toLowerCase();
        return sugCtx.commandName.toLowerCase() ==
                inputCtx.commandName.toLowerCase() &&
            sugArg.startsWith(currentArg);
      }
      if (text.length <= normalizedInput.length) return false;
      return text.startsWith(normalizedInput) ||
          (allowFuzzy && _isSubsequence(normalizedInput, text));
    }).toList(growable: false);

    if (filtered.isEmpty) {
      _setState(AutocompleteState.empty);
      return;
    }
    _setState(
      _state.copyWith(
        suggestions: filtered,
        selectedIndex: -1,
        subDirPanels: const [],
        subDirFocusLevel: -1,
      ),
    );
  }

  void _adjustGhostToInput(String newInput) {
    if (_state.ghostFullSuggestion.isEmpty) return;
    if (_state.ghostFullSuggestion.startsWith(newInput) &&
        _state.ghostFullSuggestion.length > newInput.length) {
      _setState(
        _state.copyWith(
          ghostInput: newInput,
          ghostCursorAdvanceCells:
              _computeGhostCursorAdvanceCells(_session.terminal, newInput),
        ),
      );
    } else {
      _setState(
        _state.copyWith(
          ghostFullSuggestion: '',
          ghostInput: '',
          ghostCursorAdvanceCells: 0,
        ),
      );
    }
  }

  void _applyGhostKeystroke(String data) {
    if (_state.ghostFullSuggestion.isEmpty) return;
    if (data == '\x7f' || data == '\b') {
      if (_state.ghostInput.isEmpty) {
        _setState(
          _state.copyWith(
            ghostFullSuggestion: '',
            ghostInput: '',
            ghostCursorAdvanceCells: 0,
          ),
        );
        return;
      }
      final runes = _state.ghostInput.runes.toList();
      runes.removeLast();
      _adjustGhostToInput(String.fromCharCodes(runes));
      return;
    }
    if (data.length == 1 && data.codeUnitAt(0) >= 32) {
      _adjustGhostToInput('${_state.ghostInput}$data');
    }
  }

  Future<void> fetchSuggestions() async {
    if (_disposed || !_settings.enabled) return;
    final terminal = _session.terminal;
    if (terminal.isUsingAltBuffer) {
      clearState();
      return;
    }
    if (!_settings.shouldQueryCompletions) {
      clearState();
      return;
    }

    final aligned =
        getAlignedPrompt(terminal, _typedInputBuffer, _typedBufferReliable);
    _lastPrompt = aligned.prompt;

    if (shouldBlockAutocompleteForSensitivePrompt(
      sensitiveInputActive: false,
      promptText: aligned.prompt.promptText,
    )) {
      clearState();
      return;
    }

    if (!aligned.allowExternalProviders) {
      final typed = _typedInputBuffer;
      final startedAt =
          (_echoValidationTyped == typed && _echoValidationStartedAt != null)
              ? _echoValidationStartedAt!
              : _now();
      clearState();
      final withinWait = typed.isNotEmpty &&
          !_disposed &&
          _now().difference(startedAt).inMilliseconds <
              _echoValidationMaxWaitMs;
      if (withinWait) {
        _echoValidationTyped = typed;
        _echoValidationStartedAt = startedAt;
        _debounceTimer = Timer(
          Duration(milliseconds: _settings.debounceMs),
          () {
            _debounceTimer = null;
            unawaited(fetchSuggestions());
          },
        );
      }
      return;
    }

    _echoValidationTyped = null;
    _echoValidationStartedAt = null;

    final version = ++_fetchVersion;
    final input = resolveAutocompleteQueryInput(
      aligned.prompt,
      _typedInputBuffer,
      _typedBufferReliable,
    );
    if (!aligned.prompt.isAtPrompt ||
        input == null ||
        input.length < _settings.minChars) {
      clearState();
      return;
    }

    if (hasTextAfterCursor(terminal)) {
      clearState();
      return;
    }

    final parsedInput = CompletionEngine.parseCommandLine(input);
    final cwd = resolveAutocompleteCwd(
      promptText: aligned.prompt.promptText,
      currentWord: parsedInput.currentWord,
      fallbackCwd: _session.currentWorkingDirectory,
      os: _hostOs,
    );

    List<CompletionSuggestion>? settled;
    List<CompletionSuggestion>? pendingLatePaths;

    bool isQueryStillActive() {
      if (_disposed || version != _fetchVersion) return false;
      if (terminal.isUsingAltBuffer) {
        clearState();
        return false;
      }
      final current =
          getAlignedPrompt(terminal, _typedInputBuffer, _typedBufferReliable);
      final currentInput = resolveAutocompleteQueryInput(
        current.prompt,
        _typedInputBuffer,
        _typedBufferReliable,
      );
      if (!current.prompt.isAtPrompt || currentInput == null) return false;
      if (currentInput == input) return true;
      return _previewActive && _previewBaseline == input;
    }

    void applyCompletions(
      List<CompletionSuggestion> rawList, {
      bool preserveSelection = false,
    }) {
      var list = rawList;
      if (isProgramInputPromptText(aligned.prompt.promptText)) {
        list = list
            .where((s) => s.source == SuggestionSource.snippet)
            .toList(growable: false);
      }

      if (_settings.effectiveShowGhostText) {
        final nextGhost = list
            .where((s) => s.source != SuggestionSource.snippet)
            .map((s) => s.text)
            .firstOrNull;
        final activeGhost =
            _state.hasGhostText ? _state.ghostFullSuggestion : null;
        final decision = decideGhostSuggestion(activeGhost, input, nextGhost);
        switch (decision) {
          case GhostKeep():
            _setState(
              _state.copyWith(
                ghostInput: input,
                ghostCursorAdvanceCells:
                    _computeGhostCursorAdvanceCells(terminal, input),
                popupVisible: false,
              ),
            );
          case GhostShow(:final suggestion):
            _setState(
              _state.copyWith(
                ghostFullSuggestion: suggestion,
                ghostInput: input,
                ghostCursorAdvanceCells:
                    _computeGhostCursorAdvanceCells(terminal, input),
                popupVisible: false,
              ),
            );
          case GhostHide():
            _setState(
              _state.copyWith(
                ghostFullSuggestion: '',
                ghostInput: '',
                ghostCursorAdvanceCells: 0,
                popupVisible: false,
              ),
            );
        }
        return;
      }

      if (_settings.showPopupMenu && list.isNotEmpty) {
        final nextIndex = preserveSelection
            ? _resolvePreservedSuggestionIndex(
                _state.suggestions,
                _state.selectedIndex,
                list,
              )
            : -1;
        _setState(
          _state.copyWith(
            suggestions: list,
            selectedIndex: nextIndex,
            popupVisible: true,
            subDirPanels: preserveSelection ? _state.subDirPanels : const [],
            subDirFocusLevel: preserveSelection ? _state.subDirFocusLevel : -1,
            ghostFullSuggestion: '',
            ghostInput: '',
          ),
        );
      } else {
        _setState(AutocompleteState.empty);
      }
    }

    final completions = await _engine.getCompletions(
      input,
      hostId: _session.host.id,
      hostGroup: _session.host.group,
      os: _hostOs,
      maxResults: _settings.maxSuggestions,
      sessionId: _session.id,
      directoryLister: _directoryLister,
      skipPathCompletion: _isNetworkDevice || !_session.connected,
      cwd: cwd,
      snippets: _settings.showSnippets ? _snippets : const [],
      showSnippets: _settings.showSnippets,
      historyScope: _settings.historyScope,
      locale: _settings.locale,
      onLatePathSuggestions: (latePaths) {
        if (!isQueryStillActive()) return;
        if (settled == null) {
          pendingLatePaths = latePaths;
          return;
        }
        final merged = _mergeLatePathSuggestions(settled!, latePaths);
        settled = merged;
        applyCompletions(merged, preserveSelection: true);
      },
    );

    if (!isQueryStillActive()) return;
    var finalResults = completions;
    if (pendingLatePaths != null) {
      finalResults = _mergeLatePathSuggestions(completions, pendingLatePaths!);
      pendingLatePaths = null;
    }
    settled = finalResults;
    applyCompletions(finalResults);
  }

  List<CompletionSuggestion> _mergeLatePathSuggestions(
    List<CompletionSuggestion> base,
    List<CompletionSuggestion> latePaths,
  ) {
    final withoutPaths =
        base.where((s) => s.source != SuggestionSource.path).toList();
    final indexByText = <String, int>{
      for (var i = 0; i < withoutPaths.length; i++) withoutPaths[i].text: i,
    };
    for (final item in latePaths) {
      final existingIdx = indexByText[item.text];
      if (existingIdx != null) {
        withoutPaths[existingIdx] = item;
      } else {
        indexByText[item.text] = withoutPaths.length;
        withoutPaths.add(item);
      }
    }
    withoutPaths.sort((a, b) => b.score.compareTo(a.score));
    final limit = math.max(1, _settings.maxSuggestions);
    return withoutPaths.length <= limit
        ? withoutPaths
        : withoutPaths.sublist(0, limit);
  }

  /// Handles hardware keyboard or quick-key bar navigation.
  /// Returns `true` if autocomplete consumed the event, `false` to pass through.
  bool handleKeyAction(AutocompleteKeyAction action) {
    if (!_settings.enabled) return false;
    final s = _state;

    // 1. Sub-directory panel focused
    if (s.popupVisible &&
        s.suggestions.isNotEmpty &&
        s.subDirFocusLevel >= 0 &&
        s.subDirFocusLevel < s.subDirPanels.length) {
      final level = s.subDirFocusLevel;
      final panel = s.subDirPanels[level];
      switch (action) {
        case AutocompleteKeyAction.arrowUp:
        case AutocompleteKeyAction.arrowDown:
          if (panel.entries.isEmpty) return true;
          final nextIdx = action == AutocompleteKeyAction.arrowUp
              ? (panel.selectedIndex <= 0
                  ? panel.entries.length - 1
                  : panel.selectedIndex - 1)
              : (panel.selectedIndex >= panel.entries.length - 1
                  ? 0
                  : panel.selectedIndex + 1);
          final updated = [...s.subDirPanels.sublist(0, level + 1)];
          updated[level] = panel.copyWith(selectedIndex: nextIdx);
          _setState(s.copyWith(subDirPanels: updated));
          final entry = panel.entries[nextIdx];
          _renderSubDirPath(level, entry);
          if (entry.type == DirEntryType.directory) {
            _expandSubDir(level, entry);
          }
          return true;
        case AutocompleteKeyAction.arrowLeft:
          stepBackSubDir();
          return true;
        case AutocompleteKeyAction.arrowRight:
          if (panel.selectedIndex >= 0 &&
              panel.selectedIndex < panel.entries.length) {
            final entry = panel.entries[panel.selectedIndex];
            if (entry.type == DirEntryType.directory) {
              _expandSubDir(level, entry, moveFocus: true);
              return true;
            }
          }
          return false;
        case AutocompleteKeyAction.enter:
        case AutocompleteKeyAction.tab:
          if (panel.selectedIndex >= 0 &&
              panel.selectedIndex < panel.entries.length) {
            selectSubDirEntry(level, panel.entries[panel.selectedIndex]);
            return true;
          }
          return false;
        case AutocompleteKeyAction.escape:
          if (level > 0) {
            _setState(
              s.copyWith(
                subDirPanels: s.subDirPanels.sublist(0, level),
                subDirFocusLevel: level - 1,
              ),
            );
          } else {
            _setState(
              s.copyWith(subDirPanels: const [], subDirFocusLevel: -1),
            );
          }
          return true;
        case AutocompleteKeyAction.ctrlOrAltArrowRight:
          return false;
      }
    }

    // 2. Right arrow: expand sub-dir or accept ghost text
    if (action == AutocompleteKeyAction.arrowRight) {
      if (s.popupVisible &&
          s.selectedIndex >= 0 &&
          s.selectedIndex < s.suggestions.length &&
          s.subDirPanels.isNotEmpty) {
        final selected = s.suggestions[s.selectedIndex];
        if (selected.fileType == DirEntryType.directory) {
          final panels = [...s.subDirPanels];
          panels[0] = panels[0].copyWith(selectedIndex: 0);
          _setState(s.copyWith(subDirPanels: panels, subDirFocusLevel: 0));
          final firstEntry = panels[0].entries.firstOrNull;
          if (firstEntry?.type == DirEntryType.directory) {
            _expandSubDir(0, firstEntry!);
          }
          return true;
        }
      }
      if (s.hasGhostText) {
        acceptGhostText();
        return true;
      }
      return false;
    }

    // 3. Ctrl+Right / Alt+Right: accept next word of ghost text
    if (action == AutocompleteKeyAction.ctrlOrAltArrowRight) {
      if (s.hasGhostText) {
        _acceptNextGhostWord();
        return true;
      }
      return false;
    }

    // 4. Tab: dismiss popup/ghost and pass through to native shell completion
    if (action == AutocompleteKeyAction.tab) {
      if (s.popupVisible || s.hasGhostText) {
        _previewActive = false;
        clearState();
      }
      return false;
    }

    // 5. Popup navigation
    if (s.popupVisible && s.suggestions.isNotEmpty) {
      if (action == AutocompleteKeyAction.arrowUp ||
          action == AutocompleteKeyAction.arrowDown) {
        final n = s.suggestions.length;
        final cur = s.selectedIndex;
        final next = action == AutocompleteKeyAction.arrowDown
            ? (cur >= n - 1 ? -1 : cur + 1)
            : (cur <= -1 ? n - 1 : cur - 1);
        _setState(
          s.copyWith(
            selectedIndex: next,
            subDirPanels: const [],
            subDirFocusLevel: -1,
          ),
        );
        _renderPreviewSelection(next);
        if (next >= 0) {
          _fetchSubDirForIndex(next);
        }
        return true;
      }

      if (action == AutocompleteKeyAction.enter) {
        final selected =
            s.selectedIndex >= 0 && s.selectedIndex < s.suggestions.length
                ? s.suggestions[s.selectedIndex]
                : null;
        if (selected?.source == SuggestionSource.snippet &&
            selected?.snippet != null) {
          final ok = _acceptSnippet(selected!.snippet!);
          _previewActive = false;
          if (!ok) {
            clearState();
            return false;
          }
          return true;
        }
        clearState();
        _previewActive = false;
        return false; // Let Enter reach the shell
      }

      if (action == AutocompleteKeyAction.escape) {
        closePopup();
        return true;
      }
    }

    return false;
  }

  void acceptGhostText() {
    final s = _state;
    if (!s.hasGhostText) return;
    final full = s.ghostFullSuggestion;
    String tail;
    String? nextBuffer;
    if (_typedBufferReliable && full.startsWith(_typedInputBuffer)) {
      tail = full.substring(_typedInputBuffer.length);
      nextBuffer = full;
    } else {
      tail = s.ghostText;
      nextBuffer = null;
    }
    if (tail.isNotEmpty) {
      _session.writeRawToShell(tail);
      _lastAcceptedCommand = full;
      if (nextBuffer != null) {
        _typedInputBuffer = nextBuffer;
        _typedBufferReliable = true;
      }
    }
    clearState();
  }

  void _acceptNextGhostWord() {
    final ghost = _state.ghostText;
    if (ghost.isEmpty) return;
    var end = 0;
    while (end < ghost.length && ghost[end] == ' ') {
      end++;
    }
    while (end < ghost.length && ghost[end] != ' ') {
      end++;
    }
    final nextWord = ghost.substring(0, end);
    if (nextWord.isEmpty) return;
    _session.writeRawToShell(nextWord);
    if (_typedBufferReliable) {
      _typedInputBuffer += nextWord;
    }
    final nextInput = '${_state.ghostInput}$nextWord';
    if (_state.ghostFullSuggestion.startsWith(nextInput) &&
        _state.ghostFullSuggestion.length > nextInput.length) {
      _setState(
        _state.copyWith(
          ghostInput: nextInput,
          ghostCursorAdvanceCells:
              _computeGhostCursorAdvanceCells(_session.terminal, nextInput),
        ),
      );
    } else {
      clearState();
    }
  }

  void selectSuggestion(CompletionSuggestion suggestion) {
    if (suggestion.source == SuggestionSource.snippet &&
        suggestion.snippet != null) {
      _acceptSnippet(suggestion.snippet!);
      _previewActive = false;
      return;
    }
    final aligned = getAlignedPrompt(
      _session.terminal,
      _typedInputBuffer,
      _typedBufferReliable,
    );
    final seq = computeAutocompleteAcceptWrite(
      prompt: aligned.prompt,
      typedBuffer: _typedInputBuffer,
      typedBufferReliable: _typedBufferReliable,
      candidate: suggestion.text,
      os: _hostOs,
    );
    if (seq != null && seq.isNotEmpty) {
      _session.writeRawToShell(seq);
    }
    _typedInputBuffer = suggestion.text;
    _typedBufferReliable = true;
    _previewBaseline = suggestion.text;
    _previewActive = false;
    _lastAcceptedCommand = suggestion.text;
    clearState();

    if (suggestion.source == SuggestionSource.path &&
        suggestion.fileType == DirEntryType.directory) {
      Timer(const Duration(milliseconds: 50), () {
        if (!_disposed) unawaited(fetchSuggestions());
      });
    }
  }

  void expandDirectoryForTouch(int index) {
    if (index < 0 || index >= _state.suggestions.length) return;
    final suggestion = _state.suggestions[index];
    if (suggestion.source != SuggestionSource.path ||
        suggestion.fileType != DirEntryType.directory) {
      return;
    }
    _setState(
      _state.copyWith(
        selectedIndex: index,
        subDirPanels: const [],
        subDirFocusLevel: -1,
      ),
    );
    _fetchSubDirForIndex(index, focusAfterFetch: true);
  }

  void stepBackSubDir() {
    final level = _state.subDirFocusLevel;
    if (level < 0) return;
    if (level == 0) {
      _setState(_state.copyWith(subDirFocusLevel: -1));
    } else {
      _setState(
        _state.copyWith(
          subDirPanels: _state.subDirPanels.sublist(0, level + 1),
          subDirFocusLevel: level - 1,
        ),
      );
    }
  }

  void expandSubDirEntryForTouch(int level, DirEntry entry) {
    if (entry.type != DirEntryType.directory) return;
    _expandSubDir(level, entry, moveFocus: true);
  }

  void selectSubDirEntry(int level, DirEntry entry) {
    if (level < 0 || level >= _state.subDirPanels.length) return;
    final panel = _state.subDirPanels[level];
    final aligned = getAlignedPrompt(
      _session.terminal,
      _typedInputBuffer,
      _typedBufferReliable,
    );
    final line = resolveAutocompleteQueryInput(
      aligned.prompt,
      _typedInputBuffer,
      _typedBufferReliable,
    );
    if (line == null) return;

    final parsed = CompletionEngine.parseCommandLine(line);
    final cmdPrefix = parsed.tokens.sublist(0, parsed.wordIndex).join(' ') +
        (parsed.wordIndex > 0 ? ' ' : '');
    final currentToken = parsed.currentWord;
    final quotePrefix =
        currentToken.startsWith('"') || currentToken.startsWith("'")
            ? currentToken[0]
            : '';
    final quoteSuffix =
        quotePrefix.isNotEmpty && currentToken.endsWith(quotePrefix)
            ? quotePrefix
            : '';
    final suffix = entry.type == DirEntryType.directory ? '/' : '';
    final unsafeChars = RegExp(r'''[\\$'"|!<>;#~` ]''');
    final entryName =
        quotePrefix.isNotEmpty || !unsafeChars.hasMatch(entry.name)
            ? entry.name
            : shellEscape(entry.name);
    final dirPrefix =
        panel.dirPath.endsWith('/') ? panel.dirPath : '${panel.dirPath}/';
    final fullPath = '$dirPrefix$entryName$suffix';
    final newCommand = '$cmdPrefix$quotePrefix$fullPath$quoteSuffix';

    final seq = computeAutocompleteAcceptWrite(
      prompt: aligned.prompt,
      typedBuffer: _typedInputBuffer,
      typedBufferReliable: _typedBufferReliable,
      candidate: newCommand,
      os: _hostOs,
    );
    if (seq != null && seq.isNotEmpty) {
      _session.writeRawToShell(seq);
    }
    _typedInputBuffer = newCommand;
    _typedBufferReliable = true;
    _previewActive = false;
    _lastAcceptedCommand = newCommand;
    clearState();

    if (entry.type == DirEntryType.directory) {
      Timer(const Duration(milliseconds: 50), () {
        if (!_disposed) unawaited(fetchSuggestions());
      });
    }
  }

  void _renderPreviewSelection(int index) {
    final terminal = _session.terminal;
    final baseline = _previewBaseline;
    final selected = index >= 0 && index < _state.suggestions.length
        ? _state.suggestions[index]
        : null;
    final candidate =
        selected != null && selected.source != SuggestionSource.snippet
            ? selected.text
            : baseline;
    final aligned =
        getAlignedPrompt(terminal, _typedInputBuffer, _typedBufferReliable);
    final seq = computeAutocompleteAcceptWrite(
      prompt: aligned.prompt,
      typedBuffer: _typedInputBuffer,
      typedBufferReliable: _typedBufferReliable,
      candidate: candidate,
      os: _hostOs,
    );
    if (seq == null) return;
    if (seq.isNotEmpty) _session.writeRawToShell(seq);
    _typedInputBuffer = candidate;
    _typedBufferReliable = true;
    final isPreview = index >= 0 && candidate != baseline;
    _previewActive = isPreview;
    _lastAcceptedCommand = isPreview ? candidate : null;
  }

  void _renderSubDirPath(int level, DirEntry entry) {
    if (level < 0 || level >= _state.subDirPanels.length) return;
    final panel = _state.subDirPanels[level];
    final aligned = getAlignedPrompt(
      _session.terminal,
      _typedInputBuffer,
      _typedBufferReliable,
    );
    final line = resolveAutocompleteQueryInput(
      aligned.prompt,
      _typedInputBuffer,
      _typedBufferReliable,
    );
    if (line == null) return;

    final parsed = CompletionEngine.parseCommandLine(line);
    final cmdPrefix = parsed.tokens.sublist(0, parsed.wordIndex).join(' ') +
        (parsed.wordIndex > 0 ? ' ' : '');
    final currentToken = parsed.currentWord;
    final quotePrefix =
        currentToken.startsWith('"') || currentToken.startsWith("'")
            ? currentToken[0]
            : '';
    final quoteSuffix =
        quotePrefix.isNotEmpty && currentToken.endsWith(quotePrefix)
            ? quotePrefix
            : '';
    final suffix = entry.type == DirEntryType.directory ? '/' : '';
    final unsafeChars = RegExp(r'''[\\$'"|!<>;#~` ]''');
    final entryName =
        quotePrefix.isNotEmpty || !unsafeChars.hasMatch(entry.name)
            ? entry.name
            : shellEscape(entry.name);
    final dirPrefix =
        panel.dirPath.endsWith('/') ? panel.dirPath : '${panel.dirPath}/';
    final newCommand =
        '$cmdPrefix$quotePrefix$dirPrefix$entryName$suffix$quoteSuffix';

    final seq = computeAutocompleteAcceptWrite(
      prompt: aligned.prompt,
      typedBuffer: _typedInputBuffer,
      typedBufferReliable: _typedBufferReliable,
      candidate: newCommand,
      os: _hostOs,
    );
    if (seq == null) return;
    if (seq.isNotEmpty) _session.writeRawToShell(seq);
    _typedInputBuffer = newCommand;
    _typedBufferReliable = true;
    _previewActive = true;
    _lastAcceptedCommand = newCommand;
  }

  void _fetchSubDirForIndex(int index, {bool focusAfterFetch = false}) {
    if (index < 0 || index >= _state.suggestions.length) return;
    final item = _state.suggestions[index];
    if (item.source != SuggestionSource.path ||
        item.fileType != DirEntryType.directory ||
        _directoryLister == null) {
      _subDirFetchVersion++;
      if (_state.subDirPanels.isNotEmpty) {
        _setState(
          _state.copyWith(subDirPanels: const [], subDirFocusLevel: -1),
        );
      }
      return;
    }

    final aligned = getAlignedPrompt(
      _session.terminal,
      _typedInputBuffer,
      _typedBufferReliable,
    );
    final activePrompt =
        aligned.prompt.isAtPrompt ? aligned.prompt : _lastPrompt;
    final activeLine = activePrompt != null
        ? resolveAutocompleteQueryInput(
            activePrompt,
            _typedInputBuffer,
            _typedBufferReliable,
          )
        : null;
    final activeWord = activeLine != null
        ? CompletionEngine.parseCommandLine(activeLine).currentWord
        : CompletionEngine.parseCommandLine(item.text).currentWord;
    final cwd = resolveAutocompleteCwd(
      promptText: activePrompt?.promptText ?? '',
      currentWord: activeWord,
      fallbackCwd: _session.currentWorkingDirectory,
      os: _hostOs,
    );
    final dirPath = _normalizePathTokenForLookup(
      CompletionEngine.parseCommandLine(item.text).currentWord,
      cwd,
    );
    if (dirPath.isEmpty) return;

    final requestVersion = ++_subDirFetchVersion;
    unawaited(
      _engine.pathCompleter
          .listDirectoryEntries(
        dirPath,
        sessionId: _session.id,
        lister: _directoryLister,
        foldersOnly: false,
        limit: 50,
      )
          .then((entries) {
        if (_disposed ||
            requestVersion != _subDirFetchVersion ||
            _state.selectedIndex != index) {
          return;
        }
        final sorted = sortPathEntries(entries);
        final nextPanels = sorted.isNotEmpty
            ? [
                SubDirPanel(
                  entries: sorted,
                  selectedIndex: focusAfterFetch ? 0 : -1,
                  dirPath: dirPath.endsWith('/') ? dirPath : '$dirPath/',
                ),
              ]
            : const <SubDirPanel>[];
        _setState(
          _state.copyWith(
            subDirPanels: nextPanels,
            subDirFocusLevel: focusAfterFetch && nextPanels.isNotEmpty ? 0 : -1,
          ),
        );
      }),
    );
  }

  void _expandSubDir(int level, DirEntry entry, {bool moveFocus = false}) {
    if (level < 0 || level >= _state.subDirPanels.length) return;
    if (entry.type != DirEntryType.directory || _directoryLister == null) {
      return;
    }
    final panel = _state.subDirPanels[level];
    final parentPath =
        panel.dirPath.endsWith('/') ? panel.dirPath : '${panel.dirPath}/';
    final childPath = '$parentPath${entry.name}/';
    final requestVersion = ++_subDirFetchVersion;
    unawaited(
      _engine.pathCompleter
          .listDirectoryEntries(
        childPath,
        sessionId: _session.id,
        lister: _directoryLister,
        foldersOnly: false,
        limit: 50,
      )
          .then((entries) {
        if (_disposed ||
            requestVersion != _subDirFetchVersion ||
            entries.isEmpty) {
          return;
        }
        if (level >= _state.subDirPanels.length ||
            _state.subDirPanels[level].dirPath != panel.dirPath) {
          return;
        }
        final sorted = sortPathEntries(entries);
        final nextPanels = [
          ..._state.subDirPanels.sublist(0, level + 1),
          SubDirPanel(
            entries: sorted,
            selectedIndex: moveFocus ? 0 : -1,
            dirPath: childPath,
          ),
        ];
        _setState(
          _state.copyWith(
            subDirPanels: nextPanels,
            subDirFocusLevel: moveFocus ? level + 1 : _state.subDirFocusLevel,
          ),
        );
      }),
    );
  }

  bool _acceptSnippet(CommandSnippet snippet) {
    final aligned = getAlignedPrompt(
      _session.terminal,
      _typedInputBuffer,
      _typedBufferReliable,
    );
    final line = resolveAutocompleteQueryInput(
      aligned.prompt,
      _typedInputBuffer,
      _typedBufferReliable,
    );
    if (line != null && line.isNotEmpty) {
      final clearSeq = computeSnippetAcceptClearSequence(
        line: line,
        os: _hostOs,
        promptText: aligned.prompt.promptText,
        snippetLabel: snippet.label,
      );
      if (clearSeq.isNotEmpty) _session.writeRawToShell(clearSeq);
    }
    final payload = snippet.autoRun ? '${snippet.command}\r' : snippet.command;
    _session.writeRawToShell(payload);
    if (snippet.autoRun) {
      _historyStore.recordCommand(
        snippet.command,
        hostId: _session.host.id,
        os: _hostOs,
      );
      _suppressNextEnterRecord = false;
      _typedInputBuffer = '';
      _typedBufferReliable = true;
      _lastAcceptedCommand = null;
    } else {
      _typedInputBuffer = snippet.command;
      _typedBufferReliable = true;
      _lastAcceptedCommand = snippet.command;
    }
    clearState();
    return true;
  }

  void _onHistoryCleared() {
    if (_previewActive) {
      _renderPreviewSelection(-1);
    }
    clearState();
    _previewActive = false;
    _lastAcceptedCommand = null;
  }

  static int _computeGhostCursorAdvanceCells(
    Terminal terminal,
    String input,
  ) {
    if (input.isEmpty) return 0;
    final detected = detectPrompt(terminal);
    if (!detected.isAtPrompt) return 0;
    final echoed = detected.userInput;
    if (echoed.endsWith(input)) return 0;
    var overlap = math.min(echoed.length, input.length);
    while (overlap > 0 && !echoed.endsWith(input.substring(0, overlap))) {
      overlap--;
    }
    final unechoed = input.substring(overlap);
    return stringCellWidth(unechoed);
  }

  static int _resolvePreservedSuggestionIndex(
    List<CompletionSuggestion> previous,
    int previousIdx,
    List<CompletionSuggestion> next,
  ) {
    if (previousIdx < 0 || previousIdx >= previous.length) return -1;
    final selected = previous[previousIdx];
    final exactIdx = next.indexWhere(
      (c) =>
          c.text == selected.text &&
          c.source == selected.source &&
          c.displayText == selected.displayText &&
          c.fileType == selected.fileType,
    );
    if (exactIdx >= 0) return exactIdx;
    return next.indexWhere((c) => c.text == selected.text);
  }

  static String _normalizePathTokenForLookup(String token, String? cwd) {
    final resolved = resolvePathComponents(token, cwd);
    if (resolved.filterPrefix.isEmpty) return resolved.dirToList;
    if (resolved.dirToList.isEmpty || resolved.dirToList == '.') {
      return resolved.filterPrefix;
    }
    final sep = resolved.dirToList.endsWith('/') ? '' : '/';
    return '${resolved.dirToList}$sep${resolved.filterPrefix}';
  }

  static String _stripQuotes(String token) {
    var s = token.trim();
    if (s.startsWith('"') || s.startsWith("'")) s = s.substring(1);
    if (s.endsWith('"') || s.endsWith("'")) s = s.substring(0, s.length - 1);
    return s.replaceAll(r'\ ', ' ');
  }

  static bool _isSubsequence(String query, String target) {
    var qi = 0;
    for (var ti = 0; ti < target.length && qi < query.length; ti++) {
      if (target[ti] == query[qi]) qi++;
    }
    return qi == query.length;
  }

  @override
  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    unawaited(_clearedSub.cancel());
    _unbindSession(_session);
    super.dispose();
  }
}
