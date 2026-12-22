import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/widgets/poster_provider.dart';

void main() {
  test('poster decode width follows the card and shares nearby sizes', () {
    expect(PosterProvider.widthFor(232, 1, 360), 240);
    expect(PosterProvider.widthFor(236, 1, 360), 240);
    expect(PosterProvider.widthFor(232, 2, 360), 360);
    expect(PosterProvider.widthFor(double.infinity, 1, 360), 360);
    expect(PosterProvider.widthFor(10, 1, 360), 60);
  });

  test('one address and width is one cached image', () {
    final uri = Uri.parse('https://img9.doubanio.com/view/photo/m_ratio_poster/public/p1.jpg');
    expect(PosterProvider(uri, 240), PosterProvider(uri, 240));
    expect(PosterProvider(uri, 240).hashCode, PosterProvider(uri, 240).hashCode);
    expect(PosterProvider(uri, 240) == PosterProvider(uri, 360), isFalse);
  });
}
