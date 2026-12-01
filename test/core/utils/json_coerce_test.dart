import 'package:dglab/core/utils/json_coerce.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('asString', () {
    test('有效字符串原样返回（不 trim）', () {
      expect(JsonCoerce.asString('abc'), 'abc');
      expect(JsonCoerce.asString('  abc  '), '  abc  ');
    });

    test('空串与纯空白都判为缺失 —— 敲空格不等于已填写', () {
      expect(JsonCoerce.asString(''), isNull);
      expect(JsonCoerce.asString('   '), isNull);
      expect(JsonCoerce.asString('\n\t'), isNull);
    });

    test('非字符串一律判为缺失，不做隐式 toString', () {
      expect(JsonCoerce.asString(123), isNull);
      expect(JsonCoerce.asString(true), isNull);
      expect(JsonCoerce.asString(null), isNull);
      expect(JsonCoerce.asString(<String>[]), isNull);
    });

    test('asStringOr 回落到默认值', () {
      expect(JsonCoerce.asStringOr(null, 'fallback'), 'fallback');
      expect(JsonCoerce.asStringOr('value', 'fallback'), 'value');
    });
  });

  group('asInt', () {
    test('int 原样', () {
      expect(JsonCoerce.asInt(42), 42);
      expect(JsonCoerce.asInt(-7), -7);
    });

    test('整数值的 double 可接受（JSON 里 1 与 1.0 类型不同）', () {
      expect(JsonCoerce.asInt(1.0), 1);
      expect(JsonCoerce.asInt(-3.0), -3);
    });

    test('非整数值的 double 返回 null，绝不静默截断', () {
      expect(JsonCoerce.asInt(2.5), isNull);
    });

    test('NaN 与 Infinity 返回 null', () {
      expect(JsonCoerce.asInt(double.nan), isNull);
      expect(JsonCoerce.asInt(double.infinity), isNull);
    });

    test('数字字符串可解析', () {
      expect(JsonCoerce.asInt('  2048 '), 2048);
      expect(JsonCoerce.asInt('abc'), isNull);
    });

    test('asIntOr 回落', () {
      expect(JsonCoerce.asIntOr(null, 10), 10);
    });
  });

  group('asDouble', () {
    test('double 原样', () {
      expect(JsonCoerce.asDouble(0.8), 0.8);
    });

    test('int 可转 —— 否则「temperature 写成 1」会丢字段', () {
      expect(JsonCoerce.asDouble(1), 1.0);
    });

    test('NaN / Infinity 判为缺失', () {
      expect(JsonCoerce.asDouble(double.nan), isNull);
      expect(JsonCoerce.asDouble(double.negativeInfinity), isNull);
    });

    test('字符串可解析', () {
      expect(JsonCoerce.asDouble(' 1.5 '), 1.5);
      expect(JsonCoerce.asDouble('x'), isNull);
    });
  });

  group('asBoolOr', () {
    test('bool 原样', () {
      expect(JsonCoerce.asBoolOr(true, false), isTrue);
      expect(JsonCoerce.asBoolOr(false, true), isFalse);
    });

    test('数字非零为真', () {
      expect(JsonCoerce.asBoolOr(1, false), isTrue);
      expect(JsonCoerce.asBoolOr(0, true), isFalse);
    });

    test('宽容识别手工编辑配置里的常见写法', () {
      expect(JsonCoerce.asBoolOr('true', false), isTrue);
      expect(JsonCoerce.asBoolOr('YES', false), isTrue);
      expect(JsonCoerce.asBoolOr(' off ', true), isFalse);
    });

    test('无法识别时回落到默认值', () {
      expect(JsonCoerce.asBoolOr('maybe', true), isTrue);
      expect(JsonCoerce.asBoolOr(null, false), isFalse);
    });
  });

  group('asDateTime', () {
    test('ISO-8601 字符串（本项目 toJson 的写法）', () {
      final parsed = JsonCoerce.asDateTime('2026-09-23T10:00:00.000Z');
      expect(parsed, isNotNull);
      expect(parsed!.toUtc().year, 2026);
    });

    test('毫秒时间戳整数', () {
      final parsed = JsonCoerce.asDateTime(1758600000000);
      expect(parsed, isNotNull);
    });

    test('DateTime 实例直接返回', () {
      final now = DateTime(2026, 9, 23);
      expect(JsonCoerce.asDateTime(now), now);
    });

    test('空串与非法串返回 null', () {
      expect(JsonCoerce.asDateTime(''), isNull);
      expect(JsonCoerce.asDateTime('  '), isNull);
      expect(JsonCoerce.asDateTime('not a date'), isNull);
    });

    test('越界时间戳不抛异常，只返回 null', () {
      expect(JsonCoerce.asDateTime(99999999999999999), isNull);
    });
  });

  group('asStringList', () {
    test('过滤非字符串元素，而不是整体放弃', () {
      expect(
        JsonCoerce.asStringList(<Object?>['a', 1, null, 'b', '', 'c']),
        <String>['a', 'b', 'c'],
      );
    });

    test('非列表返回空列表', () {
      expect(JsonCoerce.asStringList('abc'), isEmpty);
      expect(JsonCoerce.asStringList(null), isEmpty);
    });
  });

  group('asMap', () {
    test('已是目标类型时原样返回', () {
      final map = <String, dynamic>{'a': 1};
      expect(JsonCoerce.asMap(map), same(map));
    });

    test('普通 Map 丢弃非字符串键', () {
      final result = JsonCoerce.asMap(<Object?, Object?>{'a': 1, 2: 'b'});
      expect(result, <String, dynamic>{'a': 1});
    });

    test('非 Map 返回 null', () {
      expect(JsonCoerce.asMap(<int>[1, 2]), isNull);
      expect(JsonCoerce.asMap('x'), isNull);
    });
  });

  group('encode / decode', () {
    test('encode 与 decode 往返一致', () {
      final source = <String, dynamic>{'a': 1, 'b': 'x', 'c': <int>[1, 2]};
      final encoded = JsonCoerce.encode(source);
      expect(encoded, isA<String>());
      expect(JsonCoerce.decode(encoded), source);
    });

    test('decode 对非字符串一律返回 null', () {
      expect(JsonCoerce.decode(null), isNull);
      expect(JsonCoerce.decode(123), isNull);
      expect(JsonCoerce.decode(<String, dynamic>{}), isNull);
    });

    test('decode 对空串与纯空白返回 null', () {
      expect(JsonCoerce.decode(''), isNull);
      expect(JsonCoerce.decode('   '), isNull);
    });

    test('decode 遇到非法 JSON 返回 null 而不是抛异常', () {
      // 这条是本类存在的意义：读一份被改坏的本地配置时，正确行为是回落默认值继续运行，
      // 而不是让 FormatException 沿调用链穿透到启动路径上。
      expect(JsonCoerce.decode('{bad json'), isNull);
      expect(JsonCoerce.decode(''), isNull);
    });

    test('decode 后接 asMap 是读取本地 JSON 对象的标准组合', () {
      expect(JsonCoerce.asMap(JsonCoerce.decode('{"a":1}')), <String, dynamic>{'a': 1});
      expect(JsonCoerce.asMap(JsonCoerce.decode('"just a string"')), isNull);
      expect(JsonCoerce.asMap(JsonCoerce.decode('{bad')), isNull);
    });
  });
}
