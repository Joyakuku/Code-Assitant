#include <algorithm>
#include <napi/native_api.h>
#include <asset/asset_api.h>
#include <array>
#include <cstring>
#include <fstream>
#include <mutex>
#include <string>
static Asset_Attr Blob(uint32_t tag, uint8_t *data, size_t size) {
    Asset_Attr attr {}; attr.tag = tag; attr.value.blob = {static_cast<uint32_t>(size), data}; return attr;
}
static Asset_Attr Number(uint32_t tag, uint32_t value) {
    Asset_Attr attr {}; attr.tag = tag; attr.value.u32 = value; return attr;
}
static bool VaultKey(std::array<uint8_t, 32> &key, std::string alias) {
    Asset_Attr query[] = {Blob(ASSET_TAG_ALIAS, reinterpret_cast<uint8_t *>(alias.data()), alias.size()), Number(ASSET_TAG_RETURN_TYPE, ASSET_RETURN_ALL)};
    Asset_ResultSet result {};
    int status = OH_Asset_Query(query, 2, &result);
    if (status == ASSET_SUCCESS) {
        Asset_Attr *secret = result.count == 1 ? OH_Asset_ParseAttr(&result.results[0], ASSET_TAG_SECRET) : nullptr;
        bool valid = secret && secret->value.blob.size == key.size();
        if (valid) { memcpy(key.data(), secret->value.blob.data, key.size()); }
        OH_Asset_FreeResultSet(&result); return valid;
    }
    if (status != ASSET_NOT_FOUND) { return false; }
    std::ifstream random("/dev/urandom", std::ios::binary); random.read(reinterpret_cast<char *>(key.data()), key.size());
    if (!random) { return false; }
    Asset_Attr add[] = {query[0], Blob(ASSET_TAG_SECRET, key.data(), key.size()),
        Number(ASSET_TAG_ACCESSIBILITY, ASSET_ACCESSIBILITY_DEVICE_UNLOCKED),
        Number(ASSET_TAG_SYNC_TYPE, ASSET_SYNC_TYPE_NEVER), Number(ASSET_TAG_CONFLICT_RESOLUTION, ASSET_CONFLICT_THROW_ERROR)};
    return OH_Asset_Add(add, 5) == ASSET_SUCCESS;
}
static bool String(napi_env env, napi_value input, std::string &value, size_t limit) {
    napi_valuetype type; size_t size;
    if (napi_typeof(env, input, &type) != napi_ok || type != napi_string ||
        napi_get_value_string_utf8(env, input, nullptr, 0, &size) != napi_ok || size > limit) { return false; }
    value.resize(size + 1); size_t copied;
    if (napi_get_value_string_utf8(env, input, value.data(), value.size(), &copied) != napi_ok) { return false; }
    value.resize(copied); return value.find('\0') == std::string::npos;
}
#include "private_net.h"
#include "window_player.h"
static napi_value Initialize(napi_env env, napi_value exports) {
    napi_property_descriptor methods[] = {
        {"windowPlayer", nullptr, viewing::control, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"waitPhase", nullptr, WaitPhase, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"privateNet", nullptr, PrivateNet, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods); return exports;
}
static napi_module module = {1, 0, nullptr, Initialize, "bridge_cloud", nullptr, {0}};
extern "C" __attribute__((constructor)) void RegisterBridgeCloud() { napi_module_register(&module); }
