// vzor-web: the browser Vzor uses on Linux to open the site's pages (it sits behind Cloudflare,
// which lets a real browser through and stops plain requests). A separate program, so WebKitGTK
// runs with the system's own libraries, not the ones bundled with the app, and a crash in it
// can't take the app down.
//
// Talks over stdin/stdout, one line per message, fields split by tabs:
//   in:  load <id> <url>   open the page in a free tab; answers with its HTML when loaded
//        html <id>         the HTML of that request's tab now
//        show <id>         show that tab in a window (for the "not a robot" check)
//        done <id>         the request is over: hide its window, free its tab
//   out: ready <user agent>
//        html <id> <base64 of the HTML>
//        error <id> <message>
//        closed <id>       the user closed the window
// Cookies (the check's pass among them) are kept on disk, so the check is rarely needed again.

#include <gtk/gtk.h>
#include <webkit2/webkit2.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

namespace {

constexpr int kTabs = 3;

struct Tab {
  GtkWidget* window = nullptr;
  WebKitWebView* view = nullptr;
  gint64 id = 0;           // the request it serves, 0 when free
  bool waiting = false;    // a load whose HTML is still to be sent
  bool shown = false;
};

Tab tabs[kTabs];
WebKitWebContext* context = nullptr;

void say(const char* kind, gint64 id, const char* text) {
  if (id) {
    printf("%s\t%" G_GINT64_FORMAT "\t%s\n", kind, id, text ? text : "");
  } else {
    printf("%s\t%s\n", kind, text ? text : "");
  }
  fflush(stdout);
}

Tab* tab_for(gint64 id) {
  for (auto& t : tabs) {
    if (t.view && t.id == id) return &t;
  }
  return nullptr;
}

void on_html(GObject* source, GAsyncResult* res, gpointer data) {
  gint64 id = GPOINTER_TO_SIZE(data);
  GError* error = nullptr;
  G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  WebKitJavascriptResult* r = webkit_web_view_run_javascript_finish(WEBKIT_WEB_VIEW(source), res, &error);
  if (!r) {
    say("error", id, error ? error->message : "script failed");
    g_clear_error(&error);
    return;
  }
  JSCValue* v = webkit_javascript_result_get_js_value(r);
  char* html = jsc_value_to_string(v);
  gchar* b64 = g_base64_encode(reinterpret_cast<const guchar*>(html), strlen(html));
  say("html", id, b64);
  g_free(b64);
  g_free(html);
  webkit_javascript_result_unref(r);
  G_GNUC_END_IGNORE_DEPRECATIONS
}

void send_html(Tab* t, gint64 id) {
  G_GNUC_BEGIN_IGNORE_DEPRECATIONS
  webkit_web_view_run_javascript(t->view, "document.documentElement.outerHTML", nullptr, on_html,
                                 GSIZE_TO_POINTER(id));
  G_GNUC_END_IGNORE_DEPRECATIONS
}

void on_load_changed(WebKitWebView* view, WebKitLoadEvent event, gpointer data) {
  Tab* t = static_cast<Tab*>(data);
  if (event != WEBKIT_LOAD_FINISHED || !t->waiting || !t->id) return;
  t->waiting = false;
  send_html(t, t->id);
}

gboolean on_load_failed(WebKitWebView* view, WebKitLoadEvent event, gchar* uri, GError* error, gpointer data) {
  Tab* t = static_cast<Tab*>(data);
  // A page replaced by a newer load (Cloudflare's own redirect after the check) is not a failure.
  if (g_error_matches(error, WEBKIT_NETWORK_ERROR, WEBKIT_NETWORK_ERROR_CANCELLED)) return FALSE;
  if (t->waiting && t->id) {
    t->waiting = false;
    say("error", t->id, error ? error->message : "load failed");
  }
  return FALSE;
}

void on_crashed(WebKitWebView* view, WebKitWebProcessTerminationReason reason, gpointer data) {
  Tab* t = static_cast<Tab*>(data);
  if (t->id) say("error", t->id, "the browser page crashed");
  t->waiting = false;
}

gboolean on_delete(GtkWidget* window, GdkEvent* event, gpointer data) {
  Tab* t = static_cast<Tab*>(data);
  gtk_widget_hide(window);
  t->shown = false;
  if (t->id) say("closed", t->id, nullptr);
  return TRUE;  // keep it, only hidden
}

void make_tab(Tab* t) {
  t->view = WEBKIT_WEB_VIEW(webkit_web_view_new_with_context(context));
  WebKitSettings* s = webkit_web_view_get_settings(t->view);
  webkit_settings_set_enable_javascript(s, TRUE);
  webkit_settings_set_media_playback_requires_user_gesture(s, TRUE);
  webkit_settings_set_enable_webaudio(s, FALSE);
  webkit_settings_set_auto_load_images(s, FALSE);  // the app shows the covers itself
  g_signal_connect(t->view, "load-changed", G_CALLBACK(on_load_changed), t);
  g_signal_connect(t->view, "load-failed", G_CALLBACK(on_load_failed), t);
  g_signal_connect(t->view, "web-process-terminated", G_CALLBACK(on_crashed), t);

  t->window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  gtk_window_set_title(GTK_WINDOW(t->window), "Vzor: проверка «я не робот»");
  gtk_window_set_default_size(GTK_WINDOW(t->window), 520, 640);
  gtk_window_set_position(GTK_WINDOW(t->window), GTK_WIN_POS_CENTER);
  gtk_container_add(GTK_CONTAINER(t->window), GTK_WIDGET(t->view));
  gtk_widget_show(GTK_WIDGET(t->view));
  g_signal_connect(t->window, "delete-event", G_CALLBACK(on_delete), t);
}

Tab* free_tab() {
  for (auto& t : tabs) {
    if (t.view && !t.id) return &t;
  }
  for (auto& t : tabs) {
    if (!t.view) {
      make_tab(&t);
      return &t;
    }
  }
  return nullptr;
}

void handle(char* line) {
  g_strchomp(line);
  gchar** f = g_strsplit(line, "\t", 3);
  const char* cmd = f[0] ? f[0] : "";
  gint64 id = f[0] && f[1] ? g_ascii_strtoll(f[1], nullptr, 10) : 0;
  if (!strcmp(cmd, "load") && id && f[2]) {
    Tab* t = free_tab();
    if (!t) {
      say("error", id, "busy");
    } else {
      t->id = id;
      t->waiting = true;
      webkit_web_view_load_uri(t->view, f[2]);
    }
  } else if (!strcmp(cmd, "html") && id) {
    Tab* t = tab_for(id);
    if (t) {
      send_html(t, id);
    } else {
      say("error", id, "no such request");
    }
  } else if (!strcmp(cmd, "show") && id) {
    Tab* t = tab_for(id);
    if (t) {
      // The check needs its pictures (the checkbox); the tab loads them from now on.
      webkit_settings_set_auto_load_images(webkit_web_view_get_settings(t->view), TRUE);
      t->shown = true;
      gtk_window_present(GTK_WINDOW(t->window));
    }
  } else if (!strcmp(cmd, "done") && id) {
    Tab* t = tab_for(id);
    if (t) {
      t->id = 0;
      t->waiting = false;
      if (t->shown) {
        gtk_widget_hide(t->window);
        t->shown = false;
      }
      webkit_settings_set_auto_load_images(webkit_web_view_get_settings(t->view), FALSE);
      webkit_web_view_stop_loading(t->view);
      webkit_web_view_load_uri(t->view, "about:blank");
    }
  } else if (!strcmp(cmd, "quit")) {
    gtk_main_quit();
  }
  g_strfreev(f);
}

gboolean on_input(GIOChannel* ch, GIOCondition cond, gpointer data) {
  if (cond & (G_IO_HUP | G_IO_ERR)) {
    gtk_main_quit();  // the app is gone
    return FALSE;
  }
  gchar* line = nullptr;
  gsize len = 0;
  GIOStatus st = g_io_channel_read_line(ch, &line, &len, nullptr, nullptr);
  if (st == G_IO_STATUS_EOF || st == G_IO_STATUS_ERROR) {
    gtk_main_quit();
    return FALSE;
  }
  if (line) {
    handle(line);
    g_free(line);
  }
  return TRUE;
}

}  // namespace

int main(int argc, char** argv) {
  if (!gtk_init_check(&argc, &argv)) {
    printf("fatal\tno display\n");
    fflush(stdout);
    return 1;
  }
  // Where cookies and the site's data live: given by the app, else next to other app data.
  gchar* dir = argc > 1 ? g_strdup(argv[1]) : g_build_filename(g_get_user_data_dir(), "vzor", "web", nullptr);
  gchar* cache = g_build_filename(dir, "cache", nullptr);
  WebKitWebsiteDataManager* data = webkit_website_data_manager_new(
      "base-data-directory", dir, "base-cache-directory", cache, nullptr);
  context = webkit_web_context_new_with_website_data_manager(data);
  WebKitCookieManager* cookies = webkit_web_context_get_cookie_manager(context);
  gchar* jar = g_build_filename(dir, "cookies.sqlite", nullptr);
  webkit_cookie_manager_set_persistent_storage(cookies, jar, WEBKIT_COOKIE_PERSISTENT_STORAGE_SQLITE);
  webkit_cookie_manager_set_accept_policy(cookies, WEBKIT_COOKIE_POLICY_ACCEPT_ALWAYS);

  Tab* first = free_tab();
  const gchar* ua = webkit_settings_get_user_agent(webkit_web_view_get_settings(first->view));
  say("ready", 0, ua);

  GIOChannel* in = g_io_channel_unix_new(0);
  g_io_channel_set_encoding(in, nullptr, nullptr);
  g_io_add_watch(in, static_cast<GIOCondition>(G_IO_IN | G_IO_HUP | G_IO_ERR), on_input, nullptr);
  gtk_main();
  g_free(jar);
  g_free(cache);
  g_free(dir);
  return 0;
}
