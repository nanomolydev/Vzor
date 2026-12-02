import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the app carries the current supabase/setup.sql', () {
    expect(File('assets/setup.sql').readAsStringSync(), File('../supabase/setup.sql').readAsStringSync(),
        reason: 'copy supabase/setup.sql to app/assets/setup.sql');
  });
}
