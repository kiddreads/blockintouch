// The app's side of the agent, for run.sh: prints what would reach the button.
#include <jni.h>
#include <stdio.h>

static jboolean grabbed;

JNIEXPORT jboolean JNICALL Java_com_blockintouch_sword_SwordAgent_grabbing(JNIEnv *env, jclass agent) {
    return grabbed;
}

JNIEXPORT void JNICALL Java_com_blockintouch_sword_SwordAgent_held(JNIEnv *env, jclass agent, jint slot) {
    printf("held %d\n", slot);
    fflush(stdout);
}

JNIEXPORT void JNICALL Java_FakeApp_grab(JNIEnv *env, jclass app, jboolean grab) {
    grabbed = grab;
}
