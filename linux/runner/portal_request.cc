#include "portal_request.h"

namespace keqdroid_portal {

namespace {

// Registry требует валидный D-Bus application id с точкой и сверяет его с com.keqdroid.keqdroid.desktop
constexpr char kAppId[] = APPLICATION_ID;

GDBusConnection* g_bus = nullptr;
bool g_bus_tried = false;
guint g_token_counter = 0;

// путь Request по спецификации: подписаться на Response надо до вызова, иначе ответ может прийти раньше
std::string RequestPath(const std::string& token) {
  const gchar* unique = g_dbus_connection_get_unique_name(g_bus);
  if (unique == nullptr || unique[0] == '\0') {
    return std::string(kPath) + "/request/unknown/" + token;
  }
  std::string sender = unique[0] == ':' ? unique + 1 : unique;
  for (auto& c : sender) {
    if (c == '.') c = '_';
  }
  return std::string(kPath) + "/request/" + sender + "/" + token;
}

struct Pending {
  std::string request_path;
  guint subscription = 0;
  GCancellable* cancellable = nullptr;
  gulong cancel_handler = 0;
  bool answered = false;
  bool call_done = false;
  Done done;

  ~Pending() {
    if (cancellable != nullptr) {
      if (cancel_handler != 0) {
        g_signal_handler_disconnect(cancellable, cancel_handler);
      }
      g_object_unref(cancellable);
    }
  }
};

void Release(Pending* pending) {
  if (pending->answered && pending->call_done) delete pending;
}

void OnCancelled(GCancellable*, gpointer user_data) {
  auto* pending = static_cast<Pending*>(user_data);
  if (pending->answered) return;
  pending->answered = true;
  if (pending->subscription != 0 && g_bus != nullptr) {
    g_dbus_connection_signal_unsubscribe(g_bus, pending->subscription);
    pending->subscription = 0;
  }
  if (pending->call_done && g_bus != nullptr &&
      !pending->request_path.empty()) {
    g_dbus_connection_call(g_bus, kBus, pending->request_path.c_str(),
                           "org.freedesktop.portal.Request", "Close", nullptr,
                           nullptr, G_DBUS_CALL_FLAGS_NONE, -1, nullptr,
                           nullptr, nullptr);
  }
  Release(pending);
}

void OnResponse(GDBusConnection* connection, const gchar*, const gchar*,
                const gchar*, const gchar*, GVariant* parameters,
                gpointer user_data) {
  auto* pending = static_cast<Pending*>(user_data);
  if (pending->answered) return;
  pending->answered = true;
  if (pending->subscription != 0) {
    g_dbus_connection_signal_unsubscribe(connection, pending->subscription);
    pending->subscription = 0;
  }
  guint response = 2;
  g_autoptr(GVariant) results = nullptr;
  g_variant_get(parameters, "(u@a{sv})", &response, &results);
  Done done = std::move(pending->done);
  Release(pending);
  done(response, results);
}

void OnCallFinished(GObject* source, GAsyncResult* result,
                    gpointer user_data) {
  auto* pending = static_cast<Pending*>(user_data);
  GDBusConnection* connection = G_DBUS_CONNECTION(source);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply =
      g_dbus_connection_call_finish(connection, result, &error);
  pending->call_done = true;
  if (reply == nullptr) {
    if (!pending->answered) {
      pending->answered = true;
      if (pending->subscription != 0) {
        g_dbus_connection_signal_unsubscribe(connection, pending->subscription);
        pending->subscription = 0;
      }
      if (!g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED)) {
        g_warning("Portal call failed (%s)", error->message);
        Done done = std::move(pending->done);
        Release(pending);
        done(2, nullptr);
        return;
      }
    }
    Release(pending);
    return;
  }
  if (!pending->answered) {
    const gchar* actual_path = nullptr;
    g_variant_get(reply, "(&o)", &actual_path);
    if (actual_path != nullptr && actual_path[0] != '\0' &&
        pending->request_path != actual_path) {
      if (pending->subscription != 0) {
        g_dbus_connection_signal_unsubscribe(connection, pending->subscription);
      }
      pending->request_path = actual_path;
      pending->subscription = g_dbus_connection_signal_subscribe(
          connection, kBus, "org.freedesktop.portal.Request", "Response",
          pending->request_path.c_str(), nullptr,
          G_DBUS_SIGNAL_FLAGS_NO_MATCH_RULE, OnResponse, pending, nullptr);
    }
  }
  Release(pending);
}

}  // namespace

GVariant* EmptyVardict() {
  return g_variant_new_array(G_VARIANT_TYPE("{sv}"), nullptr, 0);
}

GDBusConnection* Bus() {
  if (g_bus_tried) return g_bus;
  g_bus_tried = true;
  g_autoptr(GError) error = nullptr;
  g_autofree gchar* address =
      g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (address == nullptr) return nullptr;
  g_bus = g_dbus_connection_new_for_address_sync(
      address,
      static_cast<GDBusConnectionFlags>(
          G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT |
          G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION),
      nullptr, nullptr, &error);
  if (g_bus == nullptr) {
    g_warning("Portal: no session bus (%s)", error->message);
    return nullptr;
  }
  // портал до 1.19 Registry не знает, тогда id берётся из cgroup запуска
  g_autoptr(GError) register_error = nullptr;
  g_autoptr(GVariant) registered = g_dbus_connection_call_sync(
      g_bus, kBus, kPath, "org.freedesktop.host.portal.Registry", "Register",
      g_variant_new("(s@a{sv})", kAppId, EmptyVardict()), nullptr,
      G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, &register_error);
  if (registered == nullptr) {
    g_message("Portal: registry unavailable (%s)", register_error->message);
  }
  return g_bus;
}

bool HasInterface(const char* interface_name) {
  GDBusConnection* bus = Bus();
  if (bus == nullptr) return false;
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) version = g_dbus_connection_call_sync(
      bus, kBus, kPath, "org.freedesktop.DBus.Properties", "Get",
      g_variant_new("(ss)", interface_name, "version"), G_VARIANT_TYPE("(v)"),
      G_DBUS_CALL_FLAGS_NONE, 1000, nullptr, &error);
  if (version == nullptr) {
    g_message("Portal has no %s (%s)", interface_name, error->message);
    return false;
  }
  return true;
}

std::string NextToken() {
  return "keqdroid" + std::to_string(++g_token_counter);
}

void Call(const char* interface_name, const char* method, GVariant* parameters,
          const std::string& token, GCancellable* cancellable, Done done) {
  if (cancellable != nullptr && g_cancellable_is_cancelled(cancellable)) {
    g_variant_unref(g_variant_ref_sink(parameters));
    return;
  }
  GDBusConnection* bus = Bus();
  if (bus == nullptr) {
    g_variant_unref(g_variant_ref_sink(parameters));
    done(2, nullptr);
    return;
  }
  auto* pending = new Pending();
  pending->request_path = RequestPath(token);
  pending->done = std::move(done);
  // как в libportal: Response приходит адресно, правило совпадения на шине не нужно
  pending->subscription = g_dbus_connection_signal_subscribe(
      bus, kBus, "org.freedesktop.portal.Request", "Response",
      pending->request_path.c_str(), nullptr, G_DBUS_SIGNAL_FLAGS_NO_MATCH_RULE,
      OnResponse, pending, nullptr);
  if (cancellable != nullptr) {
    pending->cancellable = G_CANCELLABLE(g_object_ref(cancellable));
    pending->cancel_handler = g_signal_connect(
        cancellable, "cancelled", G_CALLBACK(OnCancelled), pending);
  }
  g_dbus_connection_call(bus, kBus, kPath, interface_name, method, parameters,
                         G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, -1,
                         cancellable, OnCallFinished, pending);
}

void Call(const char* interface_name, const char* method, GVariant* parameters,
          const std::string& token, Done done) {
  Call(interface_name, method, parameters, token, nullptr, std::move(done));
}

}  // namespace keqdroid_portal
