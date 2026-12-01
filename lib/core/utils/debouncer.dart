import 'dart:async';

/// 尾部防抖：连续调用只在停止 [delay] 之后执行一次，使用最后一次的参数。
///
/// ## 复用点（3 处，见 `docs/04-模块复用矩阵.md` R16）
///
/// 1. 强度滑条的 `onChanged` —— 拖动一次会触发几十次回调，每次都下发强度指令
///    会立刻撞上握手的序列号门控（连点丢失的根源）；
/// 2. 软上限 / BF 平衡参数的输入框 —— 输入「150」的过程中会经过 1 / 15，
///    不防抖就会往设备写入两次错误的软上限；
/// 3. 搜索框（模型 / 波形筛选）。
///
/// ## 为什么是尾部而不是首部
///
/// 这三处要的都是「用户停下来之后的那个值」。首部触发会把 `1`（输入 150 的第一个字符）
/// 当成最终值写进设备软上限 —— 一个**降低**上限的错误值，比不写更糟。
class Debouncer {
  Debouncer({this.delay = const Duration(milliseconds: 250)});

  /// 静默多久后才真正执行。
  final Duration delay;

  Timer? _timer;

  /// 是否有待执行的调用。
  bool get isPending => _timer != null;

  /// 安排一次调用，覆盖之前尚未执行的那次。
  void run(void Function() action) {
    _timer?.cancel();
    _timer = Timer(delay, () {
      _timer = null;
      action();
    });
  }

  /// 立即执行待处理的调用（若有），并返回是否执行了。
  ///
  /// 用于「页面关闭 / 失去焦点时不要丢掉用户最后的输入」这类场景。
  bool flush() {
    final timer = _timer;
    if (timer == null) return false;
    timer.cancel();
    _timer = null;
    return true;
  }

  /// 取消待处理的调用，不执行。
  void cancel() {
    _timer?.cancel();
    _timer = null;
  }

  /// 释放资源。与 [cancel] 同义，单独命名是为了让 `ref.onDispose` 的调用点可读。
  void dispose() => cancel();
}
