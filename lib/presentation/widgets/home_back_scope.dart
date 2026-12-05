import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/home_navigation.dart';
import '../../infrastructure/ssh/connection_platform_service.dart';
import '../../infrastructure/ssh/terminal_picture_in_picture_service.dart';
import '../screens/terminal_screen.dart';

/// Navigators nested in the tab pages, by tab index. The system only asks the
/// root Navigator, so [HomeBackScope] closes the pages of these first.
///
/// These are keys of live widgets rather than app state, so this is not a
/// provider; Riverpod does not allow providers to change in initState and
/// dispose anyway.
final nestedNavigators = <int, GlobalKey<NavigatorState>>{};

/// Handles the system Back button while the home shell is the top route.
///
/// Pages and dialogs pushed above it pop as usual. Here, Back closes the page
/// the current tab shows in its own Navigator, leaves terminal fullscreen or
/// picture-in-picture, returns to the previous tab, and only leaves the app
/// from the Vault tab: with open sessions the app moves behind other apps so
/// its SSH connections stay alive, otherwise it exits.
class HomeBackScope extends ConsumerWidget {
  const HomeBackScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final index = ref.watch(homeTabProvider);
    ref.listen(homeTabProvider, (previous, next) {
      ref.read(tabHistoryProvider.notifier).record(previous, next);
    });
    NavigatorState? nestedNavigator() => nestedNavigators[index]?.currentState;
    final fullscreen = ref.watch(terminalFullscreenProvider);
    final pictureInPicture = ref.watch(terminalPictureInPictureProvider);
    final hasOpenSessions = ref.watch(hasOpenSessionsProvider);
    // Evaluated again when Back is pressed: a tab opens and closes its own
    // pages without this widget being rebuilt.
    HomeBackAction actionNow() => homeBackAction(
          tabIndex: index,
          nestedPageOpen: nestedNavigator()?.canPop() ?? false,
          hideNavigation: shouldHideHomeNavigation(
            index,
            fullscreen || pictureInPicture,
          ),
          hasOpenSessions: hasOpenSessions,
        );
    final action = actionNow();
    return PopScope(
      canPop: action == HomeBackAction.exit,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        switch (actionNow()) {
          case HomeBackAction.exit:
            break;
          case HomeBackAction.nestedPage:
            nestedNavigator()!.pop();
          case HomeBackAction.immersive:
            if (pictureInPicture) {
              ref.read(terminalPictureInPictureProvider.notifier).state = false;
              unawaited(TerminalPictureInPictureService.stop());
            } else {
              ref.read(terminalFullscreenProvider.notifier).state = false;
            }
          case HomeBackAction.previousTab:
            ref.read(homeTabProvider.notifier).state =
                ref.read(tabHistoryProvider.notifier).pop(index);
          case HomeBackAction.background:
            unawaited(ConnectionPlatformService.moveToBackground());
        }
      },
      child: child,
    );
  }
}
