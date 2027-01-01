/* Direct contract test: exercises the actual implementation without coreaudiod. */
#include "../Driver/ProcessedDriver.c"
#include <assert.h>
#include <stdio.h>

int main(void) {
    AudioServerPlugInDriverRef d = gAudioServerPlugInDriverRef;
    lb_init(&gLoopback);
    struct mach_timebase_info tb; mach_timebase_info(&tb);
    gDevice_HostTicksPerFrame = ((double)tb.denom / tb.numer * 1e9) / gDevice_SampleRate;
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    CFStringRef uid = NULL; UInt32 size = 0;
    assert(NullAudio_GetDevicePropertyData(d, kObjectID_Device, 0, &addr, 0, NULL, sizeof uid, &size, &uid) == 0);
    assert(CFEqual(uid, CFSTR("it.processedmicrophone.loopback.device")));
    addr.mSelector = kAudioObjectPropertyName;
    CFStringRef name = NULL;
    assert(NullAudio_GetDevicePropertyData(d, kObjectID_Device, 0, &addr, 0, NULL, sizeof name, &size, &name) == 0);
    assert(CFEqual(name, CFSTR("VoiceLifter")));
    addr.mSelector = kAudioDevicePropertyDeviceCanBeDefaultDevice; addr.mScope = kAudioObjectPropertyScopeInput;
    UInt32 allowed = 0; assert(NullAudio_GetDevicePropertyData(d, kObjectID_Device, 0, &addr, 0, NULL, sizeof allowed, &size, &allowed) == 0 && allowed == 1);
    addr.mScope = kAudioObjectPropertyScopeOutput;
    assert(NullAudio_GetDevicePropertyData(d, kObjectID_Device, 0, &addr, 0, NULL, sizeof allowed, &size, &allowed) == 0 && allowed == 0);
    addr.mSelector = kAudioObjectPropertyOwnedObjects; addr.mScope = kAudioObjectPropertyScopeGlobal;
    assert(NullAudio_GetDevicePropertyDataSize(d, kObjectID_Device, 0, &addr, 0, NULL, &size) == 0 && size == 2 * sizeof(AudioObjectID));
    AudioObjectID owned[2];
    assert(NullAudio_GetDevicePropertyData(d, kObjectID_Device, 0, &addr, 0, NULL, sizeof owned, &size, owned) == 0 && owned[0] == kObjectID_Stream_Input && owned[1] == kObjectID_Stream_Output);
    addr.mSelector = kAudioObjectPropertyControlList;
    assert(NullAudio_GetDevicePropertyDataSize(d, kObjectID_Device, 0, &addr, 0, NULL, &size) == 0 && size == 0);
    assert(NullAudio_StartIO(d, kObjectID_Device, 1) == 0);
    assert(NullAudio_StartIO(d, kObjectID_Device, 2) == 0);
    double sample; UInt64 host, seed1, seed2;
    assert(NullAudio_GetZeroTimeStamp(d, kObjectID_Device, 1, &sample, &host, &seed1) == 0 && seed1 != 0 && sample == 0);
    AudioServerPlugInIOCycleInfo cycle = {0};
    cycle.mOutputTime.mSampleTime = 5000;
    float signal[] = {0.25f, -0.5f, 0.75f, -1.0f}, read1[4] = {0}, read2[4] = {0};
    assert(NullAudio_DoIOOperation(d, kObjectID_Device, kObjectID_Stream_Output, 1, kAudioServerPlugInIOOperationWriteMix, 2, &cycle, signal, NULL) == 0);
    cycle.mInputTime.mSampleTime = 5000 + LOOPBACK_DELAY_FRAMES;
    assert(NullAudio_DoIOOperation(d, kObjectID_Device, kObjectID_Stream_Input, 1, kAudioServerPlugInIOOperationReadInput, 2, &cycle, read1, NULL) == 0);
    assert(NullAudio_DoIOOperation(d, kObjectID_Device, kObjectID_Stream_Input, 2, kAudioServerPlugInIOOperationReadInput, 2, &cycle, read2, NULL) == 0);
    for (int i=0; i<4; ++i) assert(signal[i] == read1[i] && signal[i] == read2[i]);
    cycle.mInputTime.mSampleTime += 2;
    assert(NullAudio_DoIOOperation(d, kObjectID_Device, kObjectID_Stream_Input, 1, kAudioServerPlugInIOOperationReadInput, 2, &cycle, read1, NULL) == 0);
    for (int i=0; i<4; ++i) assert(read1[i] == 0);
    /* Vary callback size independently of the 256-frame offset. These calls
       establish timeline mapping, not real HAL scheduling guarantees. */
    for (unsigned n = 128; n <= 512; n *= 4) {
        float out[1024], inA[1024], inB[1024];
        for (unsigned i=0; i<n*2; ++i) out[i] = (float)(i+1) / 2048.0f;
        cycle.mOutputTime.mSampleTime = 10000 + n * 4;
        assert(NullAudio_DoIOOperation(d, kObjectID_Device, kObjectID_Stream_Output, 1, kAudioServerPlugInIOOperationWriteMix, n, &cycle, out, NULL) == 0);
        cycle.mInputTime.mSampleTime = cycle.mOutputTime.mSampleTime + LOOPBACK_DELAY_FRAMES;
        assert(NullAudio_DoIOOperation(d, kObjectID_Device, kObjectID_Stream_Input, 1, kAudioServerPlugInIOOperationReadInput, n, &cycle, inA, NULL) == 0);
        assert(NullAudio_DoIOOperation(d, kObjectID_Device, kObjectID_Stream_Input, 2, kAudioServerPlugInIOOperationReadInput, n, &cycle, inB, NULL) == 0);
        for (unsigned i=0; i<n*2; ++i) assert(inA[i] == out[i] && inB[i] == out[i]);
    }
    assert(NullAudio_PerformDeviceConfigurationChange(d, kObjectID_Device, 44100, NULL) == 0);
    cycle.mInputTime.mSampleTime = 5000 + LOOPBACK_DELAY_FRAMES;
    assert(NullAudio_DoIOOperation(d, kObjectID_Device, kObjectID_Stream_Input, 2, kAudioServerPlugInIOOperationReadInput, 2, &cycle, read1, NULL) == 0);
    for (int i=0; i<4; ++i) assert(read1[i] == 0);
    assert(NullAudio_StopIO(d, kObjectID_Device, 1) == 0);
    assert(NullAudio_StopIO(d, kObjectID_Device, 2) == 0);
    assert(NullAudio_StartIO(d, kObjectID_Device, 1) == 0);
    assert(NullAudio_GetZeroTimeStamp(d, kObjectID_Device, 1, &sample, &host, &seed2) == 0 && seed2 != seed1);
    assert(NullAudio_StopIO(d, kObjectID_Device, 1) == 0);
    puts("driver direct tests passed"); return 0;
}
