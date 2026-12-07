// 锁屏码弹窗宽度策略的回归（2026-12-07）：旧实现用 `(可用宽).clamp(360, 480)`，
// 屏宽 < 440 时返回 360（大于可用宽），而 AlertDialog 实际会被父约束压到可用宽
// → 轴下标注按 360 反推就整体偏右。这里钉住"绝不超过可用宽 + 480 封顶 + 单调"。
import 'package:einz/chat_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('锁屏码弹窗宽度：不超过可用宽（屏宽-80）、480 封顶（2026-12-07）', () {
    // 具体点：375/320 宽手机上旧公式给 360（>可用宽），现在必须给可用宽
    expect(lockDialogWidthFor(375), 295);
    expect(lockDialogWidthFor(320), 240);
    expect(lockDialogWidthFor(440), 360);
    expect(lockDialogWidthFor(560), 480);
    expect(lockDialogWidthFor(1200), 480);

    var previous = 0.0;
    for (var w = 280.0; w <= 1400; w += 5) {
      final d = lockDialogWidthFor(w);
      expect(d, lessThanOrEqualTo(w - 80 + 1e-9), reason: '不得宽于可用宽（屏宽 $w）');
      expect(d, lessThanOrEqualTo(480), reason: '480 封顶（屏宽 $w）');
      expect(d, greaterThanOrEqualTo(previous), reason: '宽度必须单调不减（屏宽 $w）');
      previous = d;
    }
  });
}
