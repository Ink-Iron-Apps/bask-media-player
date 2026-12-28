import 'package:flutter_test/flutter_test.dart';
import 'package:bask/media/audiobook.dart';

Audiobook _book(String title, {String author = 'Author', String? series, String? position}) => Audiobook(
  key: title,
  title: title,
  author: author,
  series: series,
  seriesPosition: position,
  duration: const Duration(hours: 1),
);

void main() {
  test('finds the file a place falls in, and how far into it', () {
    const book = Audiobook(
      key: '1',
      title: 'Book',
      author: 'Author',
      duration: Duration(minutes: 30),
      files: [
        AudiobookFile(key: 'a', start: Duration.zero, duration: Duration(minutes: 10)),
        AudiobookFile(key: 'b', start: Duration(minutes: 10), duration: Duration(minutes: 20)),
      ],
    );

    expect(book.locate(Duration.zero)!.file.key, 'a');
    expect(book.locate(const Duration(minutes: 10))!.file.key, 'b');
    final late = book.locate(const Duration(minutes: 25))!;
    expect((late.file.key, late.offset), ('b', const Duration(minutes: 15)));
    expect(_book('Empty').locate(Duration.zero), isNull);
  });

  test('orders by author, then series by number rather than by text', () {
    final sorted = sortedByAuthor([
      _book('Tenth', series: 'Saga', position: '10'),
      _book('Second', series: 'Saga', position: '2'),
      _book('Unnumbered', series: 'Saga'),
      _book('Alone'),
      _book('Prelude', series: 'Saga', position: '0.5'),
      _book('Other', author: 'aardvark'),
    ]);

    expect([for (final book in sorted) book.title], ['Other', 'Alone', 'Prelude', 'Second', 'Tenth', 'Unnumbered']);
  });

  test('a finished book is not one being listened to', () {
    final book = Audiobook.fromJson({'key': '1', 'durationMs': 1000, 'placeMs': 500, 'finished': true});

    expect(book.started, isFalse);
    expect(Audiobook.fromJson({'key': '1', 'durationMs': 1000, 'placeMs': 500}).fraction, 0.5);
  });
}
