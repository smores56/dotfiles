#include <nlohmann/json.hpp>

#include <array>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <string_view>

#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

namespace {
  using json = nlohmann::json;

  int fail(const std::string& message) {
    std::fprintf(stderr, "umbriel-focus-or-tab: %s\n", message.c_str());
    return 1;
  }

  std::string socketPath() {
    if (const char* path = std::getenv("UMBRIEL_SOCKET"); path != nullptr && *path != '\0') {
      return path;
    }
    const char* runtime = std::getenv("XDG_RUNTIME_DIR");
    const char* display = std::getenv("WAYLAND_DISPLAY");
    return runtime != nullptr && display != nullptr
        ? std::string(runtime) + "/umbriel-" + display + ".sock"
        : std::string{};
  }

  // Returns the reply line, or an empty string on I/O failure.
  std::string exchange(int fd, const json& request) {
    const std::string payload = request.dump() + "\n";
    if (send(fd, payload.data(), payload.size(), MSG_NOSIGNAL) != static_cast<ssize_t>(payload.size())) {
      return {};
    }
    std::string line;
    std::array<char, 4096> chunk{};
    while (line.find('\n') == std::string::npos) {
      const ssize_t received = recv(fd, chunk.data(), chunk.size(), 0);
      if (received <= 0 || line.size() + static_cast<size_t>(received) > (1U << 20)) {
        return {};
      }
      line.append(chunk.data(), static_cast<size_t>(received));
    }
    return line;
  }

  int run(std::string_view direction) {
    const bool left = direction == "left";
    const std::string path = socketPath();
    if (path.empty()) {
      return fail("UMBRIEL_SOCKET, XDG_RUNTIME_DIR and WAYLAND_DISPLAY are not set");
    }
    if (path.size() >= sizeof(sockaddr_un::sun_path)) {
      return fail("the socket path is too long: " + path);
    }
    const int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) {
      return fail(std::string("socket: ") + std::strerror(errno));
    }
    const auto finish = [fd](int code) { close(fd); return code; };
    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    std::memcpy(addr.sun_path, path.data(), path.size());
    if (connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) < 0) {
      const std::string reason = std::strerror(errno);
      return finish(fail("connect " + path + ": " + reason));
    }

    const std::string reply = exchange(fd, {{"cmd", "windows"}});
    if (reply.empty()) {
      return finish(fail("the windows query failed on " + path));
    }
    const json windows = json::parse(reply, nullptr, false);
    if (windows.is_discarded() || !windows.contains("ok") || !windows["ok"].is_array()) {
      return finish(fail("the windows reply is not a window listing"));
    }
    // `active` is the seat focus; `focused` is the workspace's remembered
    // focus when no window holds the seat. The native actions use the same
    // order, so a miss here must fall through rather than pick another window.
    const json* focused = nullptr;
    for (const auto& window : windows["ok"]) {
      if (window.value("active", false)) {
        focused = &window;
        break;
      }
    }
    if (focused == nullptr) {
      for (const auto& window : windows["ok"]) {
        if (window.value("focused", false)) {
          focused = &window;
          break;
        }
      }
    }
    if (focused == nullptr) {
      return finish(0);
    }

    const std::string column = left ? "window-focus-or-output-left" : "window-focus-or-output-right";
    std::string action = column;
    if (focused->value("tabbed", false) && focused->value("column", -1) >= 0) {
      const int index = focused->value("tab_index", -1);
      int tabs = 0;
      for (const auto& window : windows["ok"]) {
        if (window.value("tabbed", false)
            && window.value("workspace", "") == focused->value("workspace", "")
            && window.value("column", -1) == focused->value("column", -1)) {
          ++tabs;
        }
      }
      if ((left && index > 0) || (!left && index + 1 < tabs)) {
        action = left ? "column-focus-tab-previous" : "column-focus-tab-next";
      }
    }

    if (exchange(fd, {{"cmd", "action"}, {"action", action}}).empty()) {
      return finish(fail("the action request failed"));
    }
    return finish(0);
  }
} // namespace

int main(int argc, char** argv) {
  if (argc != 2 || (std::strcmp(argv[1], "left") != 0 && std::strcmp(argv[1], "right") != 0)) {
    std::fputs("usage: umbriel-focus-or-tab <left|right>\n", stderr);
    return 2;
  }
  return run(argv[1]);
}
