/* HAL loopback probe. Operates only on the named virtual device; does not change properties. */
#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <math.h>
#include <limits.h>

#define MARKER_PERIOD 4096u
#define MAX_MARKERS 512u
#define BASELINE 0.125f
static _Atomic unsigned long written, detected, quiet, observed;
static _Atomic int phase;
static _Atomic int64_t writeTime[MAX_MARKERS], readTime[MAX_MARKERS];
static _Atomic unsigned markerCount, inputTimeValid, outputTimeValid, markerLike;
static _Atomic unsigned readerFlags, writerFlags;
static uint64_t producedFrames; /* only the writer callback touches this */

static OSStatus writer(AudioDeviceID d, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *it, AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
    (void)d;(void)now;(void)in;(void)it;(void)ctx;
    if (ot) { atomic_store(&writerFlags, ot->mFlags); if (ot->mFlags & kAudioTimeStampSampleTimeValid) atomic_fetch_add(&outputTimeValid, 1); }
    if (!out || !out->mNumberBuffers) return noErr;
    AudioBuffer *first = &out->mBuffers[0];
    if (!first->mNumberChannels) return noErr;
    unsigned frames = first->mDataByteSize / (sizeof(float) * first->mNumberChannels);
    for (unsigned f=0; f<frames; ++f) {
        uint64_t pos = producedFrames + f;
        unsigned id = (unsigned)(pos / MARKER_PERIOD);
        int marker = pos % MARKER_PERIOD == 0 && id < MAX_MARKERS;
        float value = marker ? 0.25f + (float)(id + 1) / 4096.0f : BASELINE;
        if (marker && ot && (ot->mFlags & kAudioTimeStampSampleTimeValid)) {
            atomic_store_explicit(&writeTime[id], (int64_t)llround(ot->mSampleTime) + f, memory_order_release);
            atomic_fetch_add_explicit(&markerCount, 1, memory_order_relaxed);
        }
        for (UInt32 b=0;b<out->mNumberBuffers;b++) {
            AudioBuffer *buf=&out->mBuffers[b]; float *p=buf->mData; unsigned ch=buf->mNumberChannels;
            if (!p || !ch || (size_t)(f+1)*ch*sizeof(float)>buf->mDataByteSize) continue;
            for (unsigned c=0;c<ch;c++) p[(size_t)f*ch+c]=value;
        }
    }
    producedFrames += frames; atomic_fetch_add_explicit(&written,1,memory_order_relaxed); return noErr;
}
static OSStatus reader(AudioDeviceID d, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *it, AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
    (void)d;(void)now;(void)out;(void)ot;(void)ctx;
    if (it) { atomic_store(&readerFlags, it->mFlags); if (it->mFlags & kAudioTimeStampSampleTimeValid) atomic_fetch_add(&inputTimeValid, 1); }
    if (!in || !in->mNumberBuffers) return noErr;
    float peak=0;
    for (UInt32 b=0;b<in->mNumberBuffers;b++) {
        const AudioBuffer *buf=&in->mBuffers[b]; const float *p=buf->mData; unsigned ch=buf->mNumberChannels;
        if (!p || !ch) continue;
        unsigned frames = buf->mDataByteSize/(sizeof(float)*ch);
        for (unsigned f=0; f<frames; ++f) for (unsigned c=0; c<ch; ++c) {
            float v=p[(size_t)f*ch+c]; if (fabsf(v)>peak) peak=fabsf(v);
            if (v>0.25f) atomic_fetch_add_explicit(&markerLike,1,memory_order_relaxed);
            if (v>0.25f && v<=0.25f + (float)MAX_MARKERS/4096.0f && it && (it->mFlags & kAudioTimeStampSampleTimeValid)) {
                int code=(int)lroundf((v-0.25f)*4096.0f); unsigned id=(unsigned)(code-1);
                if (code>0 && id<MAX_MARKERS && v==0.25f+(float)code/4096.0f) {
                    int64_t expected=INT64_MIN;
                    atomic_compare_exchange_strong_explicit(&readTime[id], &expected, (int64_t)llround(it->mSampleTime)+f, memory_order_release, memory_order_relaxed);
                }
            }
        }
    }
    atomic_fetch_add_explicit(&observed,1,memory_order_relaxed);
    if (atomic_load_explicit(&phase,memory_order_relaxed)==0 && peak>0.08f && peak<0.4f) atomic_fetch_add_explicit(&detected,1,memory_order_relaxed);
    if (atomic_load_explicit(&phase,memory_order_relaxed)==1) { if (peak<0.00001f) atomic_fetch_add_explicit(&quiet,1,memory_order_relaxed); else atomic_store_explicit(&quiet,0,memory_order_relaxed); }
    return noErr;
}
int main(void) {
    for (unsigned i=0; i<MAX_MARKERS; ++i) { atomic_init(&writeTime[i],INT64_MIN); atomic_init(&readTime[i],INT64_MIN); }
    CFStringRef uid=CFSTR("it.processedmicrophone.loopback.device");
    AudioValueTranslation tr={&uid,sizeof(uid),NULL,0}; AudioDeviceID dev=kAudioObjectUnknown;
    tr.mOutputData=&dev; tr.mOutputDataSize=sizeof(dev);
    AudioObjectPropertyAddress a={kAudioHardwarePropertyDeviceForUID,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain}; UInt32 size=sizeof(tr);
    OSStatus e=AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&size,&tr);
    if(e || dev==kAudioObjectUnknown) { fprintf(stderr,"Virtual device not found (OSStatus %d).\n",(int)e); return 1; }
    Float64 rate=0; UInt32 frames=0; size=sizeof(rate); a.mSelector=kAudioDevicePropertyNominalSampleRate;
    e=AudioObjectGetPropertyData(dev,&a,0,NULL,&size,&rate); if(e || rate<=0) {fprintf(stderr,"Rate query failed: %d\n",(int)e);return 1;}
    size=sizeof(frames); a.mSelector=kAudioDevicePropertyBufferFrameSize;
    e=AudioObjectGetPropertyData(dev,&a,0,NULL,&size,&frames); if(e) {fprintf(stderr,"Buffer query failed: %d\n",(int)e);return 1;}
    printf("Device %u, %.0f Hz, %u HAL frames.\n",dev,rate,frames);
    for (int input=0;input<2;input++) {
        AudioStreamBasicDescription fmt={0}; size=sizeof(fmt); a.mSelector=kAudioDevicePropertyStreamFormat;
        a.mScope=input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput;
        e=AudioObjectGetPropertyData(dev,&a,0,NULL,&size,&fmt);
        if(e || fmt.mFormatID!=kAudioFormatLinearPCM || !(fmt.mFormatFlags & kAudioFormatFlagIsFloat) || fmt.mBitsPerChannel!=32) {
            fprintf(stderr,"Expected float32 PCM on %s (status %d).\n",input?"input":"output",(int)e);return 1;
        }
    }
    AudioDeviceIOProcID wr=NULL,rd=NULL;
    e=AudioDeviceCreateIOProcID(dev,reader,NULL,&rd); if(e) {fprintf(stderr,"Create reader failed: %d\n",(int)e);return 1;}
    e=AudioDeviceCreateIOProcID(dev,writer,NULL,&wr); if(e) {fprintf(stderr,"Create writer failed: %d\n",(int)e);AudioDeviceDestroyIOProcID(dev,rd);return 1;}
    e=AudioDeviceStart(dev,rd); if(e) {fprintf(stderr,"Start reader failed: %d\n",(int)e);goto cleanup;}
    e=AudioDeviceStart(dev,wr); if(e) {fprintf(stderr,"Start writer failed: %d\n",(int)e);AudioDeviceStop(dev,rd);goto cleanup;}
    sleep(2); AudioDeviceStop(dev,wr); atomic_store(&phase,1); sleep(2); AudioDeviceStop(dev,rd);
    printf("Writer callbacks %lu; reader callbacks %lu; signal callbacks %lu; consecutive silent callbacks %lu.\n",atomic_load(&written),atomic_load(&observed),atomic_load(&detected),atomic_load(&quiet));
    printf("Timestamp flags input/output 0x%x/0x%x; sample-time callbacks %u/%u; marker-like samples %u; markers written %u.\n", atomic_load(&readerFlags), atomic_load(&writerFlags), atomic_load(&inputTimeValid), atomic_load(&outputTimeValid), atomic_load(&markerLike), atomic_load(&markerCount));
    int64_t min=INT64_MAX,max=INT64_MIN,sum=0; unsigned matches=0;
    for (unsigned i=0;i<MAX_MARKERS;i++) {
        int64_t w=atomic_load_explicit(&writeTime[i],memory_order_acquire), r=atomic_load_explicit(&readTime[i],memory_order_acquire);
        if (w==INT64_MIN || r==INT64_MIN) continue;
        int64_t delay=r-w; if(delay<min) min=delay; if(delay>max) max=delay; sum+=delay; ++matches;
    }
    if(matches) printf("Matched markers %u/%u: virtual loopback sample-time delta min/mean/max %lld/%.2f/%lld frames (%.3f ms mean at %.0f Hz). Not microphone or end-to-end latency.\n",matches,atomic_load(&markerCount),(long long)min,(double)sum/matches,(long long)max,1000.0*(double)sum/matches/rate,rate);
    else fprintf(stderr,"No timestamped marker matches: delay unavailable.\n");
    if (!atomic_load(&written) || !atomic_load(&detected) || atomic_load(&quiet)<3 || !matches) {fprintf(stderr,"Signal, timestamped markers, or fresh silence not observed.\n");e=-1;}
cleanup:
    AudioDeviceDestroyIOProcID(dev,wr); AudioDeviceDestroyIOProcID(dev,rd); return e ? 1 : 0;
}
