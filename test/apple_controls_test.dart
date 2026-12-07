import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:netcatty_mobile/presentation/theme.dart';
import 'package:netcatty_mobile/presentation/widgets/apple_controls.dart';
import 'package:netcatty_mobile/presentation/widgets/context_menu.dart';
import 'package:netcatty_mobile/presentation/widgets/glass.dart';
import 'package:netcatty_mobile/presentation/widgets/prism_bridge.dart';

void main() {
  Widget harness({
    required Brightness brightness,
    required String liquidGlassMode,
    bool disableAnimations = false,
    required Widget child,
  }) {
    final theme = NetcattyTheme.build(brightness, NetcattyTheme.defaultId);
    return MaterialApp(
      theme: theme,
      localizationsDelegates: [
        NetcattyUiLocalizations.delegate,
      ],
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: disableAnimations,
        ),
        child: PrismAppScope(
          liquidGlassMode: liquidGlassMode,
          child: inner ?? const SizedBox.shrink(),
        ),
      ),
      home: Scaffold(body: SafeArea(child: Center(child: child))),
    );
  }

  for (final brightness in Brightness.values) {
    for (final glassMode in const ['none', 'standard', 'ultra']) {
      testWidgets(
          'Apple interactive controls render & respond (${brightness.name}, glass=$glassMode)',
          (tester) async {
        NetcattyLocalizations.use('zh-CN');
        var pressedIcon = false;
        String? selectedMenu;
        var dropdownValue = 'alpha';
        var switched = false;
        var segment = 'first';
        bool? dialogResult;
        String? sheetResult;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) => harness(
              brightness: brightness,
              liquidGlassMode: glassMode,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlassIconButton(
                      key: const ValueKey('test-glass-icon'),
                      tooltip: '添加',
                      onPressed: () => setState(() => pressedIcon = true),
                      icon: const Icon(Icons.add),
                    ),
                    ApplePopupMenuButton<String>(
                      key: const ValueKey('test-apple-popup'),
                      tooltip: '菜单',
                      onSelected: (value) =>
                          setState(() => selectedMenu = value),
                      itemBuilder: (_) => const [
                        AppleMenuEntry(
                          key: ValueKey('menu-opt-1'),
                          value: 'one',
                          label: '选项一',
                          icon: Icons.edit_outlined,
                          checked: true,
                        ),
                        AppleMenuEntry(
                          key: ValueKey('menu-opt-2'),
                          value: 'two',
                          label: '删除项',
                          icon: Icons.delete_outline,
                          destructive: true,
                          startsSection: true,
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: AppleDropdownField<String>(
                        key: const ValueKey('test-apple-dropdown'),
                        labelText: '选择器',
                        value: dropdownValue,
                        items: const [
                          AppleMenuEntry(value: 'alpha', label: 'Alpha'),
                          AppleMenuEntry(value: 'beta', label: 'Beta'),
                        ],
                        onChanged: (next) {
                          if (next != null) {
                            setState(() => dropdownValue = next);
                          }
                        },
                      ),
                    ),
                    AppleSwitchListTile(
                      key: const ValueKey('test-apple-switch'),
                      title: const Text('开关项'),
                      value: switched,
                      onChanged: (next) => setState(() => switched = next),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: AppleSegmentedControl<String>(
                        key: const ValueKey('test-apple-segment'),
                        segments: const [
                          ('first', '第一项'),
                          ('second', '第二项'),
                        ],
                        value: segment,
                        onChanged: (next) => setState(() => segment = next),
                      ),
                    ),
                    Builder(
                      builder: (buttonContext) => FilledButton(
                        key: const ValueKey('test-open-dialog'),
                        onPressed: () async {
                          dialogResult = await showAppleDialog<bool>(
                            context: buttonContext,
                            builder: (dialogContext) => AppleAlertDialog(
                              title: const Text('确认操作？'),
                              destructive: true,
                              content: const Text('说明文本'),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(dialogContext, false),
                                  child: const Text('取消'),
                                ),
                                FilledButton(
                                  onPressed: () =>
                                      Navigator.pop(dialogContext, true),
                                  child: const Text('确认'),
                                ),
                              ],
                            ),
                          );
                        },
                        child: const Text('打开弹窗'),
                      ),
                    ),
                    Builder(
                      builder: (buttonContext) => OutlinedButton(
                        key: const ValueKey('test-open-sheet'),
                        onPressed: () async {
                          sheetResult = await showAppleBottomSheet<String>(
                            context: buttonContext,
                            builder: (sheetContext) => Padding(
                              padding: const EdgeInsets.all(24),
                              child: FilledButton(
                                key: const ValueKey('test-sheet-confirm'),
                                onPressed: () =>
                                    Navigator.pop(sheetContext, 'ok'),
                                child: const Text('完成'),
                              ),
                            ),
                          );
                        },
                        child: const Text('打开面板'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('test-glass-icon')));
        await tester.pumpAndSettle();
        expect(pressedIcon, isTrue);

        await tester.tap(find.byKey(const ValueKey('test-apple-popup')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('menu-opt-2')));
        await tester.pumpAndSettle();
        expect(selectedMenu, 'two');

        await tester.tap(find.byKey(const ValueKey('test-apple-dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Beta').last);
        await tester.pumpAndSettle();
        expect(dropdownValue, 'beta');

        await tester.tap(find.byKey(const ValueKey('test-apple-switch')));
        await tester.pumpAndSettle();
        expect(switched, isTrue);

        await tester.tap(find.text('第二项'));
        await tester.pumpAndSettle();
        expect(segment, 'second');

        await tester.tap(find.byKey(const ValueKey('test-open-dialog')));
        await tester.pumpAndSettle();
        expect(find.byType(AppleAlertDialog), findsOneWidget);
        await tester.tap(find.text('确认'));
        await tester.pumpAndSettle();
        expect(dialogResult, isTrue);

        await tester.tap(find.byKey(const ValueKey('test-open-sheet')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('test-sheet-confirm')));
        await tester.pumpAndSettle();
        expect(sheetResult, 'ok');

        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
      'showContextMenu and reduced-motion animations settle cleanly without exceptions',
      (tester) async {
    String? picked;
    await tester.pumpWidget(
      harness(
        brightness: Brightness.dark,
        liquidGlassMode: 'standard',
        disableAnimations: true,
        child: Builder(
          builder: (context) => GestureDetector(
            key: const ValueKey('ctx-anchor'),
            onTap: () async {
              picked = await showContextMenu<String>(
                context: context,
                anchor: globalRectOf(context),
                preview: const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('Preview'),
                  ),
                ),
                actions: const [
                  ContextMenuAction(
                    value: 'connect',
                    label: '连接',
                    icon: Icons.terminal,
                  ),
                  ContextMenuAction(
                    value: 'delete',
                    label: '删除',
                    icon: Icons.delete_outline,
                    destructive: true,
                  ),
                ],
              );
            },
            child: const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('Host Card'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('ctx-anchor')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('context-menu-delete')));
    await tester.pumpAndSettle();
    expect(picked, 'delete');
    expect(tester.takeException(), isNull);
  });
}
