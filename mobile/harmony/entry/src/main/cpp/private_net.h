#pragma once
#include <dlfcn.h>
#include <cstdlib>

static void *PrivateLibrary() {
    static void *library = dlopen("libbridge_tsnet.so", RTLD_NOW | RTLD_LOCAL);
    return library;
}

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
    auto library = PrivateLibrary();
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
            if (command == "revision") {
                static auto revision = reinterpret_cast<long long (*)()>(dlsym(library, "BridgePhaseRevision"));
                if (revision && dlsym(library, "BridgeWaitPhase")) reply = std::to_string(revision());
            } else if (command.rfind("input|", 0) == 0 && input) {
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
                reply = VaultKey(key, command.substr(0, command.find('|')));
                if (reply.empty()) { reply = start(command.c_str(), key.data()) ? "starting" : "failed"; }
                volatile uint8_t *secret = key.data();
                for (size_t i = 0; i < key.size(); ++i) { secret[i] = 0; }
            }
        }
    }
    napi_create_string_utf8(env, reply.data(), reply.size(), &result);
    return result;
}

// A revision is a wakeup hint only. Suspend and stop both advance it in Go.
// Never run a blocking Go wait on the ArkUI thread.
struct PhaseWait {
    napi_async_work work = nullptr;
    napi_deferred result = nullptr;
    int64_t revision = 0;
    int32_t millis = 0;
    void (*wait)(long long, int) = nullptr;
};

static napi_value WaitPhase(napi_env env, napi_callback_info info) {
    napi_value args[2], promise, name;
    size_t count = 2;
    PhaseWait request;
    if (napi_get_cb_info(env, info, &count, args, nullptr, nullptr) != napi_ok || count != 2 ||
        napi_get_value_int64(env, args[0], &request.revision) != napi_ok || request.revision < 0 ||
        napi_get_value_int32(env, args[1], &request.millis) != napi_ok || request.millis < 1 || request.millis > 1000) {
        napi_throw_type_error(env, nullptr, "Invalid phase wait");
        return nullptr;
    }
    auto library = PrivateLibrary();
    if (library) request.wait = reinterpret_cast<void (*)(long long, int)>(dlsym(library, "BridgeWaitPhase"));
    if (!request.wait || napi_create_string_utf8(env, "nodePhase", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_promise(env, &request.result, &promise) != napi_ok) {
        napi_throw_error(env, nullptr, "Phase wait unavailable");
        return nullptr;
    }
    auto *job = new PhaseWait(request);
    auto run = [](napi_env, void *data) {
        auto *j = static_cast<PhaseWait *>(data);
        j->wait(j->revision, j->millis);
    };
    auto finish = [](napi_env env, napi_status status, void *data) {
        auto *j = static_cast<PhaseWait *>(data);
        napi_value none;
        napi_get_undefined(env, &none);
        if (status == napi_ok) napi_resolve_deferred(env, j->result, none);
        else napi_reject_deferred(env, j->result, none);
        if (j->work) napi_delete_async_work(env, j->work);
        delete j;
    };
    if (napi_create_async_work(env, nullptr, name, run, finish, job, &job->work) != napi_ok ||
        napi_queue_async_work(env, job->work) != napi_ok) {
        finish(env, napi_generic_failure, job);
    }
    return promise;
}
