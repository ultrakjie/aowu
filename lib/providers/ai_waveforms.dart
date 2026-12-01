import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/protocol/waveform_models.dart';
import '../features/waveform/providers/waveform_providers.dart';

/// AI 生成波形的**会话内注册表**。
///
/// ## 为什么需要它
///
/// `play_waveform` 现在允许在**设备未连接**时只生成不播放（预览模式）。
/// 生成出的 [WavePattern] 必须有个地方让气泡里的预览卡按 `waveformId`
/// 找回来 —— 播放器里的引用在播放结束就没了。
///
/// ## 生命周期：内存态，会话级
///
/// 不持久化：重启后气泡里的预览卡会降级为「波形数据已不在」，
/// 但工具 chip 里的名字仍在（聊天记录本身持久化）。要长期保存，
/// 用户点「保存到我的波形」—— 那才是数据的家（波形库）。
class AiWaveformRegistry extends Notifier<Map<String, WavePattern>> {
  @override
  Map<String, WavePattern> build() => const <String, WavePattern>{};

  /// 注册一个 AI 生成的波形。同 id 覆盖（内容推导 id，同 seed 同 spec
  /// 本来就是同一条波形）。
  void register(WavePattern pattern) {
    state = <String, WavePattern>{...state, pattern.id: pattern};
  }

  WavePattern? byId(String id) => state[id];
}

final aiWaveformsProvider =
    NotifierProvider<AiWaveformRegistry, Map<String, WavePattern>>(
  AiWaveformRegistry.new,
  retry: (_, _) => null,
);

/// 「我的波形」里已保存的 id 集合（供气泡预览卡的「已保存」态判断）。
///
/// select 出 Set：波形库其它字段（名字改动等）变化不会流到这里。
final savedWaveformIdsProvider = Provider<Set<String>>((ref) {
  final library = ref.watch(waveformLibraryProvider);
  return <String>{for (final pattern in library) pattern.id};
});

/// 「保存到我的波形」的动作出口。
///
/// 为什么经 wiring 转一手：波形库控制器住在 waveform feature，
/// chat 只认 `Future<bool> Function(WavePattern)`（红线 1）。
/// 返回 false 表示库中已存在同 id（重复保存），UI 显示「已保存」。
/// 先 ensureLoaded：防止 bootstrap 尚未完成时把「库里已有」误判成「新保存」。
final saveToLibraryActionProvider = Provider<Future<bool> Function(WavePattern)>((ref) {
  return (WavePattern pattern) async {
    await ref.read(waveformLibraryProvider.notifier).ensureLoaded();
    final library = ref.read(waveformLibraryProvider);
    if (library.any((existing) => existing.id == pattern.id)) return false;
    await ref.read(waveformLibraryProvider.notifier).add(pattern);
    return true;
  };
});
