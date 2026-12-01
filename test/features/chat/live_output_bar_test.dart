import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/features/chat/presentation/widgets/live_output_bar.dart';
import 'package:dglab/features/waveform/data/builtin_waveforms.dart';
import 'package:dglab/features/waveform/domain/waveform_synthesizer.dart';
import 'package:dglab/features/waveform/providers/waveform_providers.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 对话页实时输出条（2026-11-28）。
///
/// 关心两件事：**没有输出时必须彻底收起**（否则对话页永远多一条空白），
/// 以及暂停按钮的文案要跟着状态走（否则用户不知道该点它做什么）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    container = ProviderContainer.test(
      overrides: [bleTransportProvider.overrideWithValue(FakeBleTransport())],
    );
  });

  Future<void> pumpBar(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: LiveOutputBar())),
      ),
    );
  }

  /// 先卸载组件树再释放容器：反过来会让仍在监听的 ConsumerWidget 读到已释放的 provider。
  Future<void> teardown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  }

  testWidgets('没有输出时整条收起', (tester) async {
    await pumpBar(tester);

    expect(find.text('暂停'), findsNothing);
    expect(find.text('A'), findsNothing);

    await teardown(tester);
  });

  testWidgets('播放中显示两路通道与暂停按钮，点暂停后变「继续」', (tester) async {
    container.read(wavePlaybackProvider.notifier).play(
          WaveformSynthesizer.fromBuiltin(BuiltinWaveform.values.first).pattern,
        );
    await pumpBar(tester);
    await tester.pump();

    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
    expect(find.text('暂停'), findsOneWidget);

    await tester.tap(find.text('暂停'));
    await tester.pumpAndSettle();

    expect(find.text('继续'), findsOneWidget, reason: '暂停后按钮要变成可恢复的语义');
    expect(container.read(wavePlaybackProvider).isPaused, isTrue);

    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();

    expect(find.text('暂停'), findsOneWidget);
    expect(container.read(wavePlaybackProvider).isPaused, isFalse);

    await teardown(tester);
  });
}
