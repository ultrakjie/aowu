import 'app_failure.dart';

/// 显式成败结果。data 层与 domain 层统一用它替代异常穿透。
///
/// ```dart
/// final result = await ble.write(frame);
/// result.fold(
///   (failure) => logger.warn(...),
///   (value) => logger.info(...),
/// );
/// ```
sealed class Result<T> {
  const Result();

  const factory Result.ok(T value) = Ok<T>;

  const factory Result.err(AppFailure failure) = Err<T>;

  bool get isOk => this is Ok<T>;

  bool get isErr => this is Err<T>;

  T? get valueOrNull => switch (this) {
        Ok<T>(:final value) => value,
        Err<T>() => null,
      };

  AppFailure? get failureOrNull => switch (this) {
        Ok<T>() => null,
        Err<T>(:final failure) => failure,
      };

  /// 折叠两个分支，返回同类型结果。
  R fold<R>(R Function(AppFailure failure) onErr, R Function(T value) onOk) => switch (this) {
        Ok<T>(:final value) => onOk(value),
        Err<T>(:final failure) => onErr(failure),
      };

  /// 变换成功值，失败原样传递。
  Result<R> map<R>(R Function(T value) transform) => switch (this) {
        Ok<T>(:final value) => Result<R>.ok(transform(value)),
        Err<T>(:final failure) => Result<R>.err(failure),
      };

  /// 链式调用，用于串联多个可能失败的步骤。
  Result<R> flatMap<R>(Result<R> Function(T value) transform) => switch (this) {
        Ok<T>(:final value) => transform(value),
        Err<T>(:final failure) => Result<R>.err(failure),
      };

  /// 成功值不可用时抛出的兜底取值。仅用于已确认成功的场景。
  T get requireValue => switch (this) {
        Ok<T>(:final value) => value,
        Err<T>(:final failure) => throw StateError('Result 处于失败态：${failure.message}'),
      };
}

final class Ok<T> extends Result<T> {
  const Ok(this.value);

  final T value;

  @override
  bool operator ==(Object other) => other is Ok<T> && other.value == value;

  @override
  int get hashCode => Object.hash(Ok<T>, value);

  @override
  String toString() => 'Ok($value)';
}

final class Err<T> extends Result<T> {
  const Err(this.failure);

  final AppFailure failure;

  @override
  bool operator ==(Object other) => other is Err<T> && other.failure == failure;

  @override
  int get hashCode => Object.hash(Err<T>, failure);

  @override
  String toString() => 'Err(${failure.message})';
}
