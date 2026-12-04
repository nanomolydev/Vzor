#include "my_application.h"

#include <limits.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

#include <string>

namespace {

// The app is built on Ubuntu 22.04 and carries that system's libmpv (mpv 0.34), which aborts on
// playback on newer systems ("mp_dispatch_queue_process: Assertion `!queue->locked' failed").
// Where the system has its own, newer libmpv (libmpv.so.2, mpv 0.35 and later; the same API for
// all media_kit uses), the app starts once more with that one in place of the carried copy: a
// folder whose libmpv.so.1 points at the system's comes first in the library path. Its own
// libraries the app finds without the path (RUNPATH). VZOR_MPV=bundled keeps the carried one.
void prefer_system_mpv(char** argv) {
  if (getenv("VZOR_MPV")) return;  // done already, or turned off
  setenv("VZOR_MPV", "bundled", 1);
  std::string found;
  for (const char* d : {"/usr/lib/x86_64-linux-gnu", "/usr/lib64", "/usr/lib", "/usr/local/lib"}) {
    std::string p = std::string(d) + "/libmpv.so.2";
    if (access(p.c_str(), R_OK) == 0) {
      found = p;
      break;
    }
  }
  if (found.empty()) return;
  const char* xdg = getenv("XDG_CACHE_HOME");
  const char* home = getenv("HOME");
  std::string base = xdg && *xdg ? xdg : std::string(home && *home ? home : "/tmp") + "/.cache";
  std::string dir = base + "/vzor";
  mkdir(base.c_str(), 0755);
  mkdir(dir.c_str(), 0755);
  dir += "/mpv";
  mkdir(dir.c_str(), 0755);
  std::string link = dir + "/libmpv.so.1";
  unlink(link.c_str());
  if (symlink(found.c_str(), link.c_str()) != 0) return;
  char self[PATH_MAX];
  ssize_t n = readlink("/proc/self/exe", self, sizeof(self) - 1);
  if (n <= 0) return;
  self[n] = 0;
  // Only this folder: the AppImage's own library folders would hand the system's mpv older copies
  // of libraries it shares names with.
  const char* old = getenv("LD_LIBRARY_PATH");
  std::string before = old ? old : "";
  setenv("LD_LIBRARY_PATH", dir.c_str(), 1);
  setenv("VZOR_MPV", found.c_str(), 1);
  execv(self, argv);
  // Didn't start again: go on with the carried mpv, as before.
  if (old) {
    setenv("LD_LIBRARY_PATH", before.c_str(), 1);
  } else {
    unsetenv("LD_LIBRARY_PATH");
  }
  setenv("VZOR_MPV", "bundled", 1);
}

}  // namespace

int main(int argc, char** argv) {
  prefer_system_mpv(argv);
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
