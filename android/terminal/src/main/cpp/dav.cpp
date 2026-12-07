#include <ion_product.h>
#include <ion_webdav.h>
#include <jni.h>
#include <cstdint>
#include <cstring>
#include <vector>
namespace {
std::vector<uint8_t> data(JNIEnv* env, jbyteArray input) {
  if (!input)
    return {};
  std::vector<uint8_t> bytes(env->GetArrayLength(input));
  if (!bytes.empty())
    env->GetByteArrayRegion(input, 0, bytes.size(),
                            reinterpret_cast<jbyte*>(bytes.data()));
  return bytes;
}
jbyteArray output(JNIEnv* env, const std::vector<uint8_t>& bytes) {
  auto result = env->NewByteArray(bytes.size());
  if (result && !bytes.empty())
    env->SetByteArrayRegion(result, 0, bytes.size(),
                            reinterpret_cast<const jbyte*>(bytes.data()));
  return result;
}
void fail(JNIEnv* env, const char* message) {
  env->ThrowNew(env->FindClass("java/lang/IllegalStateException"), message);
}
void number(std::vector<uint8_t>& bytes, uint64_t n) {
  for (int i = 0; i < 8; i++)
    bytes.push_back((n >> (i * 8)) & 255);
}
void field(std::vector<uint8_t>& out,
           const std::vector<uint8_t>& storage,
           ion_dav_range range) {
  number(out, range.length);
  out.insert(out.end(), storage.begin() + range.offset,
             storage.begin() + range.offset + range.length);
}
ion_dav_operation* op(jlong ptr) {
  return reinterpret_cast<ion_dav_operation*>(ptr);
}
}  // namespace
extern "C" JNIEXPORT jlong JNICALL
Java_io_mamahuhu_ion_terminal_ProductNative_davCreate(JNIEnv* env,
                                                      jobject,
                                                      jint kind,
                                                      jbyteArray target,
                                                      jbyteArray cipher,
                                                      jbyteArray revision,
                                                      jbyteArray nonce,
                                                      jlong now) {
  auto t = data(env, target), c = data(env, cipher), r = data(env, revision),
       n = data(env, nonce);
  if (n.size() != 32) {
    fail(env, "Invalid nonce");
    return 0;
  }
  ion_dav_options options = {};
  options.struct_size = sizeof(options);
  options.abi_version = ION_DAV_ABI_VERSION;
  options.kind = kind;
  options.target_json = {t.data(), t.size()};
  options.ciphertext = {c.data(), c.size()};
  options.revision = {r.data(), r.size()};
  memcpy(options.nonce, n.data(), 32);
  options.started_ms = now;
  ion_dav_operation* handle = nullptr;
  if (ion_dav_create(&options, &handle) != ION_DAV_OK) {
    fail(env, "Invalid WebDAV configuration");
    return 0;
  }
  return reinterpret_cast<jlong>(handle);
}
extern "C" JNIEXPORT jbyteArray JNICALL
Java_io_mamahuhu_ion_terminal_ProductNative_davTarget(JNIEnv* env,
                                                      jobject,
                                                      jlong ptr) {
  uint64_t size = 0;
  auto code = ion_dav_target_info(op(ptr), nullptr, 0, &size);
  if (code != ION_DAV_SHORT_BUFFER && code != ION_DAV_OK) {
    fail(env, "Invalid WebDAV target");
    return nullptr;
  }
  std::vector<uint8_t> out(size + 64);
  if (ion_dav_target_info(op(ptr), out.data(), out.size(), &size) !=
      ION_DAV_OK) {
    fail(env, "WebDAV target unavailable");
    return nullptr;
  }
  return output(env, out);
}
extern "C" JNIEXPORT jbyteArray JNICALL
Java_io_mamahuhu_ion_terminal_ProductNative_davNext(JNIEnv* env,
                                                    jobject,
                                                    jlong ptr,
                                                    jlong now) {
  ion_dav_action a = {};
  a.struct_size = sizeof(a);
  a.abi_version = ION_DAV_ABI_VERSION;
  uint64_t required = 0;
  auto code = ion_dav_next(op(ptr), now, &a, nullptr, 0, &required);
  if ((code != ION_DAV_OK && code != ION_DAV_SHORT_BUFFER) ||
      required > 40ull * 1024 * 1024) {
    fail(env, "WebDAV response limit exceeded");
    return nullptr;
  }
  std::vector<uint8_t> storage(required);
  a = {};
  a.struct_size = sizeof(a);
  a.abi_version = ION_DAV_ABI_VERSION;
  if (ion_dav_next(op(ptr), now, &a, storage.data(), storage.size(),
                   &required) != ION_DAV_OK) {
    fail(env, "WebDAV operation failed");
    return nullptr;
  }
  std::vector<uint8_t> result;
  number(result, a.kind);
  number(result, a.method);
  number(result, a.flags);
  number(result, a.retry_after_seconds);
  number(result, a.request_id);
  number(result, a.deadline_ms);
  number(result, a.response_limit);
  for (auto range : {a.url, a.headers_json, a.body, a.revision, a.error_code}) {
    if (range.offset > storage.size() ||
        range.length > storage.size() - range.offset) {
      fail(env, "Invalid WebDAV action");
      return nullptr;
    }
    field(result, storage, range);
  }
  return output(env, result);
}
extern "C" JNIEXPORT void JNICALL
Java_io_mamahuhu_ion_terminal_ProductNative_davSupply(JNIEnv* env,
                                                      jobject,
                                                      jlong ptr,
                                                      jlong id,
                                                      jlong now,
                                                      jint status,
                                                      jint error,
                                                      jbyteArray headers,
                                                      jbyteArray body) {
  auto h = data(env, headers), b = data(env, body);
  ion_dav_response response = {};
  response.struct_size = sizeof(response);
  response.abi_version = ION_DAV_ABI_VERSION;
  response.status_code = status;
  response.transport_error = error;
  response.request_id = id;
  response.now_ms = now;
  response.headers_json = {h.data(), h.size()};
  response.body = {b.data(), b.size()};
  if (ion_dav_supply(op(ptr), &response) != ION_DAV_OK)
    fail(env, "WebDAV response rejected");
}
extern "C" JNIEXPORT void JNICALL
Java_io_mamahuhu_ion_terminal_ProductNative_davDestroy(JNIEnv*,
                                                       jobject,
                                                       jlong ptr) {
  ion_dav_cancel(op(ptr));
  ion_dav_destroy(op(ptr));
}
extern "C" JNIEXPORT jbyteArray JNICALL
Java_io_mamahuhu_ion_terminal_ProductNative_rules(JNIEnv* env,
                                                  jobject,
                                                  jint kind,
                                                  jbyteArray input) {
  auto in = data(env, input);
  size_t required = 0;
  auto fn = kind == 1   ? ion_product_sync_stage
            : kind == 2 ? ion_product_sync_merge
                        : ion_product_validate;
  auto code = fn(in.data(), in.size(), nullptr, 0, &required);
  if (code != 2 && code != 0) {
    fail(env, "Shared rule input rejected");
    return nullptr;
  }
  if (required > 64 * 1024 * 1024) {
    fail(env, "Shared rule limit exceeded");
    return nullptr;
  }
  std::vector<uint8_t> out(required);
  if (fn(in.data(), in.size(), out.data(), out.size(), &required) != 0) {
    fail(env, "Shared rule validation failed");
    return nullptr;
  }
  out.resize(required);
  return output(env, out);
}
