import 'package:flutter_test/flutter_test.dart';
import 'package:the_great_quran/mushaf/tap_zones.dart';

TapTarget word(int i, double l, double r, {bool yellow = false}) =>
    TapTarget(index: i, isNumber: false, left: l, right: r, isEased: yellow);
TapTarget number(double l, double r) =>
    TapTarget(index: 0, isNumber: true, left: l, right: r, isEased: true);

void main() {
  test('a number takes the gap and only the edge of long words', () {
    final line = [word(1, 0, 80), number(84, 108), word(2, 112, 192)];
    final (l, r) = TapZones.zone(line, 1);
    expect(l, 74);
    expect(r, 118);
  });

  test('a short neighbour keeps its whole width', () {
    final line = [word(1, 56, 80), number(84, 108), word(2, 112, 192)];
    expect(TapZones.zone(line, 1).$1, 80);
    expect(TapZones.resolve(79, line[0], line).index, 1);
  });

  test('a short yellow word grows, a long one hardly does', () {
    final short = [word(1, 0, 80), word(2, 84, 100, yellow: true), word(3, 104, 190)];
    expect(TapZones.zone(short, 1), (72, 112));
    final long = [word(1, 0, 80), word(2, 82, 162, yellow: true), word(3, 164, 240)];
    expect(TapZones.zone(long, 1), (78, 166));
  });

  test('a number beside a yellow word shares the gap equally', () {
    final line = [word(1, 0, 20, yellow: true), number(26, 50), word(2, 54, 120)];
    expect(TapZones.resolve(22, line[1], line).isNumber, isFalse);
    expect(TapZones.resolve(24, line[0], line).isNumber, isTrue);
  });

  test('a plain word that was hit outside every zone stays hit', () {
    final line = [word(1, 0, 80), word(2, 84, 100, yellow: true), word(3, 104, 190)];
    expect(TapZones.resolve(40, line[0], line).index, 1);
    expect(TapZones.resolve(150, line[2], line).index, 3);
    // The page found the yellow word from too far away.
    expect(TapZones.resolve(120, line[1], line).index, 3);
  });
}
