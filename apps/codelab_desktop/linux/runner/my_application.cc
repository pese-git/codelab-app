#include "my_application.h"

#ifndef NDEBUG
#include <algorithm>
#include <cmath>
#endif

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
#ifndef NDEBUG
  // Канал e2e-тестов; только debug, см. e2e_window_method_call_cb.
  FlMethodChannel* e2e_window_channel;
  // Вид окна без ссылки: weak pointer обнуляет поле, когда вид уничтожен
  // раньше канала (канал живёт в `self` и может пережить окно).
  FlView* e2e_view;
#endif
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

#ifndef NDEBUG
// Верхняя граница размера из канала: запас над любым экраном и ниже предела
// X11 (32767), чтобы мусорное значение не дошло до gtk_window_resize.
static const double kE2eMaxContentSize = 16384.0;

// Читает из аргументов канала положительное конечное число `key`. Возвращает
// nullptr при успехе, иначе сообщение для ответа `bad-args` (его освобождает
// вызывающий). Тип строго FL_VALUE_TYPE_FLOAT: Dart `double` кодируется так,
// а целое означало бы ошибку обвязки теста.
static gchar* e2e_read_dimension(FlValue* args, const gchar* key,
                                 double* out) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return g_strdup("arguments must be a map");
  }
  FlValue* value = fl_value_lookup_string(args, key);
  if (value == nullptr) {
    return g_strdup_printf("missing key '%s'", key);
  }
  if (fl_value_get_type(value) != FL_VALUE_TYPE_FLOAT) {
    return g_strdup_printf("'%s' must be a double", key);
  }
  const double number = fl_value_get_float(value);
  if (!std::isfinite(number) || number <= 0.0 ||
      number > kE2eMaxContentSize) {
    return g_strdup_printf("'%s' must be in (0, %.0f]", key,
                           kE2eMaxContentSize);
  }
  *out = number;
  return nullptr;
}

// Канал, которым e2e-тесты задают настоящий размер окна.
//
// Почему: тестам нужна широкая раскладка (сайдбар и док колонками), а окно
// по умолчанию (1280x720, gtk_window_set_default_size) ниже нужных 900, и
// подмена `physicalSize` вида в Dart расходится с поверхностью окна. Без
// канала каждый тест падает в `setUp` с `MissingPluginException`
// (change `add-linux-e2e-ci`, D4).
//
// Для чего: `integration_test/flutter_test_config.dart` перед каждым тестом
// вызывает `setContentSize`; окно меняет размер, а Flutter получает новые
// метрики обычным путём. Это Linux-пара реализаций
// `macos/Runner/MainFlutterWindow.swift` и `windows/runner/flutter_window.cpp`.
//
// Как использовать: только debug-сборка (`#ifndef NDEBUG`: CMake задаёт
// NDEBUG во всех конфигурациях, кроме Debug); в release канала нет. Этот
// обработчик и регистрация канала держатся под одним условием, иначе в
// release останется неиспользуемая static-функция, а `-Wunused-function`
// под `-Werror` сломает сборку. Аргументы — `{"width": double, "height":
// double}` в логических пикселях области вида (не окна). Другой метод —
// `not implemented`. Неверные аргументы (не карта, нет ключа, не double, не
// конечное, не больше нуля, больше 16384) — ошибка `bad-args` без изменения
// окна: в отличие от двух других раннеров, где это `not implemented`,
// «not implemented» в журнале читается как «канала нет», а `bad-args`
// называет обвязку теста. Ответ — `success` сразу; ожидание метрик остаётся
// в тесте (5 с).
//
// Поправка к размеру окна: окно показано — разница выделений окна и вида
// (заголовок GtkHeaderBar под GNOME входит в окно); не показано (раннер
// показывает его по первому кадру, а setUp первого теста может прийти
// раньше, выделения ещё нет) — `dw = 0`, `dh` — естественная высота
// заголовка-виджета или 0 без него. Под Xvfb без оконного менеджера
// заголовка-виджета нет, поправка нулевая.
// Диагностика прогона 47622904979 (окно остаётся 1280x720): строка с
// размерами окна и вида, чтобы причину было видно в журнале CI. Временная,
// убрать после разбора (add-linux-e2e-ci, 5.1).
static gchar* e2e_describe_window(FlView* view) {
  GtkWidget* toplevel = gtk_widget_get_toplevel(GTK_WIDGET(view));
  GtkAllocation window_area = {0, 0, 0, 0};
  GtkAllocation view_area = {0, 0, 0, 0};
  gtk_widget_get_allocation(toplevel, &window_area);
  gtk_widget_get_allocation(GTK_WIDGET(view), &view_area);
  gint cur_w = 0;
  gint cur_h = 0;
  gboolean resizable = FALSE;
  if (GTK_IS_WINDOW(toplevel)) {
    gtk_window_get_size(GTK_WINDOW(toplevel), &cur_w, &cur_h);
    resizable = gtk_window_get_resizable(GTK_WINDOW(toplevel));
  }
  return g_strdup_printf(
      "mapped=%d realized=%d resizable=%d window_alloc=%dx%d "
      "gtk_window_size=%dx%d view_alloc=%dx%d",
      gtk_widget_get_mapped(toplevel), gtk_widget_get_realized(toplevel),
      resizable, window_area.width, window_area.height, cur_w, cur_h,
      view_area.width, view_area.height);
}

static void e2e_window_method_call_cb(FlMethodChannel* channel,
                                      FlMethodCall* method_call,
                                      gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  FlView* view = self->e2e_view;
  g_autoptr(FlMethodResponse) response = nullptr;

  if (view == nullptr) {
    // Вид уже уничтожен: к окну не обращаемся (нет, что менять).
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  } else if (g_strcmp0(fl_method_call_get_name(method_call),
                       "describeWindow") == 0) {
    g_autofree gchar* text = e2e_describe_window(view);
    g_autoptr(FlValue) result = fl_value_new_string(text);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (g_strcmp0(fl_method_call_get_name(method_call), "setContentSize") != 0) {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  } else {
    FlValue* args = fl_method_call_get_args(method_call);
    double width = 0.0;
    double height = 0.0;
    g_autofree gchar* problem = e2e_read_dimension(args, "width", &width);
    if (problem == nullptr) {
      problem = e2e_read_dimension(args, "height", &height);
    }
    GtkWidget* toplevel = gtk_widget_get_toplevel(GTK_WIDGET(view));
    if (problem == nullptr && !GTK_IS_WINDOW(toplevel)) {
      problem = g_strdup("view is not inside a window");
    }
    if (problem != nullptr) {
      response = FL_METHOD_RESPONSE(
          fl_method_error_response_new("bad-args", problem, nullptr));
    } else {
      GtkWindow* window = GTK_WINDOW(toplevel);
      gint dw = 0;
      gint dh = 0;
      if (gtk_widget_get_mapped(toplevel)) {
        GtkAllocation window_area;
        GtkAllocation view_area;
        gtk_widget_get_allocation(toplevel, &window_area);
        gtk_widget_get_allocation(GTK_WIDGET(view), &view_area);
        dw = window_area.width - view_area.width;
        dh = window_area.height - view_area.height;
      } else {
        GtkWidget* titlebar = gtk_window_get_titlebar(window);
        if (titlebar != nullptr) {
          gtk_widget_get_preferred_height(titlebar, nullptr, &dh);
        }
      }
      // lround после проверки диапазона: приведение double к gint без неё —
      // неопределённое поведение, а усечение 1439.999 дало бы 1439 и
      // падение «too small».
      const gint content_width = static_cast<gint>(std::lround(width));
      const gint content_height = static_cast<gint>(std::lround(height));
      g_autofree gchar* before = e2e_describe_window(view);
      gtk_window_resize(window, std::max(1, content_width + dw),
                        std::max(1, content_height + dh));
      g_message("e2e setContentSize %dx%d dw=%d dh=%d before: %s",
                content_width, content_height, dw, dh, before);
      // Прогон 47665469209: до первого кадра окно не показано
      // (mapped=0), gtk_window_size уже верный, но размеры окна и вида не
      // выделены (1280x720), и Flutter не получает новых метрик. Раннер
      // показывает окно только по первому кадру, а тест просит размер до
      // него, поэтому здесь окно показывается принудительно: размер
      // распределяется, метрики вида обновляются. Только debug.
      if (!gtk_widget_get_mapped(toplevel)) {
        gtk_widget_show(toplevel);
      }
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  }

  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(method_call, response, &error)) {
    g_warning("Failed to send e2e window channel response: %s",
              error->message);
  }
}

// Создаёт канал `codelab/e2e_window` на движке вида. Канал живёт в `self` и
// освобождается в dispose; он может пережить окно (не переживает только
// движок), поэтому `view` не удерживается, а отслеживается weak pointer'ом:
// после уничтожения вида обработчик отвечает `not implemented`.
static void register_e2e_window_channel(MyApplication* self, FlView* view) {
  g_clear_object(&self->e2e_window_channel);
  if (self->e2e_view != nullptr) {
    g_object_remove_weak_pointer(G_OBJECT(self->e2e_view),
                                 reinterpret_cast<gpointer*>(&self->e2e_view));
  }
  self->e2e_view = view;
  g_object_add_weak_pointer(G_OBJECT(view),
                            reinterpret_cast<gpointer*>(&self->e2e_view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->e2e_window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "codelab/e2e_window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->e2e_window_channel, e2e_window_method_call_cb, self, nullptr);
}
#endif

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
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
    gtk_header_bar_set_title(header_bar, "codelab_desktop");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "codelab_desktop");
  }

  gtk_window_set_default_size(window, 1280, 720);

  // Иконка окна из бандла: пакетная установка ещё не настроена, поэтому
  // поиск по имени в теме иконок (`codelab`) иконку не найдёт. Путь
  // считается от исполняемого файла, как у остальных данных бандла.
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  if (exe != nullptr) {
    g_autofree gchar* dir = g_path_get_dirname(exe);
    g_autofree gchar* icon = g_build_filename(
        dir, "data", "icons", "hicolor", "256x256", "apps", "codelab.png",
        nullptr);
    gtk_window_set_icon_from_file(window, icon, nullptr);
  }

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
#ifndef NDEBUG
  register_e2e_window_channel(self, view);
#endif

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
#ifndef NDEBUG
  g_clear_object(&self->e2e_window_channel);
  if (self->e2e_view != nullptr) {
    g_object_remove_weak_pointer(G_OBJECT(self->e2e_view),
                                 reinterpret_cast<gpointer*>(&self->e2e_view));
    self->e2e_view = nullptr;
  }
#endif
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
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
