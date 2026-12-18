#pragma once
#include <dlfcn.h>
#include <cstdlib>

// Do not initialize the Go runtime on normal desktop or cloud connections.
static napi_value PrivateNet(napi_env env, napi_callback_info info) {
    size_t count = 1;
    napi_value arg, result;
    std::string command, reply = "failed";
    napi_get_cb_info(env, info, &count, &arg, nullptr, nullptr);
    if (count != 1 || !String(env, arg, command, 4096)) {
        napi_throw_type_error(env, nullptr, "Invalid private network operation");
        return nullptr;
    }
    static void *library = dlopen("libbridge_tsnet.so", RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        reply = "unavailable";
    } else {
        static auto input = reinterpret_cast<char *(*)(const char *)>(dlsym(library, "BridgeInput"));
        static auto start = reinterpret_cast<int (*)(const char *, uint8_t *)>(dlsym(library, "BridgeStart"));
        static auto forget = reinterpret_cast<int (*)(const char *)>(dlsym(library, "BridgeForget"));
        static auto stop = reinterpret_cast<void (*)()>(dlsym(library, "BridgeStop"));
        static auto suspendNode = reinterpret_cast<int (*)()>(dlsym(library, "BridgeSuspend"));
        static auto resumeNode = reinterpret_cast<int (*)(const char *)>(dlsym(library, "BridgeResume"));
        static auto status = reinterpret_cast<char *(*)(int)>(dlsym(library, "BridgeStatus"));
        if (start && stop && status) {
            if (command.rfind("input|", 0) == 0 && input) {
                char *value = input(command.c_str() + 6);
                if (value) { reply = value; free(value); }
            } else if (command == "stop") {
                stop();
                reply = "closing";
            } else if (command == "suspend" && suspendNode && resumeNode) {
                if (suspendNode()) { reply = "parked"; }
            } else if (command.rfind("resume|", 0) == 0 && resumeNode) {
                if (resumeNode(command.c_str() + 7)) { reply = "resuming"; }
            } else if (command == "status" || command == "login") {
                char *value = status(command == "login");
                if (value) { reply = value; free(value); }
            } else if (forget && command.rfind("forget|/", 0) == 0) {
                if (forget(command.c_str() + 7)) { reply = "forgotten"; }
            } else if (!command.empty() && command.front() == '/') {
                std::array<uint8_t, 32> key {};
                if (!VaultKey(key, "bridge-tsnet-key-v1")) { reply = "storage"; }
                else if (start(command.c_str(), key.data())) { reply = "starting"; }
                volatile uint8_t *secret = key.data();
                for (size_t i = 0; i < key.size(); ++i) { secret[i] = 0; }
            }
        }
    }
    napi_create_string_utf8(env, reply.data(), reply.size(), &result);
    return result;
}
