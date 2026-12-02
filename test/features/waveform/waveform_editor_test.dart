import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/features/waveform/presentation/waveform_editor_page.dart';
import 'package:dglab/features/waveform/providers/waveform_providers.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 自定义波形编辑器（2026-12-02）。
///
/// 守两件事：**新建能落库**（否则「可添加」是空的）、
/// **编辑沿用原 id**（否则改一次就多一条副本，用户会把波形库用成垃圾场）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    container = ProviderContainer.test(
      overrides: [bleTransportProvider.overrideWithValue(FakeBleTransport())],
    );
  });

  Future<void> pumpEditor(WidgetTester tester, {WavePattern? pattern}) async {
    await tester.binding.setSurfaceSize(const Size(800, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: WaveformEditorPage(pattern: pattern)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> teardown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  }

  testWidgets('新建并保存：波形进库，来源标记为手动', (tester) async {
    await pumpEditor(tester);

    expect(container.read(waveformLibraryProvider), isEmpty);

    await tester.tap(find.text('保存到波形库'));
    await tester.pumpAndSettle();

    final saved = container.read(waveformLibraryProvider);
    expect(saved, hasLength(1));
    expect(saved.single.source, WavePatternSource.manual);
    expect(saved.single.frames, isNotEmpty);

    await teardown(tester);
  });

  testWidgets('编辑已有波形：保存后仍是同一条（id 不变，不产生副本）', (tester) async {
    final original = WavePattern(
      id: 'my-wave',
      name: '原波形',
      source: WavePatternSource.manual,
      frames: List<WaveFrame>.unmodifiable(<WaveFrame>[
        for (var i = 0; i < 10; i++)
          WaveFrame(
            a: ChannelBuffer.uniform(freq: 60, strength: 40 + i * 2),
            b: ChannelBuffer.uniform(freq: 80, strength: 20),
          ),
      ]),
    );

    await pumpEditor(tester, pattern: original);
    expect(find.text('原波形'), findsOneWidget);

    await tester.tap(find.text('保存修改'));
    await tester.pumpAndSettle();

    final saved = container.read(waveformLibraryProvider);
    expect(saved, hasLength(1));
    expect(saved.single.id, 'my-wave', reason: '编辑必须覆盖原条目，而不是新增一条');

    await teardown(tester);
  });

  testWidgets('关闭一个通道后保存：该通道保持静音', (tester) async {
    await pumpEditor(tester);

    // 第一个 Switch 是 A 通道。
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(find.text('该通道保持静音'), findsOneWidget);

    await tester.tap(find.text('保存到波形库'));
    await tester.pumpAndSettle();

    final saved = container.read(waveformLibraryProvider).single;
    expect(saved.peakStrength(ChannelId.a), 0);
    expect(saved.peakStrength(ChannelId.b), greaterThan(0));

    await teardown(tester);
  });
}
