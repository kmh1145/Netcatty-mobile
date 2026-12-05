import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'session_controller.dart';

/// The Vault tab. It is the root of the tab history: choosing it clears the
/// history, and Back from it leaves the app.
const homeTabIndex = 0;

/// The Terminal tab, the only one that can go fullscreen.
const terminalTabIndex = 1;

/// The Settings tab, whose sections open in a nested Navigator.
const settingsTabIndex = 4;

final homeTabProvider = StateProvider<int>((ref) => homeTabIndex);

/// Tabs the user navigated away from, oldest first; see [TabHistory].
final tabHistoryProvider = StateNotifierProvider<TabHistory, List<int>>(
  (ref) => TabHistory(),
);

/// Whether any terminal session tab is open. The sessions live in the Flutter
/// engine, which is destroyed together with the Activity, so Back must not
/// finish the Activity while one is open.
final hasOpenSessionsProvider = Provider<bool>(
  (ref) => ref.watch(
    sessionControllerProvider.select((state) => state.sessions.isNotEmpty),
  ),
);

final sftpNavigationRequestProvider =
    StateProvider<SftpNavigationRequest?>((ref) => null);

class SftpNavigationRequest {
  const SftpNavigationRequest({
    required this.sessionId,
    required this.filePath,
  });

  final String sessionId;
  final String filePath;
}

/// Remembers the tabs the user left, so the system Back button can return to
/// them instead of leaving the app from any of its main tabs.
class TabHistory extends StateNotifier<List<int>> {
  TabHistory() : super(const []);

  static const _maxLength = 12;

  /// The tab [pop] is about to leave. The change that causes must not be
  /// recorded as navigation.
  int? _poppingFrom;

  /// Records a tab change. Going to the home tab starts a new history.
  void record(int? previous, int next) {
    final popping = previous != null && previous == _poppingFrom;
    _poppingFrom = null;
    if (popping || previous == null || previous == next) return;
    if (next == homeTabIndex) {
      state = const [];
      return;
    }
    final history = [...state, previous];
    state = List.unmodifiable(
      history.length > _maxLength
          ? history.sublist(history.length - _maxLength)
          : history,
    );
  }

  /// Removes and returns the tab to return to from [current]: the last tab
  /// the user left, or the home tab when there is none.
  int pop(int current) {
    final history = [...state];
    final target = history.isEmpty ? homeTabIndex : history.removeLast();
    state = List.unmodifiable(history);
    _poppingFrom = current;
    return target;
  }
}

/// Whether the bottom navigation is hidden: only for a fullscreen terminal.
bool shouldHideHomeNavigation(int tabIndex, bool terminalFullscreen) =>
    tabIndex == terminalTabIndex && terminalFullscreen;

/// What the system Back button does while the home shell is the top route.
enum HomeBackAction {
  /// Close a page the tab shows in its own Navigator, such as a Settings
  /// section.
  nestedPage,

  /// Leave terminal fullscreen or picture-in-picture.
  immersive,

  /// Show the previous tab.
  previousTab,

  /// Move the app behind other apps; its SSH sessions stay open.
  background,

  /// Let the system pop the root route, which finishes the Activity.
  exit,
}

HomeBackAction homeBackAction({
  required int tabIndex,
  required bool nestedPageOpen,
  required bool hideNavigation,
  required bool hasOpenSessions,
}) {
  if (nestedPageOpen) return HomeBackAction.nestedPage;
  if (hideNavigation) return HomeBackAction.immersive;
  if (tabIndex != homeTabIndex) return HomeBackAction.previousTab;
  return hasOpenSessions ? HomeBackAction.background : HomeBackAction.exit;
}
