import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

final class _Limit extends Struct {
  @Uint64()
  external int now;
  @Uint64()
  external int most;
}

/// macOS and iOS let an app have 256 files and connections open at once: a home page of posters
/// through the relay used them all up ("Too many open files", 01.01.2027).
class OpenFiles {
  static const _nofile = 8; // RLIMIT_NOFILE there
  static const _wanted = 4096;

  /// Asks for more; the limit then in force, null elsewhere or when it can't be told.
  static int? raise() {
    if (!Platform.isMacOS && !Platform.isIOS) return null;
    final l = calloc<_Limit>();
    try {
      final lib = DynamicLibrary.process();
      final get = lib.lookupFunction<Int Function(Int, Pointer<_Limit>), int Function(int, Pointer<_Limit>)>('getrlimit');
      final set = lib.lookupFunction<Int Function(Int, Pointer<_Limit>), int Function(int, Pointer<_Limit>)>('setrlimit');
      if (get(_nofile, l) != 0) return null;
      final was = l.ref.now, most = l.ref.most;
      // "No limit" is the largest signed number, so the comparisons hold for it as well.
      final to = most < _wanted ? most : _wanted;
      if (was >= to) return was;
      l.ref.now = to;
      return set(_nofile, l) == 0 ? to : was;
    } catch (_) {
      return null;
    } finally {
      calloc.free(l);
    }
  }
}
