// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongge_box/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Settings sheet toggles pause-on-background preference', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const HonggeBoxApp());
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('红歌匣子'), findsOneWidget);

    // 点击顶部设置齿轮按钮打开设置弹窗
    await tester.tap(find.byTooltip('设置'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('设置'), findsOneWidget);
    expect(find.text('回到后台运行时暂停音乐播放'), findsOneWidget);

    final switchFinder = find.byType(Switch);
    expect(tester.widget<Switch>(switchFinder).value, isFalse);

    // 点击设置卡片开启开关并验证持久化
    await tester.tap(find.text('回到后台运行时暂停音乐播放'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(tester.widget<Switch>(switchFinder).value, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('pause_on_background_v1'), isTrue);

    // 模拟应用退到后台与回到前台生命周期切换
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  });

  testWidgets('Loads saved pause-on-background preference on startup', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues({'pause_on_background_v1': true});

    await tester.pumpWidget(const HonggeBoxApp());
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.byTooltip('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final switchFinder = find.byType(Switch);
    expect(tester.widget<Switch>(switchFinder).value, isTrue);
  });
}
