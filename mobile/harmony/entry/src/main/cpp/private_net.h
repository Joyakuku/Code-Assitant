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
        // A recovery request is bound to the exact failed start, never a caller-supplied path.
        static std::mutex identityLock;
        static std::string identityPath;
        static struct stat identityInfo {};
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
            } else if (command.rfind("backup|", 0) == 0) {
                std::lock_guard<std::mutex> lock(identityLock);
                auto revision = reinterpret_cast<long long (*)()>(dlsym(library, "BridgePhaseRevision"));
                char *phase = status(0);
                const bool failed = phase && std::strcmp(phase, "storage") == 0;
                free(phase);
                struct stat current {};
                if (failed && revision && command == "backup|" + std::to_string(revision()) &&
                    !identityPath.empty() && lstat(identityPath.c_str(), &current) == 0 &&
                    S_ISREG(current.st_mode) && current.st_size > 0 && current.st_nlink == 1 &&
                    current.st_dev == identityInfo.st_dev && current.st_ino == identityInfo.st_ino &&
                    current.st_size == identityInfo.st_size && current.st_mtim.tv_sec == identityInfo.st_mtim.tv_sec &&
                    current.st_mtim.tv_nsec == identityInfo.st_mtim.tv_nsec) {
                    const std::string backup = identityPath + ".backup";
                    if (renameat2(AT_FDCWD, identityPath.c_str(), AT_FDCWD, backup.c_str(), RENAME_NOREPLACE) == 0) {
                        identityPath.clear();
                        reply = "retained";
                    } else {
                        reply = errno == EEXIST ? "exists" : "failed";
                    }
                }
            } else if (forget && command.rfind("forget|/", 0) == 0) {
                std::lock_guard<std::mutex> lock(identityLock);
                if (forget(command.c_str() + 7)) { identityPath.clear(); reply = "forgotten"; }
            } else if (!command.empty() && command.front() == '/') {
                std::array<uint8_t, 32> key {};
                std::lock_guard<std::mutex> lock(identityLock);
                const std::string path = command.substr(0, command.find('|')) + "/private-net/identity.bin";
                struct stat info {};
                reply = VaultKey(key, path, info);
                if (reply.empty()) {
                    reply = start(command.c_str(), key.data()) ? "starting" : "failed";
                    if (reply == "starting") { identityPath = path; identityInfo = info; }
                }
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
