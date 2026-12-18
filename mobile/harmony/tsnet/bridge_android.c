#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include "_cgo_export.h"

JNIEXPORT jint JNICALL Java_io_github_try2love_codexbridge_PrivateNetwork_start(
    JNIEnv *env, jclass cls, jstring spec, jbyteArray key) {
    if (!spec || !key || (*env)->GetArrayLength(env,key)!=32) return 0;
    const char *input=(*env)->GetStringUTFChars(env,spec,NULL);
    if (!input) return 0;
    unsigned char secret[32];
    (*env)->GetByteArrayRegion(env,key,0,32,(jbyte*)secret);
    int result=BridgeStart((char*)input,secret);
    memset(secret,0,sizeof(secret));
    (*env)->ReleaseStringUTFChars(env,spec,input);
    return result;
}
JNIEXPORT void JNICALL Java_io_github_try2love_codexbridge_PrivateNetwork_stop(
    JNIEnv *env, jclass cls) { BridgeStop(); }
JNIEXPORT jstring JNICALL Java_io_github_try2love_codexbridge_PrivateNetwork_status(
    JNIEnv *env, jclass cls, jint login) {
    char *value=BridgeStatus(login);
    jstring result=(*env)->NewStringUTF(env,value);
    free(value);
    return result;
}
