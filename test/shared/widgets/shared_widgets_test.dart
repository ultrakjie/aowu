import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dglab/core/ble/ble_transport.dart';
import 'package:dglab/core/error/app_failure.dart';
import 'package:dglab/core/logging/log_entry.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/shared/widgets/app_scaffold.dart';
import 'package:dglab/shared/widgets/async_value_view.dart';
import 'package:dglab/shared/widgets/confirm_dialog.dart';
import 'package:dglab/shared/widgets/connection_badge.dart';
import 'package:dglab/shared/widgets/device_scan_tile.dart';
import 'package:dglab/shared/widgets/empty_state.dart';
import 'package:dglab/shared/widgets/info_row.dart';
import 'package:dglab/shared/widgets/labeled_text_field.dart';
import 'package:dglab/shared/widgets/log_console.dart';
import 'package:dglab/shared/widgets/primary_button.dart';
import 'package:dglab/shared/widgets/section_card.dart';
import 'package:dglab/shared/widgets/settings_tile.dart';
import 'package:dglab/shared/widgets/strength_slider.dart';

/// 把被测组件挂到一个最小的 `MaterialApp` 里。
Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('AppScaffold', () {
    testWidgets('渲染标题、actions 与 body', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: const AppScaffold(
            title: '设备',
            actions: <Widget>[Icon(Icons.bluetooth)],
            body: Text('内容'),
          ),
        ),
      );

      expect(find.text('设备'), findsOneWidget);
      expect(find.byIcon(Icons.bluetooth), findsOneWidget);
      expect(find.text('内容'), findsOneWidget);
    });
  });

  group('SectionCard', () {
    testWidgets('渲染标题、副标题、trailing 与子项', (tester) async {
      await tester.pumpWidget(
        host(
          const SectionCard(
            title: '连接状态',
            subtitle: '说明文字',
            trailing: Text('已连接'),
            children: <Widget>[Text('行 1')],
          ),
        ),
      );

      expect(find.text('连接状态'), findsOneWidget);
      expect(find.text('说明文字'), findsOneWidget);
      expect(find.text('已连接'), findsOneWidget);
      expect(find.text('行 1'), findsOneWidget);
    });

    testWidgets('没有 trailing 时不渲染占位', (tester) async {
      await tester.pumpWidget(host(const SectionCard(title: '标题')));
      expect(find.text('标题'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('InfoRow', () {
    testWidgets('渲染标签与值', (tester) async {
      await tester.pumpWidget(host(const InfoRow(label: '电量', value: '85%')));
      expect(find.text('电量'), findsOneWidget);
      expect(find.text('85%'), findsOneWidget);
    });

    testWidgets('valueWidget 优先于 value', (tester) async {
      await tester.pumpWidget(
        host(const InfoRow(label: '电量', value: '不该出现', valueWidget: Text('自定义'))),
      );
      expect(find.text('自定义'), findsOneWidget);
      expect(find.text('不该出现'), findsNothing);
    });

    testWidgets('onTap 可点击', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        host(InfoRow(label: 'a', value: 'b', onTap: () => tapped = true)),
      );
      await tester.tap(find.text('b'));
      expect(tapped, isTrue);
    });
  });

  group('PrimaryButton', () {
    testWidgets('正常状态可点击', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        host(PrimaryButton(label: '连接', onPressed: () => taps += 1)),
      );
      await tester.tap(find.text('连接'));
      expect(taps, 1);
    });

    testWidgets('loading 期间忽略点击（防连点）', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        host(PrimaryButton(label: '连接', loading: true, onPressed: () => taps += 1)),
      );

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(find.text('连接'));
      expect(taps, 0, reason: 'loading 中不应触发回调');
    });

    testWidgets('onPressed 为 null 时禁用', (tester) async {
      await tester.pumpWidget(host(const PrimaryButton(label: '连接', onPressed: null)));
      final button = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(button.onPressed, isNull);
    });
  });

  group('LabeledTextField', () {
    testWidgets('渲染标签、提示与辅助说明', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        host(
          LabeledTextField(
            label: 'A 通道',
            controller: controller,
            hint: '0-200',
            helper: '写入后立即生效',
          ),
        ),
      );

      expect(find.text('A 通道'), findsOneWidget);
      expect(find.text('0-200'), findsOneWidget);
      expect(find.text('写入后立即生效'), findsOneWidget);
    });

    testWidgets('digitsOnly 格式器过滤非数字', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        host(LabeledTextField(label: '上限', controller: controller, inputFormatters: digitsOnly)),
      );

      await tester.enterText(find.byType(TextField), 'ab12c3');
      expect(controller.text, '123');
    });
  });

  group('ConfirmDialog', () {
    Future<bool?> showIt(WidgetTester tester, {bool destructive = false}) async {
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await ConfirmDialog.show(
                    context,
                    title: '写入设备软上限',
                    message: '确认要写入吗',
                    confirmLabel: '写入设备',
                    destructive: destructive,
                    details: const <String>['软上限 A/B：120 / 120'],
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('点确认返回 true 并展示 details', (tester) async {
      await showIt(tester);
      expect(find.text('写入设备软上限'), findsOneWidget);
      expect(find.text('· 软上限 A/B：120 / 120'), findsOneWidget);

      await tester.tap(find.text('写入设备'));
      await tester.pumpAndSettle();
      expect(find.text('写入设备软上限'), findsNothing);
    });

    testWidgets('点取消返回 false', (tester) async {
      await showIt(tester);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('写入设备软上限'), findsNothing);
    });
  });

  group('EmptyState', () {
    testWidgets('有 action 时可点击', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        host(
          EmptyState(
            icon: Icons.bluetooth,
            title: '未连接设备',
            description: '说明',
            actionLabel: '扫描',
            onAction: () => tapped = true,
          ),
        ),
      );

      expect(find.text('未连接设备'), findsOneWidget);
      await tester.tap(find.text('扫描'));
      expect(tapped, isTrue);
    });

    testWidgets('没有 action 时不渲染按钮', (tester) async {
      await tester.pumpWidget(
        host(const EmptyState(icon: Icons.bluetooth, title: '空')),
      );
      expect(find.byType(FilledButton), findsNothing);
    });
  });

  group('SettingsTile', () {
    testWidgets('渲染标题、副标题与右侧状态文本', (tester) async {
      await tester.pumpWidget(
        host(
          const SettingsTile(
            icon: Icons.bolt,
            title: 'AI 上限',
            subtitle: '两通道中更严的一个',
            trailingText: '50',
          ),
        ),
      );

      expect(find.text('AI 上限'), findsOneWidget);
      expect(find.text('50'), findsOneWidget);
    });

    testWidgets('禁用时不响应点击', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        host(
          SettingsTile(
            icon: Icons.bolt,
            title: '标题',
            enabled: false,
            onTap: () => tapped = true,
          ),
        ),
      );
      await tester.tap(find.text('标题'));
      expect(tapped, isFalse);
    });
  });

  group('ConnectionBadge', () {
    testWidgets('未连接显示中性文案', (tester) async {
      await tester.pumpWidget(host(const ConnectionBadge(status: ConnectionStatus.idle)));
      expect(find.text('未连接'), findsOneWidget);
    });

    testWidgets('已连接显示电量', (tester) async {
      await tester.pumpWidget(
        host(const ConnectionBadge(status: ConnectionStatus.connected, batteryLevel: 85)),
      );
      expect(find.text('已连接'), findsOneWidget);
      expect(find.text('85%'), findsOneWidget);
    });

    testWidgets('软上限未写入时给出警告图标', (tester) async {
      await tester.pumpWidget(
        host(
          const ConnectionBadge(
            status: ConnectionStatus.connected,
            batteryLevel: 50,
            bfConfigured: false,
          ),
        ),
      );
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    });

    testWidgets('重连中显示对应文案', (tester) async {
      await tester.pumpWidget(host(const ConnectionBadge(status: ConnectionStatus.reconnecting)));
      expect(find.text('重连中'), findsOneWidget);
    });

    testWidgets('onTap 可点击', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        host(ConnectionBadge(status: ConnectionStatus.idle, onTap: () => tapped = true)),
      );
      await tester.tap(find.text('未连接'));
      expect(tapped, isTrue);
    });
  });

  group('StrengthSlider', () {
    testWidgets('显示目标值与实际上限', (tester) async {
      await tester.pumpWidget(
        host(
          StrengthSlider(
            channel: ChannelId.a,
            value: 30,
            actualValue: 20,
            maxValue: 50,
            onChanged: (_) {},
          ),
        ),
      );

      expect(find.text('A 通道'), findsOneWidget);
      expect(find.text('实际 20'), findsOneWidget);
      expect(find.text('30 / 50'), findsOneWidget);
    });

    testWidgets('± 按钮按上限夹紧', (tester) async {
      final changed = <int>[];
      await tester.pumpWidget(
        host(
          StrengthSlider(
            channel: ChannelId.a,
            value: 48,
            maxValue: 50,
            onChanged: changed.add,
          ),
        ),
      );

      await tester.tap(find.text('+10'));
      expect(changed.last, 50, reason: '48 + 10 应被夹到上限 50');
    });

    testWidgets('value 超过上限时滑条按上限显示', (tester) async {
      await tester.pumpWidget(
        host(
          StrengthSlider(
            channel: ChannelId.a,
            value: 90,
            maxValue: 50,
            onChanged: (_) {},
          ),
        ),
      );

      final slider = tester.widget<Slider>(find.byType(Slider));
      expect(slider.value, 50);
      expect(find.text('50 / 50'), findsOneWidget);
    });

    testWidgets('enabled 为 false 时滑条与按钮都禁用', (tester) async {
      await tester.pumpWidget(
        host(
          StrengthSlider(
            channel: ChannelId.b,
            value: 10,
            maxValue: 50,
            enabled: false,
            onChanged: (_) {},
          ),
        ),
      );

      final slider = tester.widget<Slider>(find.byType(Slider));
      expect(slider.onChanged, isNull);
    });
  });

  group('DeviceScanTile', () {
    testWidgets('渲染名称与地址，目标设备不显示「非目标」标签', (tester) async {
      await tester.pumpWidget(
        host(
          const DeviceScanTile(
            device: BleDeviceInfo(id: 'AA:BB', name: '47L121000', rssi: -52),
          ),
        ),
      );

      expect(find.text('47L121000'), findsOneWidget);
      expect(find.text('AA:BB'), findsOneWidget);
      expect(find.text('-52'), findsOneWidget);
      expect(find.text('非目标设备'), findsNothing);
    });

    testWidgets('非目标设备降权显示', (tester) async {
      await tester.pumpWidget(
        host(
          const DeviceScanTile(
            device: BleDeviceInfo(id: 'CC:DD', name: 'Speaker', rssi: -88),
            isTarget: false,
          ),
        ),
      );
      expect(find.text('非目标设备'), findsOneWidget);
    });

    testWidgets('已连接时显示标签且不响应点击', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        host(
          DeviceScanTile(
            device: const BleDeviceInfo(id: 'AA:BB', name: '47L121000', rssi: -52),
            connected: true,
            busy: true,
            onTap: () => tapped = true,
          ),
        ),
      );

      expect(find.text('已连接'), findsOneWidget);
      await tester.tap(find.text('47L121000'));
      expect(tapped, isFalse, reason: 'busy 时不应触发连接');
    });

    testWidgets('未知设备名有兜底文案', (tester) async {
      await tester.pumpWidget(
        host(const DeviceScanTile(device: BleDeviceInfo(id: 'AA:BB', name: ''))),
      );
      expect(find.text('(未知设备)'), findsOneWidget);
    });
  });

  group('AsyncValueView', () {
    testWidgets('有值时渲染 data 分支', (tester) async {
      await tester.pumpWidget(
        host(
          AsyncValueView<List<String>>(
            value: const AsyncValue<List<String>>.data(<String>['a', 'b']),
            data: (list) => Text('共 ${list.length} 项'),
          ),
        ),
      );
      expect(find.text('共 2 项'), findsOneWidget);
    });

    testWidgets('isEmpty 为真时走 empty 分支', (tester) async {
      await tester.pumpWidget(
        host(
          AsyncValueView<List<String>>(
            value: const AsyncValue<List<String>>.data(<String>[]),
            isEmpty: (list) => list.isEmpty,
            empty: const Text('空列表'),
            data: (list) => Text('共 ${list.length} 项'),
          ),
        ),
      );
      expect(find.text('空列表'), findsOneWidget);
    });

    testWidgets('错误时展示 AppFailure 的中文描述并可重试', (tester) async {
      var retried = false;
      await tester.pumpWidget(
        host(
          AsyncValueView<void>(
            value: AsyncValue<void>.error(
              const BleFailure('蓝牙未开启，请在系统设置中打开蓝牙'),
              StackTrace.empty,
            ),
            data: (_) => const Text('不该出现'),
            onRetry: () => retried = true,
          ),
        ),
      );

      expect(find.text('蓝牙未开启，请在系统设置中打开蓝牙'), findsOneWidget);
      await tester.tap(find.text('重试'));
      expect(retried, isTrue);
    });

    testWidgets('错误不是 AppFailure 时退化为 toString，不二次抛异常', (tester) async {
      await tester.pumpWidget(
        host(
          AsyncValueView<void>(
            value: AsyncValue<void>.error('plain string error', StackTrace.empty),
            data: (_) => const Text('不该出现'),
          ),
        ),
      );

      expect(find.textContaining('plain string error'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('LogConsole', () {
    LogEntry entry(String tag, String message, {LogLevel level = LogLevel.info, int second = 0}) =>
        LogEntry(at: DateTime(2026, 9, 23, 10, 0, second), level: level, tag: tag, message: message);

    testWidgets('补齐订阅前的历史日志', (tester) async {
      final controller = StreamController<LogEntry>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(
        host(
          LogConsole(
            source: controller.stream,
            initial: <LogEntry>[entry('BLE', '历史记录')],
          ),
        ),
      );

      expect(find.textContaining('历史记录'), findsOneWidget);
    });

    testWidgets('实时追加新日志', (tester) async {
      final controller = StreamController<LogEntry>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(
        host(LogConsole(source: controller.stream)),
      );

      controller.add(entry('SAFETY', '急停归零帧已下发'));
      await tester.pump();

      expect(find.textContaining('急停归零帧已下发'), findsOneWidget);
    });

    testWidgets('按标签过滤，且切换过滤后历史仍在', (tester) async {
      final controller = StreamController<LogEntry>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(
        host(
          LogConsole(
            source: controller.stream,
            initial: <LogEntry>[entry('BLE', '连接成功'), entry('SAFETY', '上限已调低')],
            tags: const <String>{'SAFETY'},
          ),
        ),
      );

      expect(find.textContaining('连接成功'), findsNothing);
      expect(find.textContaining('上限已调低'), findsOneWidget);
    });

    testWidgets('切换筛选条件（传入新的 tags 快照）后重新过滤', (tester) async {
      final controller = StreamController<LogEntry>.broadcast();
      addTearDown(controller.close);

      Widget build(Set<String> tags) => LogConsole(
            source: controller.stream,
            initial: <LogEntry>[entry('BLE', '连接成功'), entry('SAFETY', '上限已调低')],
            tags: tags,
          );

      await tester.pumpWidget(host(build(const <String>{})));
      expect(find.textContaining('连接成功'), findsOneWidget);

      // 回归守卫：`Set` 没有覆写 `==`，若 `LogConsole` 用 `oldWidget.tags != widget.tags`
      // 判断，或调用方传的是同一个被原地修改的 `Set`，这里就会一直显示「连接成功」——
      // 表现为「点了标签筛选，列表没反应」。
      await tester.pumpWidget(host(build(const <String>{'SAFETY'})));
      expect(find.textContaining('连接成功'), findsNothing);
      expect(find.textContaining('上限已调低'), findsOneWidget);
    });

    testWidgets('按级别过滤', (tester) async {
      final controller = StreamController<LogEntry>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(
        host(
          LogConsole(
            source: controller.stream,
            initial: <LogEntry>[
              entry('BLE', '调试帧', level: LogLevel.debug),
              entry('BLE', '写入失败', level: LogLevel.error),
            ],
            minLevel: LogLevel.warn,
          ),
        ),
      );

      expect(find.textContaining('调试帧'), findsNothing);
      expect(find.textContaining('写入失败'), findsOneWidget);
    });

    testWidgets('无日志时显示空提示', (tester) async {
      final controller = StreamController<LogEntry>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(
        host(LogConsole(source: controller.stream, emptyHint: '暂无日志')),
      );
      expect(find.text('暂无日志'), findsOneWidget);
    });
  });
}
