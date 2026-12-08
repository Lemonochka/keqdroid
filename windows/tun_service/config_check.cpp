#include "config_check.h"

#include <cstddef>
#include <initializer_list>
#include <unordered_set>

namespace {

struct Policy {
  // пусто: разделы верхнего уровня любые
  std::initializer_list<const char*> top_allowed;
  std::initializer_list<const char*> top_denied;
  std::initializer_list<const char*> denied_anywhere;
  bool xray_log;
  bool ascii_keys_only;
};

// разделы, которые пишут config_gen.dart и withXrayDesktopSession; custom_xray_config.dart режет до них же
const Policy kXray = {
    {"log", "inbounds", "outbounds", "routing", "dns", "policy", "stats",
     "metrics", "fakedns", "observatory", "burstobservatory", "version"},
    {},
    // script читает файл и гоняет Lua, webhook шлёт наружу, certificateFile/keyFile/masterKeyLog/xdrive/masquerade читают и пишут диск
    {"script", "webhook", "certificatefile", "keyfile", "masterkeylog",
     "xdrivesettings", "remotefolder", "masquerade", "reverse"},
    true,
    true,
};

// write-to-system переводит системные часы, сокеты API на диске ложатся по любому пути, iptables запускает внешние команды
const Policy kMihomo = {
    {},
    {"iptables", "tuic-server", "tunnels", "ss-config", "vmess-config",
     "external-ui", "external-ui-url", "external-ui-name",
     "external-doh-server", "geox-url", "external-controller-tls",
     "external-controller-cors"},
    {"write-to-system", "external-controller-unix", "external-controller-pipe",
     "masquerade"},
    false,
    false,
};

bool IsLoopbackListen(const std::string& v) {
  return v.empty() || v.rfind("127.0.0.1:", 0) == 0 ||
         v.rfind("[::1]:", 0) == 0;
}

bool IsSafeInboundListen(const std::string& v) {
  if (v.empty() || v == "localhost") return true;
  for (unsigned char c : v) {
    const bool ok = (c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') ||
                    (c >= 'a' && c <= 'f') || c == '.' || c == ':';
    if (!ok) return false;
  }
  return true;
}

class Scanner {
 public:
  Scanner(const std::string& text, const Policy& policy)
      : s_(text), policy_(policy) {}

  bool Check() {
    SkipSpace();
    if (Peek() != '{') return false;
    if (!Object(0, true)) return false;
    SkipSpace();
    if (has_external_controller_ && (!has_secret_ || invalid_secret_)) {
      return false;
    }
    return i_ == s_.size();
  }

 private:
  bool Object(int depth, bool top) {
    if (depth > 512 || !Consume('{')) return false;
    SkipSpace();
    if (Consume('}')) return true;
    std::unordered_set<std::string> seen;
    while (true) {
      std::string key;
      bool ascii = true;
      if (!String(&key, &ascii)) return false;
      if (!ascii && policy_.ascii_keys_only) return false;
      const std::string name = Lower(key);
      if (!RecordKey(&seen, key, name)) return false;
      if (Listed(policy_.denied_anywhere, name)) return false;
      if (top && Listed(policy_.top_denied, name)) return false;
      if (top && policy_.top_allowed.size() > 0 &&
          !Listed(policy_.top_allowed, name)) {
        return false;
      }
      SkipSpace();
      if (!Consume(':')) return false;
      SkipSpace();
      bool ok = false;
      if (top && policy_.xray_log && name == "log") {
        ok = LogValue(depth + 1);
      } else if (top && policy_.xray_log && name == "metrics") {
        ok = MetricsValue(depth + 1);
      } else if (top && policy_.xray_log && name == "inbounds") {
        ok = InboundsValue(depth + 1);
      } else if (top && !policy_.xray_log && name == "external-controller") {
        if (key != "external-controller") return false;
        ok = ExternalControllerValue();
      } else if (top && !policy_.xray_log && name == "secret") {
        if (key != "secret") return false;
        ok = SecretValue();
      } else if (top && !policy_.xray_log && name == "listeners") {
        ok = ListenersValue(depth + 1);
      } else if (top && !policy_.xray_log &&
                 (name == "rule-providers" || name == "proxy-providers")) {
        ok = ProvidersValue(depth + 1);
      } else {
        ok = Value(depth + 1, name == "remarks" || name == "ps");
      }
      if (!ok) return false;
      SkipSpace();
      if (Consume(',')) {
        SkipSpace();
        continue;
      }
      return Consume('}');
    }
  }

  // путь в access и error был бы файлом, который SYSTEM запишет где угодно
  bool LogValue(int depth) {
    if (Peek() != '{') return Value(depth);
    ++i_;
    SkipSpace();
    if (Consume('}')) return true;
    std::unordered_set<std::string> seen;
    while (true) {
      std::string key;
      bool ascii = true;
      if (!String(&key, &ascii) || !ascii) return false;
      const std::string name = Lower(key);
      if (!RecordKey(&seen, key, name)) return false;
      if (Listed(policy_.denied_anywhere, name)) return false;
      SkipSpace();
      if (!Consume(':')) return false;
      SkipSpace();
      if (name == "access" || name == "error") {
        if (Peek() == 'n') {
          if (!Literal("null")) return false;
        } else {
          std::string value;
          bool value_ascii = true;
          if (!String(&value, &value_ascii)) return false;
          if (!value.empty() && Lower(value) != "none") return false;
        }
      } else if (!Value(depth + 1, name == "remarks" || name == "ps")) {
        return false;
      }
      SkipSpace();
      if (Consume(',')) {
        SkipSpace();
        continue;
      }
      return Consume('}');
    }
  }

  // pprof в metrics слушает без пароля: в elevated-сессии разрешаем только loopback
  bool MetricsValue(int depth) {
    if (Peek() == 'n') return Literal("null");
    if (Peek() != '{') return false;
    ++i_;
    SkipSpace();
    if (Consume('}')) return true;
    std::unordered_set<std::string> seen;
    while (true) {
      std::string key;
      bool ascii = true;
      if (!String(&key, &ascii) || !ascii) return false;
      const std::string name = Lower(key);
      if (!RecordKey(&seen, key, name)) return false;
      if (Listed(policy_.denied_anywhere, name)) return false;
      SkipSpace();
      if (!Consume(':')) return false;
      SkipSpace();
      if (name == "listen") {
        if (Peek() == 'n') {
          if (!Literal("null")) return false;
        } else {
          std::string value;
          bool value_ascii = true;
          if (!String(&value, &value_ascii)) return false;
          if (!IsLoopbackListen(value)) {
            return false;
          }
        }
      } else if (!Value(depth + 1, name == "remarks" || name == "ps")) {
        return false;
      }
      SkipSpace();
      if (Consume(',')) {
        SkipSpace();
        continue;
      }
      return Consume('}');
    }
  }

  bool InboundsValue(int depth) {
    if (Peek() == 'n') return Literal("null");
    if (!Consume('[')) return false;
    SkipSpace();
    if (Consume(']')) return true;
    while (true) {
      if (!InboundObject(depth + 1)) return false;
      SkipSpace();
      if (Consume(',')) {
        SkipSpace();
        continue;
      }
      return Consume(']');
    }
  }

  bool InboundObject(int depth) {
    if (depth > 512 || !Consume('{')) return false;
    SkipSpace();
    if (Consume('}')) return true;
    std::unordered_set<std::string> seen;
    while (true) {
      std::string key;
      bool ascii = true;
      if (!String(&key, &ascii) || !ascii) return false;
      const std::string name = Lower(key);
      if (!RecordKey(&seen, key, name)) return false;
      if (Listed(policy_.denied_anywhere, name)) return false;
      SkipSpace();
      if (!Consume(':')) return false;
      SkipSpace();
      if (name == "listen") {
        if (Peek() == 'n') {
          if (!Literal("null")) return false;
        } else {
          std::string value;
          bool value_ascii = true;
          if (!String(&value, &value_ascii) || !value_ascii) return false;
          if (!IsSafeInboundListen(Lower(value))) return false;
        }
      } else if (!Value(depth + 1, name == "remarks" || name == "ps")) {
        return false;
      }
      SkipSpace();
      if (Consume(',')) {
        SkipSpace();
        continue;
      }
      return Consume('}');
    }
  }

  bool ExternalControllerValue() {
    if (Peek() == 'n') return Literal("null");
    std::string value;
    bool ascii = true;
    if (!String(&value, &ascii)) return false;
    if (!IsLoopbackListen(value)) return false;
    if (!value.empty()) has_external_controller_ = true;
    return true;
  }

  bool SecretValue() {
    if (Peek() == 'n') {
      invalid_secret_ = true;
      return Literal("null");
    }
    std::string value;
    bool ascii = true;
    if (!String(&value, &ascii)) return false;
    if (value.empty()) {
      invalid_secret_ = true;
    } else {
      has_secret_ = true;
    }
    return true;
  }

  bool ListenersValue(int depth) {
    if (Peek() == 'n') return Literal("null");
    if (!Consume('[')) return false;
    SkipSpace();
    if (Consume(']')) return true;
    while (true) {
      if (!ListenerObject(depth + 1)) return false;
      SkipSpace();
      if (Consume(',')) {
        SkipSpace();
        continue;
      }
      return Consume(']');
    }
  }

  bool ListenerObject(int depth) {
    if (depth > 512 || !Consume('{')) return false;
    SkipSpace();
    if (Consume('}')) return false;
    bool allowed_type = false;
    std::unordered_set<std::string> seen;
    while (true) {
      std::string key;
      bool ascii = true;
      if (!String(&key, &ascii)) return false;
      const std::string name = Lower(key);
      if (!RecordKey(&seen, key, name)) return false;
      if (Listed(policy_.denied_anywhere, name)) return false;
      SkipSpace();
      if (!Consume(':')) return false;
      SkipSpace();
      if (name == "type") {
        std::string value;
        bool value_ascii = true;
        if (!String(&value, &value_ascii)) return false;
        const std::string t = Lower(value);
        if (t != "socks" && t != "http" && t != "mixed") return false;
        allowed_type = true;
      } else if (!Value(depth + 1, name == "remarks" || name == "ps")) {
        return false;
      }
      SkipSpace();
      if (Consume(',')) {
        SkipSpace();
        continue;
      }
      return Consume('}') && allowed_type;
    }
  }

  bool ProvidersValue(int depth) {
    if (Peek() == 'n') return Literal("null");
    if (depth > 512 || !Consume('{')) return false;
    SkipSpace();
    if (Consume('}')) return true;
    std::unordered_set<std::string> seen;
    while (true) {
      std::string key;
      bool ascii = true;
      if (!String(&key, &ascii)) return false;
      const std::string name = Lower(key);
      if (!RecordKey(&seen, key, name)) return false;
      if (Listed(policy_.denied_anywhere, name)) return false;
      SkipSpace();
      if (!Consume(':')) return false;
      SkipSpace();
      if (!ProviderObject(depth + 1)) return false;
      SkipSpace();
      if (Consume(',')) {
        SkipSpace();
        continue;
      }
      return Consume('}');
    }
  }

  bool ProviderObject(int depth) {
    if (depth > 512 || !Consume('{')) return false;
    SkipSpace();
    if (Consume('}')) return true;
    std::unordered_set<std::string> seen;
    while (true) {
      std::string key;
      bool ascii = true;
      if (!String(&key, &ascii)) return false;
      const std::string name = Lower(key);
      if (!RecordKey(&seen, key, name)) return false;
      if (Listed(policy_.denied_anywhere, name) || name == "path") return false;
      SkipSpace();
      if (!Consume(':')) return false;
      SkipSpace();
      if (name == "type") {
        std::string value;
        bool value_ascii = true;
        if (!String(&value, &value_ascii)) return false;
        if (TrimSpace(Lower(value)) == "file") return false;
      } else if (!Value(depth + 1, name == "remarks" || name == "ps")) {
        return false;
      }
      SkipSpace();
      if (Consume(',')) {
        SkipSpace();
        continue;
      }
      return Consume('}');
    }
  }

  bool Value(int depth, bool allow_env = false) {
    if (depth > 512) return false;
    const char c = Peek();
    if (c == '{') return Object(depth, false);
    if (c == '[') {
      ++i_;
      SkipSpace();
      if (Consume(']')) return true;
      while (true) {
        if (!Value(depth + 1, false)) return false;
        SkipSpace();
        if (Consume(',')) {
          SkipSpace();
          continue;
        }
        return Consume(']');
      }
    }
    if (c == '"') {
      std::string str_val;
      bool ascii = true;
      if (!String(&str_val, &ascii)) return false;
      if (policy_.xray_log && !allow_env && HasXrayEnvReference(str_val)) {
        return false;
      }
      return true;
    }
    if (c == 't') return Literal("true");
    if (c == 'f') return Literal("false");
    if (c == 'n') return Literal("null");
    return Number();
  }

  bool String(std::string* out, bool* ascii) {
    if (!Consume('"')) return false;
    while (i_ < s_.size()) {
      const unsigned char c = static_cast<unsigned char>(s_[i_++]);
      if (c == '"') return true;
      if (c < 0x20) return false;
      if (c >= 0x80) {
        *ascii = false;
        out->push_back(static_cast<char>(c));
        continue;
      }
      if (c != '\\') {
        out->push_back(static_cast<char>(c));
        continue;
      }
      if (i_ >= s_.size()) return false;
      const char e = s_[i_++];
      switch (e) {
        case '"':
        case '\\':
        case '/':
          out->push_back(e);
          break;
        case 'b':
        case 'f':
        case 'n':
        case 'r':
        case 't':
          out->push_back(' ');
          break;
        case 'u': {
          unsigned code = 0;
          if (!ReadHex4(&code)) return false;
          if (code < 0x80) {
            if (code < 0x20) *ascii = false;
            out->push_back(static_cast<char>(code));
          } else {
            *ascii = false;
            if (code >= 0xD800 && code <= 0xDBFF) {
              if (i_ + 2 > s_.size() || s_[i_] != '\\' || s_[i_ + 1] != 'u') {
                return false;
              }
              i_ += 2;
              unsigned low = 0;
              if (!ReadHex4(&low) || low < 0xDC00 || low > 0xDFFF) {
                return false;
              }
              const unsigned cp =
                  0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
              out->push_back(static_cast<char>(0xF0 | (cp >> 18)));
              out->push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
              out->push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
              out->push_back(static_cast<char>(0x80 | (cp & 0x3F)));
            } else if (code >= 0xDC00 && code <= 0xDFFF) {
              return false;
            } else if (code < 0x800) {
              out->push_back(static_cast<char>(0xC0 | (code >> 6)));
              out->push_back(static_cast<char>(0x80 | (code & 0x3F)));
            } else {
              out->push_back(static_cast<char>(0xE0 | (code >> 12)));
              out->push_back(static_cast<char>(0x80 | ((code >> 6) & 0x3F)));
              out->push_back(static_cast<char>(0x80 | (code & 0x3F)));
            }
          }
          break;
        }
        default:
          return false;
      }
    }
    return false;
  }

  bool ReadHex4(unsigned* out) {
    if (i_ + 4 > s_.size()) return false;
    unsigned code = 0;
    for (int k = 0; k < 4; ++k) {
      const char h = s_[i_++];
      code <<= 4;
      if (h >= '0' && h <= '9') {
        code |= static_cast<unsigned>(h - '0');
      } else if (h >= 'a' && h <= 'f') {
        code |= static_cast<unsigned>(h - 'a' + 10);
      } else if (h >= 'A' && h <= 'F') {
        code |= static_cast<unsigned>(h - 'A' + 10);
      } else {
        return false;
      }
    }
    *out = code;
    return true;
  }

  bool RecordKey(std::unordered_set<std::string>* seen,
                 const std::string& key,
                 const std::string& lower_name) const {
    return seen->insert(policy_.xray_log ? lower_name : key).second;
  }

  bool Number() {
    if (i_ < s_.size() && s_[i_] == '-') ++i_;
    if (i_ >= s_.size()) return false;
    if (s_[i_] == '0') {
      ++i_;
    } else if (s_[i_] >= '1' && s_[i_] <= '9') {
      ++i_;
      while (i_ < s_.size() && s_[i_] >= '0' && s_[i_] <= '9') ++i_;
    } else {
      return false;
    }
    if (i_ < s_.size() && s_[i_] == '.') {
      ++i_;
      if (i_ >= s_.size() || s_[i_] < '0' || s_[i_] > '9') return false;
      ++i_;
      while (i_ < s_.size() && s_[i_] >= '0' && s_[i_] <= '9') ++i_;
    }
    if (i_ < s_.size() && (s_[i_] == 'e' || s_[i_] == 'E')) {
      ++i_;
      if (i_ < s_.size() && (s_[i_] == '+' || s_[i_] == '-')) ++i_;
      if (i_ >= s_.size() || s_[i_] < '0' || s_[i_] > '9') return false;
      ++i_;
      while (i_ < s_.size() && s_[i_] >= '0' && s_[i_] <= '9') ++i_;
    }
    if (i_ < s_.size()) {
      const char c = s_[i_];
      if ((c >= '0' && c <= '9') || c == '.' || c == 'e' || c == 'E' ||
          c == '+' || c == '-') {
        return false;
      }
    }
    return true;
  }

  bool Literal(const char* word) {
    for (const char* p = word; *p != '\0'; ++p) {
      if (i_ >= s_.size() || s_[i_] != *p) return false;
      ++i_;
    }
    return true;
  }

  // комментарии xray понимает, но генератор приложения их не пишет: с ними конфиг не пропускаем
  void SkipSpace() {
    while (i_ < s_.size()) {
      const char c = s_[i_];
      if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
        ++i_;
      } else {
        break;
      }
    }
  }

  bool Consume(char c) {
    if (i_ < s_.size() && s_[i_] == c) {
      ++i_;
      return true;
    }
    return false;
  }

  char Peek() const { return i_ < s_.size() ? s_[i_] : '\0'; }

  static bool Listed(std::initializer_list<const char*> list,
                     const std::string& name) {
    for (const char* item : list) {
      if (name == item) return true;
    }
    return false;
  }

  static std::string Lower(const std::string& v) {
    std::string out;
    out.reserve(v.size());
    for (std::size_t i = 0; i < v.size(); ++i) {
      const unsigned char c = static_cast<unsigned char>(v[i]);
      if (c >= 'A' && c <= 'Z') {
        out.push_back(static_cast<char>(c - 'A' + 'a'));
      } else if (c == 0xC5 && i + 1 < v.size() &&
                 static_cast<unsigned char>(v[i + 1]) == 0xBF) {
        out.push_back('s');
        ++i;
      } else if (c == 0xE2 && i + 2 < v.size() &&
                 static_cast<unsigned char>(v[i + 1]) == 0x84 &&
                 static_cast<unsigned char>(v[i + 2]) == 0xAA) {
        out.push_back('k');
        i += 2;
      } else {
        out.push_back(static_cast<char>(c));
      }
    }
    return out;
  }

  static bool HasXrayEnvReference(const std::string& v) {
    const std::string low = Lower(TrimSpace(v));
    std::size_t pos = 0;
    while ((pos = low.find("env:", pos)) != std::string::npos) {
      if (pos == 0) return true;
      const char prev = low[pos - 1];
      if (prev == ',' || prev == '-' || prev == ' ' || prev == '\t' ||
          prev == '\n' || prev == '\r') {
        return true;
      }
      pos += 4;
    }
    return false;
  }

  static std::string TrimSpace(const std::string& v) {
    std::size_t start = 0;
    while (start < v.size() &&
           (v[start] == ' ' || v[start] == '\t' || v[start] == '\n' ||
            v[start] == '\r')) {
      ++start;
    }
    std::size_t end = v.size();
    while (end > start &&
           (v[end - 1] == ' ' || v[end - 1] == '\t' || v[end - 1] == '\n' ||
            v[end - 1] == '\r')) {
      --end;
    }
    return v.substr(start, end - start);
  }

  const std::string& s_;
  const Policy& policy_;
  std::size_t i_ = 0;
  bool has_external_controller_ = false;
  bool has_secret_ = false;
  bool invalid_secret_ = false;
};

std::string WithoutBom(const std::string& json) {
  if (json.size() >= 3 && static_cast<unsigned char>(json[0]) == 0xEF &&
      static_cast<unsigned char>(json[1]) == 0xBB &&
      static_cast<unsigned char>(json[2]) == 0xBF) {
    return json.substr(3);
  }
  return json;
}

}  // namespace

bool XrayConfigIsSafe(const std::string& json) {
  const std::string body = WithoutBom(json);
  return Scanner(body, kXray).Check();
}

bool MihomoConfigIsSafe(const std::string& json) {
  const std::string body = WithoutBom(json);
  return Scanner(body, kMihomo).Check();
}
