#include <jni.h>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {

std::string decodeXor(const uint8_t* bytes, size_t len, uint8_t baseKey, uint8_t step) {
    std::string out(len, '\0');
    for (size_t i = 0; i < len; ++i) {
        out[i] = static_cast<char>(bytes[i] ^ static_cast<uint8_t>(baseKey + i * step));
    }
    return out;
}

bool clearIfException(JNIEnv* env) {
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        return true;
    }
    return false;
}

std::string toLowerAscii(const char* src) {
    std::string out;
    if (!src) return out;
    for (const unsigned char* p = reinterpret_cast<const unsigned char*>(src); *p; ++p) {
        out.push_back(static_cast<char>(std::tolower(*p)));
    }
    return out;
}

bool detectHookingMaps() {
    static const uint8_t kHook1[] = {36, 53, 37, 53, 55, 118, 1, 2, 15, 1, 0};
    static const uint8_t kHook2[] = {55, 36, 50, 4, 4, 71, 8, 21, 29, 25, 230, 252};
    static const uint8_t kHook3[] = {31, 28, 30, 5, 30, 228, 231, 248, 230, 240, 254, 251};
    static const uint8_t kHook4[] = {69, 93, 67, 87, 78, 39, 35};

    const std::string needles[4] = {
        decodeXor(kHook1, sizeof(kHook1), 0x42, 5),
        decodeXor(kHook2, sizeof(kHook2), 0x51, 5),
        decodeXor(kHook3, sizeof(kHook3), 0x67, 5),
        decodeXor(kHook4, sizeof(kHook4), 0x29, 5),
    };

    FILE* fp = std::fopen("/proc/self/maps", "r");
    if (!fp) return false;

    char line[512];
    int lines = 0;
    bool detected = false;
    while (lines++ < 4096 && std::fgets(line, sizeof(line), fp)) {
        const std::string lower = toLowerAscii(line);
        for (const auto& needle : needles) {
            if (lower.find(needle) != std::string::npos) {
                detected = true;
                break;
            }
        }
        if (detected) break;
    }
    std::fclose(fp);
    return detected;
}

std::string bytesToUpperHex(const uint8_t* data, size_t len) {
    static const char kHex[] = "0123456789ABCDEF";
    std::string out;
    out.reserve(len * 2);
    for (size_t i = 0; i < len; ++i) {
        out.push_back(kHex[(data[i] >> 4) & 0x0F]);
        out.push_back(kHex[data[i] & 0x0F]);
    }
    return out;
}

std::string joinSignersFromArray(JNIEnv* env, jobjectArray sigArray) {
    if (!sigArray) return "";
    const jsize count = env->GetArrayLength(sigArray);
    if (count <= 0) return "";

    jclass sigCls = env->FindClass("android/content/pm/Signature");
    jclass mdCls = env->FindClass("java/security/MessageDigest");
    if (!sigCls || !mdCls || clearIfException(env)) {
        if (sigCls) env->DeleteLocalRef(sigCls);
        if (mdCls) env->DeleteLocalRef(mdCls);
        return "";
    }

    jmethodID toBytesMid = env->GetMethodID(sigCls, "toByteArray", "()[B");
    jmethodID getInstMid = env->GetStaticMethodID(
        mdCls, "getInstance", "(Ljava/lang/String;)Ljava/security/MessageDigest;");
    jmethodID digestMid = env->GetMethodID(mdCls, "digest", "([B)[B");
    if (!toBytesMid || !getInstMid || !digestMid || clearIfException(env)) {
        env->DeleteLocalRef(sigCls);
        env->DeleteLocalRef(mdCls);
        return "";
    }

    jstring algo = env->NewStringUTF("SHA-256");
    jobject md = env->CallStaticObjectMethod(mdCls, getInstMid, algo);
    env->DeleteLocalRef(algo);
    if (!md || clearIfException(env)) {
        if (md) env->DeleteLocalRef(md);
        env->DeleteLocalRef(sigCls);
        env->DeleteLocalRef(mdCls);
        return "";
    }

    std::string joined;
    for (jsize i = 0; i < count; ++i) {
        jobject sigObj = env->GetObjectArrayElement(sigArray, i);
        if (!sigObj || clearIfException(env)) {
            if (sigObj) env->DeleteLocalRef(sigObj);
            continue;
        }
        jbyteArray certBytes = static_cast<jbyteArray>(env->CallObjectMethod(sigObj, toBytesMid));
        env->DeleteLocalRef(sigObj);
        if (!certBytes || clearIfException(env)) {
            if (certBytes) env->DeleteLocalRef(certBytes);
            continue;
        }
        jbyteArray hashBytes = static_cast<jbyteArray>(env->CallObjectMethod(md, digestMid, certBytes));
        env->DeleteLocalRef(certBytes);
        if (!hashBytes || clearIfException(env)) {
            if (hashBytes) env->DeleteLocalRef(hashBytes);
            continue;
        }
        const jsize hashLen = env->GetArrayLength(hashBytes);
        if (hashLen > 0) {
            std::vector<uint8_t> buf(static_cast<size_t>(hashLen));
            env->GetByteArrayRegion(
                hashBytes, 0, hashLen, reinterpret_cast<jbyte*>(buf.data()));
            if (!joined.empty()) joined.push_back(',');
            joined += bytesToUpperHex(buf.data(), buf.size());
        }
        env->DeleteLocalRef(hashBytes);
    }

    env->DeleteLocalRef(md);
    env->DeleteLocalRef(sigCls);
    env->DeleteLocalRef(mdCls);
    return joined;
}

std::string readSigningCerts(JNIEnv* env, jobject context, jstring jPkg) {
    jclass ctxCls = env->GetObjectClass(context);
    jmethodID getPmMid = env->GetMethodID(
        ctxCls, "getPackageManager", "()Landroid/content/pm/PackageManager;");
    jobject pm = env->CallObjectMethod(context, getPmMid);
    env->DeleteLocalRef(ctxCls);
    if (!pm || clearIfException(env)) {
        if (pm) env->DeleteLocalRef(pm);
        return "";
    }

    jclass versionCls = env->FindClass("android/os/Build$VERSION");
    jfieldID sdkFid = env->GetStaticFieldID(versionCls, "SDK_INT", "I");
    const jint sdkInt = env->GetStaticIntField(versionCls, sdkFid);
    env->DeleteLocalRef(versionCls);
    if (clearIfException(env)) {
        env->DeleteLocalRef(pm);
        return "";
    }

    jclass pmCls = env->GetObjectClass(pm);
    jmethodID getPkgInfoMid = env->GetMethodID(
        pmCls,
        "getPackageInfo",
        "(Ljava/lang/String;I)Landroid/content/pm/PackageInfo;");
    env->DeleteLocalRef(pmCls);

    constexpr jint kGetSigningCertificates = 0x08000000;
    constexpr jint kGetSignatures = 0x00000040;
    const jint flags = sdkInt >= 28 ? kGetSigningCertificates : kGetSignatures;
    jobject pkgInfo = env->CallObjectMethod(pm, getPkgInfoMid, jPkg, flags);
    env->DeleteLocalRef(pm);
    if (!pkgInfo || clearIfException(env)) {
        if (pkgInfo) env->DeleteLocalRef(pkgInfo);
        return "";
    }

    jclass pkgInfoCls = env->GetObjectClass(pkgInfo);
    std::string result;

    if (sdkInt >= 28) {
        jfieldID signingInfoFid = env->GetFieldID(
            pkgInfoCls, "signingInfo", "Landroid/content/pm/SigningInfo;");
        jobject signingInfo = env->GetObjectField(pkgInfo, signingInfoFid);
        if (signingInfo && !clearIfException(env)) {
            jclass signingInfoCls = env->GetObjectClass(signingInfo);
            jmethodID hasMultiMid = env->GetMethodID(signingInfoCls, "hasMultipleSigners", "()Z");
            jmethodID contentsMid = env->GetMethodID(
                signingInfoCls, "getApkContentsSigners", "()[Landroid/content/pm/Signature;");
            jmethodID historyMid = env->GetMethodID(
                signingInfoCls, "getSigningCertificateHistory", "()[Landroid/content/pm/Signature;");
            env->DeleteLocalRef(signingInfoCls);

            const jboolean hasMulti = env->CallBooleanMethod(signingInfo, hasMultiMid);
            jobjectArray sigArray = nullptr;
            if (!clearIfException(env)) {
                if (hasMulti) {
                    sigArray = static_cast<jobjectArray>(
                        env->CallObjectMethod(signingInfo, contentsMid));
                } else {
                    sigArray = static_cast<jobjectArray>(
                        env->CallObjectMethod(signingInfo, historyMid));
                    if (clearIfException(env) || !sigArray) {
                        sigArray = static_cast<jobjectArray>(
                            env->CallObjectMethod(signingInfo, contentsMid));
                    }
                }
            }
            if (sigArray && !clearIfException(env)) {
                result = joinSignersFromArray(env, sigArray);
            }
            if (sigArray) env->DeleteLocalRef(sigArray);
            env->DeleteLocalRef(signingInfo);
        }
    } else {
        jfieldID sigsFid = env->GetFieldID(
            pkgInfoCls, "signatures", "[Landroid/content/pm/Signature;");
        jobjectArray sigArray = static_cast<jobjectArray>(env->GetObjectField(pkgInfo, sigsFid));
        if (sigArray && !clearIfException(env)) {
            result = joinSignersFromArray(env, sigArray);
        }
        if (sigArray) env->DeleteLocalRef(sigArray);
    }

    env->DeleteLocalRef(pkgInfoCls);
    env->DeleteLocalRef(pkgInfo);
    return result;
}

}  // namespace

extern "C" JNIEXPORT jstring JNICALL
Java_com_kriya_editor_IntegrityPlugin_nativeInspect(
    JNIEnv* env,
    jclass /* clazz */,
    jobject context) {
    if (!context) {
        return env->NewStringUTF("0|0|");
    }

    static const uint8_t kExpectedPkg[] = {
        94, 43, 38, 124, 50, 18, 14, 23, 20, 82, 230, 238, 248, 236, 240, 212,
    };
    const std::string expectedPkg = decodeXor(kExpectedPkg, sizeof(kExpectedPkg), 0x3D, 7);

    jclass ctxCls = env->GetObjectClass(context);
    jmethodID getPkgMid = env->GetMethodID(ctxCls, "getPackageName", "()Ljava/lang/String;");
    jstring jPkg = static_cast<jstring>(env->CallObjectMethod(context, getPkgMid));
    env->DeleteLocalRef(ctxCls);

    bool pkgOk = false;
    std::string signersCsv;
    if (jPkg && !clearIfException(env)) {
        const char* pkgUtf = env->GetStringUTFChars(jPkg, nullptr);
        if (pkgUtf) {
            pkgOk = (expectedPkg == pkgUtf);
            env->ReleaseStringUTFChars(jPkg, pkgUtf);
        }
        signersCsv = readSigningCerts(env, context, jPkg);
        env->DeleteLocalRef(jPkg);
    } else if (jPkg) {
        env->DeleteLocalRef(jPkg);
    }

    const bool hooked = detectHookingMaps();
    std::string out = std::string(pkgOk ? "1" : "0") + "|" + (hooked ? "1" : "0") + "|" + signersCsv;
    return env->NewStringUTF(out.c_str());
}
