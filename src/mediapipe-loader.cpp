#include "mediapipe-loader.hpp"

#include <cstdlib>
#include <filesystem>
#include <string>

#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#endif

namespace {
#ifdef _WIN32
std::string windows_error_message(DWORD code)
{
    wchar_t *wide = nullptr;
    const DWORD length = FormatMessageW(
        FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
            FORMAT_MESSAGE_IGNORE_INSERTS,
        nullptr, code, 0, reinterpret_cast<wchar_t *>(&wide), 0, nullptr);
    if (!length || !wide)
        return "Windows loader error " + std::to_string(code);

    const int utf8_length = WideCharToMultiByte(
        CP_UTF8, 0, wide, static_cast<int>(length), nullptr, 0, nullptr,
        nullptr);
    std::string message(static_cast<size_t>(utf8_length), '\0');
    if (utf8_length > 0) {
        WideCharToMultiByte(CP_UTF8, 0, wide, static_cast<int>(length),
                            message.data(), utf8_length, nullptr, nullptr);
    }
    LocalFree(wide);
    while (!message.empty() &&
           (message.back() == '\r' || message.back() == '\n' ||
            message.back() == ' ')) {
        message.pop_back();
    }
    return message;
}

template<typename T> T symbol(void *library, const char *name)
{
    return reinterpret_cast<T>(
        GetProcAddress(static_cast<HMODULE>(library), name));
}
#else
template<typename T> T symbol(void *library, const char *name)
{
    return reinterpret_cast<T>(dlsym(library, name));
}
#endif
}

MediaPipeLoader::~MediaPipeLoader()
{
    unload();
}

bool MediaPipeLoader::load(const std::string &library_path,
                           const std::string &resource_root,
                           const std::string &graph_path,
                           track_mp_delegate delegate)
{
    unload();
    error_.clear();

    const char *override_path = std::getenv("TRACK_MEDIAPIPE_BRIDGE");
    const std::string selected_library =
        override_path && *override_path ? override_path : library_path;

#ifdef _WIN32
    std::error_code path_error;
    std::filesystem::path native_path = std::filesystem::absolute(
        std::filesystem::u8path(selected_library), path_error);
    if (path_error) {
        error_ = "cannot make an absolute MediaPipe bridge path: " +
                 path_error.message();
        return false;
    }

    native_path = native_path.lexically_normal();
    native_path.make_preferred();

#if defined(_M_ARM64) || defined(__aarch64__)
    const auto dependency_path = native_path.parent_path() / L"libmediapipe.dll";
#else
    const auto dependency_path = native_path.parent_path() / L"opencv_world3410.dll";
#endif
    if (std::filesystem::exists(dependency_path)) {
        SetLastError(ERROR_SUCCESS);
        dependency_library_ = static_cast<void *>(LoadLibraryExW(
            dependency_path.c_str(), nullptr,
            LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32));
        if (!dependency_library_) {
            const DWORD code = GetLastError();
            error_ = "cannot preload '" + dependency_path.u8string() +
                     "' (Windows error " + std::to_string(code) + "): " +
                     windows_error_message(code);
            return false;
        }
    }

    SetLastError(ERROR_SUCCESS);
    library_ = static_cast<void *>(LoadLibraryExW(
        native_path.c_str(), nullptr,
        LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32));
    if (!library_) {
        const DWORD code = GetLastError();
        error_ = "cannot load '" + native_path.u8string() +
                 "' (Windows error " + std::to_string(code) + "): " +
                 windows_error_message(code);
        unload();
        return false;
    }
#else
    library_ = dlopen(selected_library.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (!library_) {
        const char *message = dlerror();
        error_ = message ? message : "dlopen failed";
        return false;
    }
#endif

    api_version_ = symbol<ApiVersionFn>(library_, "track_mp_api_version");
    create_ = symbol<CreateFn>(library_, "track_mp_create");
    destroy_ = symbol<DestroyFn>(library_, "track_mp_destroy");
    submit_ = symbol<SubmitFn>(library_, "track_mp_submit_rgba");
    latest_ = symbol<LatestFn>(library_, "track_mp_latest_result");
    last_error_ = symbol<ErrorFn>(library_, "track_mp_last_error");

    if (!api_version_ || !create_ || !destroy_ || !submit_ || !latest_ ||
        !last_error_) {
        error_ = "MediaPipe bridge has an incompatible C API";
        unload();
        return false;
    }

    const uint32_t bridge_api_version = api_version_();
    if (bridge_api_version != TRACK_MP_API_VERSION) {
        error_ = "MediaPipe bridge API version " +
                 std::to_string(bridge_api_version) +
                 " does not match plugin API version " +
                 std::to_string(TRACK_MP_API_VERSION) +
                 ". Rebuild the MediaPipe bridge for this platform.";
        unload();
        return false;
    }

    using MetalModelCountFn = uint32_t (*)(track_mp_handle);
    auto metal_models = symbol<MetalModelCountFn>(library_, "track_mp_metal_model_count");
#ifdef __APPLE__
    if (delegate == TRACK_MP_DELEGATE_GPU && !metal_models) {
        error_ = "This MediaPipe bridge has no Metal support. Rebuild and install the macOS GPU kit.";
        unload();
        return false;
    }
#endif
    track_mp_config config{};
    config.resource_root = resource_root.c_str();
    config.graph_path = graph_path.c_str();
    config.delegate = static_cast<int>(delegate);
    handle_ = create_(&config);
    if (!handle_) {
        const char *message = last_error_(nullptr);
        error_ = message && *message ? message : "MediaPipe bridge init failed";
        unload();
        return false;
    }
    metal_model_count_ = metal_models ? metal_models(handle_) : 0;
#ifdef __APPLE__
    if (delegate == TRACK_MP_DELEGATE_GPU && metal_model_count_ != 2) {
        error_ = "The loaded bridge did not confirm Metal for both pose models.";
        unload();
        return false;
    }
#endif
    return true;
}

void MediaPipeLoader::unload()
{
    if (handle_ && destroy_)
        destroy_(handle_);
    handle_ = nullptr;
    metal_model_count_ = 0;

#ifdef _WIN32
    if (library_)
        FreeLibrary(static_cast<HMODULE>(library_));
#else
    if (library_)
        dlclose(library_);
#endif
    library_ = nullptr;

#ifdef _WIN32
    if (dependency_library_)
        FreeLibrary(static_cast<HMODULE>(dependency_library_));
#endif
    dependency_library_ = nullptr;

    api_version_ = nullptr;
    create_ = nullptr;
    destroy_ = nullptr;
    submit_ = nullptr;
    latest_ = nullptr;
    last_error_ = nullptr;
}

bool MediaPipeLoader::submit_rgba(const uint8_t *rgba, int stride_bytes,
                                  int width, int height,
                                  uint64_t timestamp_us)
{
    if (!ready() || !submit_)
        return false;
    return submit_(handle_, rgba, stride_bytes, width, height, timestamp_us) != 0;
}

bool MediaPipeLoader::latest(track_mp_result &result) const
{
    if (!ready() || !latest_)
        return false;
    return latest_(handle_, &result) != 0;
}

std::string MediaPipeLoader::runtime_error() const
{
    if (!ready() || !last_error_)
        return {};
    const char *message = last_error_(handle_);
    return message ? message : "";
}
