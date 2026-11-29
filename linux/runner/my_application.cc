#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* close_channel;
  gboolean close_pending;
  guint close_timeout;
  guint close_generation;
  GCancellable* close_cancellable;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

struct CloseRequest {
  GWeakRef window;
  guint generation;
};

// Ask Dart to flush edits before closing the window.
static void close_ready_cb(GObject* source, GAsyncResult* result, gpointer data) {
  auto* request = static_cast<CloseRequest*>(data);
  g_autoptr(GtkWidget) window = GTK_WIDGET(g_weak_ref_get(&request->window));
  const guint generation = request->generation;
  g_weak_ref_clear(&request->window);
  g_free(request);

  g_autoptr(GError) error = nullptr;
  g_autoptr(FlMethodResponse) response = fl_method_channel_invoke_method_finish(
      FL_METHOD_CHANNEL(source), result, &error);
  if (window == nullptr) return;
  GtkApplication* application = gtk_window_get_application(GTK_WINDOW(window));
  if (application == nullptr) return;
  MyApplication* self = MY_APPLICATION(application);
  if (generation != self->close_generation) return;

  self->close_pending = FALSE;
  if (self->close_timeout != 0) {
    g_source_remove(self->close_timeout);
    self->close_timeout = 0;
  }
  g_clear_object(&self->close_cancellable);
  FlValue* value = response != nullptr && FL_IS_METHOD_SUCCESS_RESPONSE(response)
      ? fl_method_success_response_get_result(FL_METHOD_SUCCESS_RESPONSE(response))
      : nullptr;
  // Only an explicit veto from Dart keeps the window open.
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_BOOL ||
      fl_value_get_bool(value)) {
    gtk_widget_destroy(window);
  }
}

static gboolean close_timeout_cb(gpointer data) {
  GtkWidget* window = GTK_WIDGET(data);
  GtkApplication* application = gtk_window_get_application(GTK_WINDOW(window));
  if (application == nullptr) return G_SOURCE_REMOVE;
  MyApplication* self = MY_APPLICATION(application);
  self->close_timeout = 0;
  ++self->close_generation;  // A late reply must not close the window.
  g_cancellable_cancel(self->close_cancellable);
  g_clear_object(&self->close_cancellable);

  GtkWidget* dialog = gtk_message_dialog_new(
      GTK_WINDOW(window), GTK_DIALOG_MODAL, GTK_MESSAGE_WARNING,
      GTK_BUTTONS_NONE, "Notixer did not respond while saving.");
  gtk_message_dialog_format_secondary_text(
      GTK_MESSAGE_DIALOG(dialog),
      "Keep the window open to retry, or close it and lose unsaved changes.");
  gtk_dialog_add_button(GTK_DIALOG(dialog), "Keep Open", GTK_RESPONSE_CANCEL);
  gtk_dialog_add_button(GTK_DIALOG(dialog), "Close Anyway", GTK_RESPONSE_ACCEPT);
  gtk_dialog_set_default_response(GTK_DIALOG(dialog), GTK_RESPONSE_CANCEL);
  const gint answer = gtk_dialog_run(GTK_DIALOG(dialog));
  gtk_widget_destroy(dialog);
  self->close_pending = FALSE;
  if (answer == GTK_RESPONSE_ACCEPT) gtk_widget_destroy(window);
  return G_SOURCE_REMOVE;
}

static gboolean window_delete_cb(GtkWidget* window, GdkEvent*, gpointer data) {
  MyApplication* self = MY_APPLICATION(data);
  if (self->close_channel == nullptr) return FALSE;
  if (!self->close_pending) {
    self->close_pending = TRUE;
    self->close_cancellable = g_cancellable_new();
    auto* request = g_new0(CloseRequest, 1);
    g_weak_ref_init(&request->window, G_OBJECT(window));
    request->generation = ++self->close_generation;
    self->close_timeout = g_timeout_add_seconds_full(
        G_PRIORITY_DEFAULT, 10, close_timeout_cb, g_object_ref(window),
        g_object_unref);
    fl_method_channel_invoke_method(self->close_channel, "prepareClose", nullptr,
                                    self->close_cancellable, close_ready_cb,
                                    request);
  }
  return TRUE;
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  if (windows != nullptr) {
    gtk_window_present(GTK_WINDOW(windows->data));
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Notixer");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Notixer");
  }

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  g_autoptr(FlStandardMethodCodec) close_codec = fl_standard_method_codec_new();
  self->close_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "de.noter/files",
      FL_METHOD_CODEC(close_codec));
  g_signal_connect(window, "delete-event", G_CALLBACK(window_delete_cb), self);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  if (self->close_timeout != 0) {
    g_source_remove(self->close_timeout);
    self->close_timeout = 0;
  }
  if (self->close_cancellable != nullptr) {
    g_cancellable_cancel(self->close_cancellable);
    g_clear_object(&self->close_cancellable);
  }
  g_clear_object(&self->close_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_DEFAULT_FLAGS, nullptr));
}
