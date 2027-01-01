#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>
typedef void *(*Factory)(CFAllocatorRef, CFUUIDRef);
int main(void) {
    void *bundle = dlopen("build/ProcessedMicrophone.driver/Contents/MacOS/ProcessedMicrophone", RTLD_NOW | RTLD_LOCAL);
    if (!bundle) { fprintf(stderr, "%s\n", dlerror()); return 1; }
    Factory factory = (Factory)dlsym(bundle, "ProcessedMicrophone_Create"); assert(factory);
    AudioServerPlugInDriverRef driver = factory(NULL, kAudioServerPlugInTypeUUID);
    assert(driver && *driver && (*driver)->GetPropertyData && (*driver)->DoIOOperation);
    CFUUIDRef other = CFUUIDCreate(NULL); assert(factory(NULL, other) == NULL); CFRelease(other);
    dlclose(bundle); puts("bundle factory test passed"); return 0;
}
