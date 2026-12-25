import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/comments.dart';

void main() {
  test("the author's stars come with a comment, none from an older server", () {
    expect(Comment.fromJson({'id': 1, 'stars': 8}).stars, 8);
    expect(Comment.fromJson({'id': 1, 'stars': null}).stars, 0);
    expect(Comment.fromJson({'id': 1}).stars, 0);
  });
}
