import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/open_files.dart';

void main() {
  test('raises the limit of open files for real', () async {
    expect(OpenFiles.raise(), greaterThanOrEqualTo(4096));
    final open = <RandomAccessFile>[];
    for (var i = 0; i < 1000; i++) {
      open.add(await File('pubspec.yaml').open());
    }
    for (final f in open) {
      await f.close();
    }
  }, skip: !Platform.isMacOS);
}
