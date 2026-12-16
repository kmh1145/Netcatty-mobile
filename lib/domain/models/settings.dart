enum SyncProviderType { webdav, githubGist, s3 }

const minTerminalFontSize = 6.0;
const maxTerminalFontSize = 24.0;
const defaultAiEndpoint = 'https://api.openai.com/v1';
const defaultAiModel = 'gpt-6-luna';
const legacyDefaultAiModel = 'gpt-4.1-mini';
const maxAiChatHistoryMessages = 30;

/// Returns whether [endpoint] targets OpenAI's official API endpoint where
/// `gpt-4.1-mini` retires on 2027-01-14 and safely migrates to [defaultAiModel].
bool isOfficialOpenAiEndpoint(String endpoint) =>
    endpoint.trim().replaceFirst(RegExp(r'/+$'), '').toLowerCase() ==
    defaultAiEndpoint;
const defaultAiReasoningEffort = 'default';
const supportedAiReasoningEfforts = <String>[
  defaultAiReasoningEffort,
  'minimal',
  'low',
  'medium',
  'high',
];
const supportedCustomBackgroundAlignments = <String>{
  'topLeft',
  'topCenter',
  'topRight',
  'centerLeft',
  'center',
  'centerRight',
  'bottomLeft',
  'bottomCenter',
  'bottomRight',
};
const supportedCustomBackgroundScopes = <String>{'global', 'terminal'};
const supportedTabAnimations = <String>{'fade', 'slide'};
const supportedLiquidGlassModes = <String>{'none', 'standard', 'ultra'};
const supportedTerminalSplitDirections = <String>{'topBottom', 'leftRight'};
const supportedAutocompleteHistoryScopes = <String>{'host', 'global'};

class TerminalCustomKey {
  const TerminalCustomKey({
    required this.id,
    required this.label,
    required this.value,
  });

  factory TerminalCustomKey.fromJson(Map<String, dynamic> json) =>
      TerminalCustomKey(
        id: json['id']?.toString() ?? '',
        label: json['label']?.toString() ?? '',
        value: json['value']?.toString() ?? '',
      );

  final String id;
  final String label;
  final String value;

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'value': value,
      };
}

class TerminalHighlightRule {
  const TerminalHighlightRule({
    required this.id,
    required this.name,
    required this.pattern,
    this.isRegex = true,
    this.caseSensitive = false,
    this.foregroundColorValue,
    this.backgroundColorValue,
    this.bold = false,
    this.enabled = true,
  });

  factory TerminalHighlightRule.fromJson(Map<String, dynamic> json) =>
      TerminalHighlightRule(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        pattern: json['pattern']?.toString() ?? '',
        isRegex: json['isRegex'] != false,
        caseSensitive: json['caseSensitive'] == true,
        foregroundColorValue: (json['foregroundColorValue'] as num?)?.toInt(),
        backgroundColorValue: (json['backgroundColorValue'] as num?)?.toInt(),
        bold: json['bold'] == true,
        enabled: json['enabled'] != false,
      );

  final String id;
  final String name;
  final String pattern;
  final bool isRegex;
  final bool caseSensitive;
  final int? foregroundColorValue;
  final int? backgroundColorValue;
  final bool bold;
  final bool enabled;

  TerminalHighlightRule copyWith({
    String? id,
    String? name,
    String? pattern,
    bool? isRegex,
    bool? caseSensitive,
    int? foregroundColorValue,
    bool clearForegroundColor = false,
    int? backgroundColorValue,
    bool clearBackgroundColor = false,
    bool? bold,
    bool? enabled,
  }) =>
      TerminalHighlightRule(
        id: id ?? this.id,
        name: name ?? this.name,
        pattern: pattern ?? this.pattern,
        isRegex: isRegex ?? this.isRegex,
        caseSensitive: caseSensitive ?? this.caseSensitive,
        foregroundColorValue: clearForegroundColor
            ? null
            : (foregroundColorValue ?? this.foregroundColorValue),
        backgroundColorValue: clearBackgroundColor
            ? null
            : (backgroundColorValue ?? this.backgroundColorValue),
        bold: bold ?? this.bold,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'pattern': pattern,
        'isRegex': isRegex,
        'caseSensitive': caseSensitive,
        if (foregroundColorValue != null)
          'foregroundColorValue': foregroundColorValue,
        if (backgroundColorValue != null)
          'backgroundColorValue': backgroundColorValue,
        'bold': bold,
        'enabled': enabled,
      };
}

const defaultTerminalHighlightRules = <TerminalHighlightRule>[
  TerminalHighlightRule(
    id: 'preset-error',
    name: '错误 / 失败',
    pattern: r'\b(ERROR|FATAL|FAIL|FAILED|CRITICAL|EXCEPTION|PANIC)\b',
    isRegex: true,
    caseSensitive: false,
    foregroundColorValue: 0xFFFF5F56,
    bold: true,
  ),
  TerminalHighlightRule(
    id: 'preset-warn',
    name: '警告',
    pattern: r'\b(WARN|WARNING|DEPRECATED)\b',
    isRegex: true,
    caseSensitive: false,
    foregroundColorValue: 0xFFFFBD2E,
    bold: true,
  ),
  TerminalHighlightRule(
    id: 'preset-info',
    name: '信息 / 成功',
    pattern: r'\b(INFO|SUCCESS|OK|PASSED|READY)\b',
    isRegex: true,
    caseSensitive: false,
    foregroundColorValue: 0xFF27C93F,
  ),
  TerminalHighlightRule(
    id: 'preset-ipv4',
    name: 'IPv4 地址',
    pattern:
        r'\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?::\d{1,5})?\b',
    isRegex: true,
    caseSensitive: true,
    foregroundColorValue: 0xFF5AC8FA,
  ),
  TerminalHighlightRule(
    id: 'preset-timestamp',
    name: '时间戳',
    pattern:
        r'\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?\b',
    isRegex: true,
    caseSensitive: true,
    foregroundColorValue: 0xFFA78BFA,
  ),
];

class AppSettings {
  const AppSettings({
    this.themeMode = 'dark',
    this.uiThemeId = 'claude',
    this.serverViewMode = 'grid',
    this.hostSortMode = 'name',
    this.hostOrder = const [],
    this.terminalFontSize = 14,
    this.terminalSecureKeyboard = false,
    this.terminalTapToKeyboard = true,
    this.terminalImeSuggestions = true,
    this.terminalSplitDirection = 'topBottom',
    this.terminalAutocompleteEnabled = false,
    this.terminalAutocompleteGhostText = false,
    this.terminalAutocompletePopupMenu = true,
    this.terminalAutocompleteHistoryScope = 'host',
    this.terminalAutocompleteShowSnippets = true,
    this.hostTapConnects = true,
    this.liveActivityEnabled = true,
    this.liveActivityShowCommand = true,
    this.sftpSyntaxHighlight = true,
    this.customBackgroundEnabled = false,
    this.customBackgroundPath = '',
    this.customBackgroundOpacity = 0.35,
    this.customBackgroundAlignment = 'center',
    this.customBackgroundScope = 'global',
    this.floatingNavigationBar = true,
    this.tabAnimation = 'fade',
    this.liquidGlassMode = 'none',
    this.language = 'zh-CN',
    this.aiEndpoint = defaultAiEndpoint,
    this.aiModel = defaultAiModel,
    this.aiModels = const [defaultAiModel],
    this.aiReasoningEffort = defaultAiReasoningEffort,
    this.aiIncludeTerminalContext = false,
    this.aiApprovalMode = 'readonly',
    this.aiBackgroundAlerts = true,
    this.aiBackgroundLocation = false,
    this.autoSyncEnabled = false,
    this.autoCheckUpdates = true,
    this.includeBetaUpdates = false,
    this.skippedUpdateVersion = '',
    this.terminalQuickKeys = defaultTerminalQuickKeys,
    this.terminalCustomKeys = const [],
    this.terminalHighlightEnabled = false,
    this.terminalHighlightRules = defaultTerminalHighlightRules,
    this.hostProbeEnabled = false,
    this.hostProbeTimeoutMs = 2500,
    this.sftpPackedDownload = true,
  });

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final customKeys = (json['terminalCustomKeys'] as List? ?? const [])
        .whereType<Map>()
        .map((value) => TerminalCustomKey.fromJson(
              Map<String, dynamic>.from(value),
            ))
        .where((key) =>
            key.id.startsWith('custom-') &&
            key.label.isNotEmpty &&
            key.value.isNotEmpty)
        .toList(growable: false);
    final supported = {
      ...supportedTerminalQuickKeys,
      ...customKeys.map((key) => key.id),
    };
    final rawStoredOrder = (json['terminalQuickKeys'] as List? ?? const [])
        .map((value) => value.toString())
        .toList();
    final storedOrder = rawStoredOrder.where(supported.contains).toList();
    final order = storedOrder.isEmpty ||
            _sameStrings(rawStoredOrder, legacyDefaultTerminalQuickKeys) ||
            _sameStrings(
              rawStoredOrder,
              previousMobileDefaultTerminalQuickKeys,
            )
        ? defaultTerminalQuickKeys
        : storedOrder;
    final aiEndpoint = json['aiEndpoint']?.toString() ?? defaultAiEndpoint;
    final migrateLegacyModel = isOfficialOpenAiEndpoint(aiEndpoint);
    final rawSelectedAiModel =
        json['aiModel']?.toString().trim() ?? defaultAiModel;
    final selectedAiModel =
        migrateLegacyModel && rawSelectedAiModel == legacyDefaultAiModel
            ? defaultAiModel
            : rawSelectedAiModel;
    final aiModels = _normalizeAiModels(
      json['aiModels'],
      selectedAiModel: selectedAiModel,
      migrateLegacyDefault: migrateLegacyModel,
    );
    final autocompletePopupMenu =
        json['terminalAutocompletePopupMenu'] != false;
    final autocompleteGhostText = autocompletePopupMenu
        ? false
        : json['terminalAutocompleteGhostText'] == true;
    return AppSettings(
      themeMode: json['themeMode']?.toString() ?? 'dark',
      uiThemeId: json['uiThemeId']?.toString() ?? 'claude',
      serverViewMode: _serverViewMode(json['serverViewMode']?.toString()),
      hostSortMode: const {'name', 'recent', 'manual'}
              .contains(json['hostSortMode']?.toString())
          ? json['hostSortMode'].toString()
          : 'name',
      hostOrder: List<String>.unmodifiable(
        (json['hostOrder'] as List? ?? const []).map((id) => id.toString()),
      ),
      terminalFontSize: ((json['terminalFontSize'] as num?)?.toDouble() ?? 14)
          .clamp(minTerminalFontSize, maxTerminalFontSize)
          .toDouble(),
      terminalSecureKeyboard: json['terminalSecureKeyboard'] == true,
      terminalTapToKeyboard: json['terminalTapToKeyboard'] != false,
      terminalImeSuggestions: json['terminalImeSuggestions'] != false,
      terminalSplitDirection: _terminalSplitDirection(
        json['terminalSplitDirection']?.toString(),
      ),
      terminalAutocompleteEnabled: json['terminalAutocompleteEnabled'] == true,
      terminalAutocompleteGhostText: autocompleteGhostText,
      terminalAutocompletePopupMenu: autocompletePopupMenu,
      terminalAutocompleteHistoryScope: _autocompleteHistoryScope(
        json['terminalAutocompleteHistoryScope']?.toString(),
      ),
      terminalAutocompleteShowSnippets:
          json['terminalAutocompleteShowSnippets'] != false,
      hostTapConnects: json['hostTapConnects'] != false,
      liveActivityEnabled: json['liveActivityEnabled'] != false,
      liveActivityShowCommand: json['liveActivityShowCommand'] != false,
      sftpSyntaxHighlight: json['sftpSyntaxHighlight'] != false,
      customBackgroundEnabled: json['customBackgroundEnabled'] == true,
      customBackgroundPath: json['customBackgroundPath']?.toString() ?? '',
      customBackgroundOpacity:
          ((json['customBackgroundOpacity'] as num?)?.toDouble() ?? 0.35)
              .clamp(0.05, 1.0)
              .toDouble(),
      customBackgroundAlignment: _customBackgroundAlignment(
        json['customBackgroundAlignment']?.toString(),
      ),
      customBackgroundScope: _customBackgroundScope(
        json['customBackgroundScope']?.toString(),
      ),
      floatingNavigationBar: json['floatingNavigationBar'] != false,
      tabAnimation: _tabAnimation(json['tabAnimation']?.toString()),
      liquidGlassMode: _liquidGlassMode(json['liquidGlassMode']?.toString()),
      language: json['language']?.toString() ?? 'zh-CN',
      aiEndpoint: aiEndpoint,
      aiModel:
          aiModels.contains(selectedAiModel) ? selectedAiModel : aiModels.first,
      aiModels: aiModels,
      aiReasoningEffort: _aiReasoningEffort(
        json['aiReasoningEffort']?.toString(),
      ),
      aiIncludeTerminalContext: json['aiIncludeTerminalContext'] == true,
      aiApprovalMode: const {'suggest', 'confirm', 'readonly', 'auto'}
              .contains(json['aiApprovalMode'])
          ? json['aiApprovalMode'] as String
          : 'readonly',
      aiBackgroundAlerts: json['aiBackgroundAlerts'] != false,
      aiBackgroundLocation: json['aiBackgroundLocation'] == true,
      autoSyncEnabled: json['autoSyncEnabled'] == true,
      autoCheckUpdates: json['autoCheckUpdates'] != false,
      includeBetaUpdates: json['includeBetaUpdates'] == true,
      skippedUpdateVersion:
          json['skippedUpdateVersion']?.toString().trim() ?? '',
      terminalQuickKeys: order,
      terminalCustomKeys: customKeys,
      terminalHighlightEnabled: json['terminalHighlightEnabled'] == true,
      terminalHighlightRules: json.containsKey('terminalHighlightRules')
          ? List<TerminalHighlightRule>.unmodifiable(
              (json['terminalHighlightRules'] as List? ?? const [])
                  .whereType<Map>()
                  .map(
                    (value) => TerminalHighlightRule.fromJson(
                      Map<String, dynamic>.from(value),
                    ),
                  )
                  .where(
                      (rule) => rule.id.isNotEmpty && rule.pattern.isNotEmpty),
            )
          : defaultTerminalHighlightRules,
      hostProbeEnabled: json['hostProbeEnabled'] == true,
      hostProbeTimeoutMs:
          ((json['hostProbeTimeoutMs'] as num?)?.toInt() ?? 2500)
              .clamp(500, 10000),
      sftpPackedDownload: json['sftpPackedDownload'] != false,
    );
  }

  final String themeMode;
  final String uiThemeId;
  final String serverViewMode;

  /// Host list order: 'name', 'recent' (last connected first) or 'manual'.
  final String hostSortMode;

  /// Host ids in the user's manual order (used when [hostSortMode] is
  /// 'manual'; hosts missing from it follow, sorted by name).
  final List<String> hostOrder;
  final double terminalFontSize;
  final bool terminalSecureKeyboard;

  /// Whether tapping the terminal opens the soft keyboard. When off, only the
  /// toolbar keyboard button does (upstream #36).
  final bool terminalTapToKeyboard;

  /// Keep the typed word in the keyboard's text field so input methods show
  /// stable suggestions instead of flickering. Turning it off restores the
  /// upstream xterm behaviour (reset after every key).
  final bool terminalImeSuggestions;

  /// Preferred split layout when tapping the terminal split action button:
  /// 'topBottom' or 'leftRight'.
  final String terminalSplitDirection;

  /// Whether terminal command autocomplete is enabled.
  final bool terminalAutocompleteEnabled;

  /// Show inline gray ghost text suggestions after the cursor.
  final bool terminalAutocompleteGhostText;

  /// Show floating popup menu of completion suggestions.
  final bool terminalAutocompletePopupMenu;

  /// Scope for history-backed autocomplete suggestions: 'host' or 'global'.
  final String terminalAutocompleteHistoryScope;

  /// Whether matching snippets are included in autocomplete suggestions.
  final bool terminalAutocompleteShowSnippets;

  /// Tapping a host connects right away; long press opens its details
  /// (Termius style). When false, tapping opens the details.
  final bool hostTapConnects;

  /// iOS: show connected servers in the Dynamic Island / Lock Screen.
  final bool liveActivityEnabled;

  /// iOS: include the last command typed at a shell prompt in that activity.
  final bool liveActivityShowCommand;
  final bool sftpSyntaxHighlight;
  final bool customBackgroundEnabled;
  final String customBackgroundPath;
  final double customBackgroundOpacity;
  final String customBackgroundAlignment;
  final String customBackgroundScope;

  /// Floating liquid-glass capsule dock (`true`) or opaque docked bar (`false`).
  final bool floatingNavigationBar;

  /// Home tab switch transition: 'fade' or 'slide'.
  final String tabAnimation;

  /// Liquid glass shader quality on the floating bar: 'none', 'standard' or 'ultra'.
  final String liquidGlassMode;
  final String language;
  final String aiEndpoint;
  final String aiModel;
  final List<String> aiModels;
  final String aiReasoningEffort;
  final bool aiIncludeTerminalContext;

  /// Catty Agent permission: 'suggest' (only suggests commands), 'confirm'
  /// (asks before every command), 'readonly' (runs read-only commands on its
  /// own, asks for changes) or 'auto' (asks only for dangerous commands).
  final String aiApprovalMode;

  /// Alert in the Dynamic Island (or a notification) when Catty finishes or
  /// waits for approval while the app is in the background.
  final bool aiBackgroundAlerts;

  /// While Catty works, keep the app running with low-accuracy background
  /// location instead of silent audio, so the Dynamic Island updates (iOS
  /// drops Live Activity updates from background-audio apps).
  final bool aiBackgroundLocation;
  final bool autoSyncEnabled;

  /// Automatically check GitHub Releases for app updates on launch (local only).
  final bool autoCheckUpdates;

  /// Include pre-release (Beta) builds when checking for updates (local only).
  final bool includeBetaUpdates;

  /// Latest release version explicitly skipped by the user (local only).
  final String skippedUpdateVersion;
  final List<String> terminalQuickKeys;
  final List<TerminalCustomKey> terminalCustomKeys;
  final bool terminalHighlightEnabled;
  final List<TerminalHighlightRule> terminalHighlightRules;
  final bool hostProbeEnabled;
  final int hostProbeTimeoutMs;
  final bool sftpPackedDownload;

  AppSettings copyWith({
    String? themeMode,
    String? uiThemeId,
    String? serverViewMode,
    String? hostSortMode,
    List<String>? hostOrder,
    double? terminalFontSize,
    bool? terminalSecureKeyboard,
    bool? terminalTapToKeyboard,
    bool? terminalImeSuggestions,
    String? terminalSplitDirection,
    bool? terminalAutocompleteEnabled,
    bool? terminalAutocompleteGhostText,
    bool? terminalAutocompletePopupMenu,
    String? terminalAutocompleteHistoryScope,
    bool? terminalAutocompleteShowSnippets,
    bool? hostTapConnects,
    bool? liveActivityEnabled,
    bool? liveActivityShowCommand,
    bool? sftpSyntaxHighlight,
    bool? customBackgroundEnabled,
    String? customBackgroundPath,
    double? customBackgroundOpacity,
    String? customBackgroundAlignment,
    String? customBackgroundScope,
    bool? floatingNavigationBar,
    String? tabAnimation,
    String? liquidGlassMode,
    String? language,
    String? aiEndpoint,
    String? aiModel,
    List<String>? aiModels,
    String? aiReasoningEffort,
    bool? aiIncludeTerminalContext,
    String? aiApprovalMode,
    bool? aiBackgroundAlerts,
    bool? aiBackgroundLocation,
    bool? autoSyncEnabled,
    bool? autoCheckUpdates,
    bool? includeBetaUpdates,
    String? skippedUpdateVersion,
    List<String>? terminalQuickKeys,
    List<TerminalCustomKey>? terminalCustomKeys,
    bool? terminalHighlightEnabled,
    List<TerminalHighlightRule>? terminalHighlightRules,
    bool? hostProbeEnabled,
    int? hostProbeTimeoutMs,
    bool? sftpPackedDownload,
  }) =>
      AppSettings(
        themeMode: themeMode ?? this.themeMode,
        uiThemeId: uiThemeId ?? this.uiThemeId,
        serverViewMode: serverViewMode ?? this.serverViewMode,
        hostSortMode: hostSortMode ?? this.hostSortMode,
        hostOrder: hostOrder ?? this.hostOrder,
        terminalFontSize: terminalFontSize ?? this.terminalFontSize,
        terminalSecureKeyboard:
            terminalSecureKeyboard ?? this.terminalSecureKeyboard,
        terminalTapToKeyboard:
            terminalTapToKeyboard ?? this.terminalTapToKeyboard,
        terminalImeSuggestions:
            terminalImeSuggestions ?? this.terminalImeSuggestions,
        terminalSplitDirection:
            terminalSplitDirection ?? this.terminalSplitDirection,
        terminalAutocompleteEnabled:
            terminalAutocompleteEnabled ?? this.terminalAutocompleteEnabled,
        terminalAutocompleteGhostText:
            terminalAutocompleteGhostText ?? this.terminalAutocompleteGhostText,
        terminalAutocompletePopupMenu:
            terminalAutocompletePopupMenu ?? this.terminalAutocompletePopupMenu,
        terminalAutocompleteHistoryScope: terminalAutocompleteHistoryScope ??
            this.terminalAutocompleteHistoryScope,
        terminalAutocompleteShowSnippets: terminalAutocompleteShowSnippets ??
            this.terminalAutocompleteShowSnippets,
        hostTapConnects: hostTapConnects ?? this.hostTapConnects,
        liveActivityEnabled: liveActivityEnabled ?? this.liveActivityEnabled,
        liveActivityShowCommand:
            liveActivityShowCommand ?? this.liveActivityShowCommand,
        sftpSyntaxHighlight: sftpSyntaxHighlight ?? this.sftpSyntaxHighlight,
        customBackgroundEnabled:
            customBackgroundEnabled ?? this.customBackgroundEnabled,
        customBackgroundPath: customBackgroundPath ?? this.customBackgroundPath,
        customBackgroundOpacity:
            customBackgroundOpacity ?? this.customBackgroundOpacity,
        customBackgroundAlignment:
            customBackgroundAlignment ?? this.customBackgroundAlignment,
        customBackgroundScope:
            customBackgroundScope ?? this.customBackgroundScope,
        floatingNavigationBar:
            floatingNavigationBar ?? this.floatingNavigationBar,
        tabAnimation: tabAnimation ?? this.tabAnimation,
        liquidGlassMode: liquidGlassMode ?? this.liquidGlassMode,
        language: language ?? this.language,
        aiEndpoint: aiEndpoint ?? this.aiEndpoint,
        aiModel: aiModel ?? this.aiModel,
        aiModels: aiModels ?? this.aiModels,
        aiReasoningEffort: aiReasoningEffort ?? this.aiReasoningEffort,
        aiIncludeTerminalContext:
            aiIncludeTerminalContext ?? this.aiIncludeTerminalContext,
        aiApprovalMode: aiApprovalMode ?? this.aiApprovalMode,
        aiBackgroundAlerts: aiBackgroundAlerts ?? this.aiBackgroundAlerts,
        aiBackgroundLocation: aiBackgroundLocation ?? this.aiBackgroundLocation,
        autoSyncEnabled: autoSyncEnabled ?? this.autoSyncEnabled,
        autoCheckUpdates: autoCheckUpdates ?? this.autoCheckUpdates,
        includeBetaUpdates: includeBetaUpdates ?? this.includeBetaUpdates,
        skippedUpdateVersion: skippedUpdateVersion ?? this.skippedUpdateVersion,
        terminalQuickKeys: terminalQuickKeys ?? this.terminalQuickKeys,
        terminalCustomKeys: terminalCustomKeys ?? this.terminalCustomKeys,
        terminalHighlightEnabled:
            terminalHighlightEnabled ?? this.terminalHighlightEnabled,
        terminalHighlightRules:
            terminalHighlightRules ?? this.terminalHighlightRules,
        hostProbeEnabled: hostProbeEnabled ?? this.hostProbeEnabled,
        hostProbeTimeoutMs: hostProbeTimeoutMs ?? this.hostProbeTimeoutMs,
        sftpPackedDownload: sftpPackedDownload ?? this.sftpPackedDownload,
      );

  Map<String, dynamic> toJson() => {
        'themeMode': themeMode,
        'uiThemeId': uiThemeId,
        'serverViewMode': serverViewMode,
        'hostSortMode': hostSortMode,
        'hostOrder': hostOrder,
        'terminalFontSize': terminalFontSize,
        'terminalSecureKeyboard': terminalSecureKeyboard,
        'terminalTapToKeyboard': terminalTapToKeyboard,
        'terminalImeSuggestions': terminalImeSuggestions,
        'terminalSplitDirection': terminalSplitDirection,
        'terminalAutocompleteEnabled': terminalAutocompleteEnabled,
        'terminalAutocompleteGhostText': terminalAutocompleteGhostText,
        'terminalAutocompletePopupMenu': terminalAutocompletePopupMenu,
        'terminalAutocompleteHistoryScope': terminalAutocompleteHistoryScope,
        'terminalAutocompleteShowSnippets': terminalAutocompleteShowSnippets,
        'hostTapConnects': hostTapConnects,
        'liveActivityEnabled': liveActivityEnabled,
        'liveActivityShowCommand': liveActivityShowCommand,
        'sftpSyntaxHighlight': sftpSyntaxHighlight,
        'customBackgroundEnabled': customBackgroundEnabled,
        'customBackgroundPath': customBackgroundPath,
        'customBackgroundOpacity': customBackgroundOpacity,
        'customBackgroundAlignment': customBackgroundAlignment,
        'customBackgroundScope': customBackgroundScope,
        'floatingNavigationBar': floatingNavigationBar,
        'tabAnimation': tabAnimation,
        'liquidGlassMode': liquidGlassMode,
        'language': language,
        'aiEndpoint': aiEndpoint,
        'aiModel': aiModel,
        'aiModels': aiModels,
        'aiReasoningEffort': aiReasoningEffort,
        'aiIncludeTerminalContext': aiIncludeTerminalContext,
        'aiApprovalMode': aiApprovalMode,
        'aiBackgroundAlerts': aiBackgroundAlerts,
        'aiBackgroundLocation': aiBackgroundLocation,
        'autoSyncEnabled': autoSyncEnabled,
        'autoCheckUpdates': autoCheckUpdates,
        'includeBetaUpdates': includeBetaUpdates,
        'skippedUpdateVersion': skippedUpdateVersion,
        'terminalQuickKeys': terminalQuickKeys,
        'terminalCustomKeys':
            terminalCustomKeys.map((key) => key.toJson()).toList(),
        'terminalHighlightEnabled': terminalHighlightEnabled,
        'terminalHighlightRules':
            terminalHighlightRules.map((rule) => rule.toJson()).toList(),
        'hostProbeEnabled': hostProbeEnabled,
        'hostProbeTimeoutMs': hostProbeTimeoutMs,
        'sftpPackedDownload': sftpPackedDownload,
      };

  static String _serverViewMode(String? value) =>
      const {'grid', 'list', 'tree'}.contains(value) ? value! : 'grid';

  static String _customBackgroundAlignment(String? value) =>
      supportedCustomBackgroundAlignments.contains(value) ? value! : 'center';

  static String _customBackgroundScope(String? value) =>
      supportedCustomBackgroundScopes.contains(value) ? value! : 'global';

  static String _tabAnimation(String? value) =>
      supportedTabAnimations.contains(value) ? value! : 'fade';

  static String _liquidGlassMode(String? value) =>
      supportedLiquidGlassModes.contains(value) ? value! : 'none';

  static String _terminalSplitDirection(String? value) =>
      supportedTerminalSplitDirections.contains(value) ? value! : 'topBottom';

  static String _autocompleteHistoryScope(String? value) =>
      supportedAutocompleteHistoryScopes.contains(value) ? value! : 'host';

  static String _aiReasoningEffort(String? value) =>
      supportedAiReasoningEfforts.contains(value)
          ? value!
          : defaultAiReasoningEffort;

  static List<String> _normalizeAiModels(
    Object? value, {
    required String selectedAiModel,
    bool migrateLegacyDefault = false,
  }) {
    final models = <String>[];
    void add(String model) {
      var normalized = model.trim();
      if (migrateLegacyDefault && normalized == legacyDefaultAiModel) {
        normalized = defaultAiModel;
      }
      if (normalized.isNotEmpty && !models.contains(normalized)) {
        models.add(normalized);
      }
    }

    if (value is List) {
      for (final model in value) {
        add(model.toString());
      }
    }
    add(selectedAiModel);
    if (models.isEmpty) add(defaultAiModel);
    return List<String>.unmodifiable(models);
  }
}

/// Two rows of six: Esc, Alt, Home, ↑, End and paste above Tab, Ctrl, ←, ↓,
/// → and Shift.
const defaultTerminalQuickKeys = <String>[
  'escape',
  'alt',
  'home',
  'arrowUp',
  'end',
  'paste',
  'tab',
  'ctrl',
  'arrowLeft',
  'arrowDown',
  'arrowRight',
  'shift',
];

const previousMobileDefaultTerminalQuickKeys = <String>[
  'escape',
  'alt',
  'ctrl',
  'shift',
  'tab',
  'arrowUp',
  'arrowDown',
  'arrowLeft',
  'arrowRight',
  'home',
  'end',
  'paste',
];

const supportedTerminalQuickKeys = <String>[
  ...defaultTerminalQuickKeys,
  'ctrlC',
  'ctrlD',
  'ctrlZ',
  'pipe',
  'slash',
  'tilde',
];

const legacyDefaultTerminalQuickKeys = <String>[
  'escape',
  'tab',
  'ctrlC',
  'ctrlD',
  'ctrlZ',
  'arrowUp',
  'arrowDown',
  'arrowLeft',
  'arrowRight',
  'pipe',
  'slash',
  'tilde',
  'hideKeyboard',
];

bool _sameStrings(List<String> left, List<String> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}

class SyncConnection {
  const SyncConnection({
    required this.type,
    required this.endpoint,
    this.username,
    this.secret,
    this.resourceId,
    this.region,
    this.bucket,
    this.accessKeyId,
    this.sessionToken,
    this.prefix,
    this.forcePathStyle = true,
    this.allowInsecure = false,
  });

  factory SyncConnection.fromJson(Map<String, dynamic> json) => SyncConnection(
        type: SyncProviderType.values.firstWhere(
          (value) => value.name == json['type'],
          orElse: () => SyncProviderType.webdav,
        ),
        endpoint: json['endpoint']?.toString() ?? '',
        username: json['username']?.toString(),
        resourceId: json['resourceId']?.toString(),
        region: json['region']?.toString(),
        bucket: json['bucket']?.toString(),
        accessKeyId: json['accessKeyId']?.toString(),
        prefix: json['prefix']?.toString(),
        forcePathStyle: json['forcePathStyle'] as bool? ?? true,
        allowInsecure: json['allowInsecure'] as bool? ?? false,
      );

  final SyncProviderType type;
  final String endpoint;
  final String? username;
  final String? secret;
  final String? resourceId;
  final String? region;
  final String? bucket;
  final String? accessKeyId;
  final String? sessionToken;
  final String? prefix;
  final bool forcePathStyle;
  final bool allowInsecure;

  SyncConnection copyWith({
    SyncProviderType? type,
    String? endpoint,
    String? username,
    String? secret,
    String? resourceId,
    String? region,
    String? bucket,
    String? accessKeyId,
    String? sessionToken,
    String? prefix,
    bool? forcePathStyle,
    bool? allowInsecure,
  }) =>
      SyncConnection(
        type: type ?? this.type,
        endpoint: endpoint ?? this.endpoint,
        username: username ?? this.username,
        secret: secret ?? this.secret,
        resourceId: resourceId ?? this.resourceId,
        region: region ?? this.region,
        bucket: bucket ?? this.bucket,
        accessKeyId: accessKeyId ?? this.accessKeyId,
        sessionToken: sessionToken ?? this.sessionToken,
        prefix: prefix ?? this.prefix,
        forcePathStyle: forcePathStyle ?? this.forcePathStyle,
        allowInsecure: allowInsecure ?? this.allowInsecure,
      );

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'endpoint': endpoint,
        'username': username,
        'resourceId': resourceId,
        'region': region,
        'bucket': bucket,
        'accessKeyId': accessKeyId,
        'prefix': prefix,
        'forcePathStyle': forcePathStyle,
        'allowInsecure': allowInsecure,
      };
}

class SyncVersionCheckpoint {
  const SyncVersionCheckpoint({
    required this.target,
    required this.version,
    required this.vaultFingerprint,
    this.encryptedBase,
  });

  factory SyncVersionCheckpoint.fromJson(Map<String, dynamic> json) =>
      SyncVersionCheckpoint(
        target: json['target']?.toString() ?? '',
        version: (json['version'] as num?)?.toInt() ?? 0,
        vaultFingerprint: json['vaultFingerprint']?.toString() ?? '',
        encryptedBase: json['encryptedBase'] is Map
            ? Map<String, dynamic>.from(json['encryptedBase'] as Map)
            : null,
      );

  final String target;
  final int version;
  final String vaultFingerprint;
  final Map<String, dynamic>? encryptedBase;

  Map<String, dynamic> toJson() => {
        'target': target,
        'version': version,
        'vaultFingerprint': vaultFingerprint,
        if (encryptedBase != null) 'encryptedBase': encryptedBase,
      };
}
