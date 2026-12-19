#include <jni.h>
#include "_cgo_export.h"

JNIEXPORT jint JNICALL Java_io_github_try2love_codexbridge_PrivateNetwork_park(
    JNIEnv *env, jclass cls) {
    return BridgeSuspend();
}

JNIEXPORT jint JNICALL Java_io_github_try2love_codexbridge_PrivateNetwork_wake(
    JNIEnv *env, jclass cls, jstring host) {
    if (!host) return 0;
    const char *value = (*env)->GetStringUTFChars(env, host, NULL);
    if (!value) return 0;
    int result = BridgeResume((char *)value);
    (*env)->ReleaseStringUTFChars(env, host, value);
    return result;
}

JNIEXPORT jlong JNICALL Java_io_github_try2love_codexbridge_PrivateNetwork_revision(
    JNIEnv *env, jclass cls) {
    return BridgePhaseRevision();
}

JNIEXPORT void JNICALL Java_io_github_try2love_codexbridge_PrivateNetwork_waitPhase(
    JNIEnv *env, jclass cls, jlong revision, jint millis) {
    BridgeWaitPhase(revision, millis);
}
