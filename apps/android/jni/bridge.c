// Carries JSON between the Kotlin window and the Rust core. Text crosses as bytes, because
// Java's own string format can't hold every file name.
#include <jni.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include "../../../crates/bridge/tachyon.h"

typedef struct { jobject ear; jmethodID hear; Tachyon *core; } Link;

static JavaVM *vm;
static pthread_key_t leaving;

static void detach(void *env) { (void)env; (*vm)->DetachCurrentThread(vm); }

JNIEXPORT jint JNI_OnLoad(JavaVM *given, void *unused) {
    (void)unused;
    vm = given;
    pthread_key_create(&leaving, detach);
    return JNI_VERSION_1_6;
}

static JNIEnv *here(void) {
    JNIEnv *env = NULL;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) == JNI_OK) return env;
    if ((*vm)->AttachCurrentThreadAsDaemon(vm, &env, NULL) != JNI_OK) return NULL;
    pthread_setspecific(leaving, env);
    return env;
}

static void said(void *context, const char *event) {
    Link *link = context;
    JNIEnv *env = here();
    if (!env) return;
    jsize size = (jsize)strlen(event);
    jbyteArray bytes = (*env)->NewByteArray(env, size);
    if (bytes) {
        (*env)->SetByteArrayRegion(env, bytes, 0, size, (const jbyte *)event);
        (*env)->CallVoidMethod(env, link->ear, link->hear, bytes);
        (*env)->DeleteLocalRef(env, bytes);
    }
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
}

static char *text(JNIEnv *env, jbyteArray bytes) {
    jsize size = (*env)->GetArrayLength(env, bytes);
    char *out = malloc((size_t)size + 1);
    if (!out) return NULL;
    (*env)->GetByteArrayRegion(env, bytes, 0, size, (jbyte *)out);
    out[size] = 0;
    return out;
}

JNIEXPORT jlong JNICALL Java_io_github_knaka94_tachyon_Core_open(JNIEnv *env, jobject self, jbyteArray config) {
    Link *link = calloc(1, sizeof *link);
    char *words = text(env, config);
    if (link && words) {
        link->ear = (*env)->NewGlobalRef(env, self);
        link->hear = (*env)->GetMethodID(env, (*env)->GetObjectClass(env, self), "hear", "([B)V");
        link->core = tachyon_start(words, said, link);
    }
    free(words);
    if (link && link->core) return (jlong)(intptr_t)link;
    if (link && link->ear) (*env)->DeleteGlobalRef(env, link->ear);
    free(link);
    return 0;
}

JNIEXPORT jboolean JNICALL Java_io_github_knaka94_tachyon_Core_tell(JNIEnv *env, jobject self, jlong at, jbyteArray command) {
    (void)self;
    char *words = text(env, command);
    bool fine = words && tachyon_do(((Link *)(intptr_t)at)->core, words);
    free(words);
    return fine;
}

JNIEXPORT void JNICALL Java_io_github_knaka94_tachyon_Core_shut(JNIEnv *env, jobject self, jlong at) {
    (void)self;
    Link *link = (Link *)(intptr_t)at;
    tachyon_stop(link->core);
    (*env)->DeleteGlobalRef(env, link->ear);
    free(link);
}
