// Private, optional local-file decoder. The app loads this bundle only after
// AVFoundation rejects a track. No video frames cross the WebKit bridge.
#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <AudioToolbox/AudioToolbox.h>
#import <libavformat/avformat.h>
#import <libavcodec/avcodec.h>
#import <libavutil/hwcontext.h>
#import <libavutil/pixdesc.h>
#import <libswscale/swscale.h>
#import <libswresample/swresample.h>

typedef struct {
    AVFormatContext *fmt;
    AVCodecContext *codec;
    AVStream *stream;
    AVPacket *pkt;
    AVFrame *frame;
    struct SwsContext *scale;
    struct SwrContext *resample;
    CVPixelBufferPoolRef pool;
    CMVideoFormatDescriptionRef videoDesc;
    CMAudioFormatDescriptionRef audioDesc;
    double fps, duration, origin, target, next;
    int audio, draining, first, fast, avi, hardware, poolWidth, poolHeight, poolFull;
} Source;

static CMTime timestamp(double seconds) { return CMTimeMakeWithSeconds(seconds,600000); }

void wr_close(Source *s) {
    if (!s) return;
    if (s->audioDesc) CFRelease(s->audioDesc);
    if (s->videoDesc) CFRelease(s->videoDesc);
    if (s->pool) CVPixelBufferPoolRelease(s->pool);
    sws_free_context(&s->scale);
    swr_free(&s->resample);
    av_packet_free(&s->pkt);
    av_frame_free(&s->frame);
    avcodec_free_context(&s->codec);
    avformat_close_input(&s->fmt);
    free(s);
}

static enum AVPixelFormat preferred(AVCodecContext *c,const enum AVPixelFormat *p) {
    if (c->hw_device_ctx) for (int i=0;p[i]!=AV_PIX_FMT_NONE;i++)
        if (p[i]==AV_PIX_FMT_VIDEOTOOLBOX) return p[i];
    for (;*p!=AV_PIX_FMT_NONE;p++) {
        const AVPixFmtDescriptor *desc=av_pix_fmt_desc_get(*p);
        if (desc && !(desc->flags & AV_PIX_FMT_FLAG_HWACCEL)) return *p;
    }
    return AV_PIX_FMT_NONE;
}

// mode 0 = video, 1 = audio, 2 = software still frame, 3 = software playback.
// Each stream owns a demuxer, so one renderer can never fill a queue for the other.
Source *wr_open(const char *path,int mode,double *meta) {
    if (!path || path[0]!='/' || !meta) return NULL;
    Source *s=calloc(1,sizeof(*s));
    if (!s) return NULL;
    s->audio=mode==1;
    AVDictionary *opts=NULL;
    av_dict_set(&opts,"protocol_whitelist","file",0);
    av_dict_set(&opts,"format_whitelist","avi,matroska,webm,mxf,mov,mp4,m4a,3gp,3g2,mj2",0);
    int result=avformat_open_input(&s->fmt,path,NULL,&opts);
    av_dict_free(&opts);
    if (result<0 || avformat_find_stream_info(s->fmt,NULL)<0) goto failure;
    int video=av_find_best_stream(s->fmt,AVMEDIA_TYPE_VIDEO,-1,-1,NULL,0);
    if (video<0) goto failure;
    int audio=av_find_best_stream(s->fmt,AVMEDIA_TYPE_AUDIO,-1,video,NULL,0);
    if (s->audio && audio<0) goto failure;
    AVStream *v=s->fmt->streams[video];
    s->stream=s->fmt->streams[s->audio ? audio:video];
    for (unsigned i=0;i<s->fmt->nb_streams;i++)
        if (s->fmt->streams[i]!=s->stream) s->fmt->streams[i]->discard=AVDISCARD_ALL;
    s->avi=!strcmp(s->fmt->iformat->name,"avi");
    s->fps=av_q2d(av_guess_frame_rate(s->fmt,v,NULL));
    // Some H.264 AVI files use the 600 Hz AVI clock as avg_frame_rate.
    if (s->avi && av_q2d(v->r_frame_rate)>0 && (s->fps>240 || !(s->fps>0)))
        s->fps=av_q2d(v->r_frame_rate);
    if (!(s->fps>0 && s->fps<=480)) s->fps=30;
    s->duration=v->duration>0 ? v->duration*av_q2d(v->time_base) : s->fmt->duration/(double)AV_TIME_BASE;
    // Matroska can include AAC/Opus padding in the container end time.
    const AVDictionaryEntry *tag=av_dict_get(v->metadata,"DURATION",NULL,0);
    int hours,minutes;
    double seconds;
    if (v->duration<=0 && tag && sscanf(tag->value,"%d:%d:%lf",&hours,&minutes,&seconds)==3) {
        const double end=3600.0*hours+60.0*minutes+seconds;
        if (end>0 && (s->duration<=0 || end<=s->duration+.1)) s->duration=end;
    }
    if (!(s->duration>0 && isfinite(s->duration)) || v->codecpar->width<=0 || v->codecpar->height<=0) goto failure;
    s->origin=v->start_time!=AV_NOPTS_VALUE ? v->start_time*av_q2d(v->time_base) :
        (s->fmt->start_time==AV_NOPTS_VALUE ? 0 : s->fmt->start_time/(double)AV_TIME_BASE);
    AVCodecParameters *par=s->stream->codecpar;
    const AVCodec *codec=avcodec_find_decoder(par->codec_id);
    if (!codec || !(s->codec=avcodec_alloc_context3(codec))) goto failure;
    if (avcodec_parameters_to_context(s->codec,par)<0) goto failure;
    s->codec->pkt_timebase=s->stream->time_base;
    s->codec->thread_count=(s->audio || mode==2) ? 1:3;
    s->codec->max_pixels=8192LL*8192;
    if (mode==0 && par->width>=1280 && (par->codec_id==AV_CODEC_ID_H264 || par->codec_id==AV_CODEC_ID_HEVC)) {
        if (av_hwdevice_ctx_create(&s->codec->hw_device_ctx,AV_HWDEVICE_TYPE_VIDEOTOOLBOX,NULL,NULL,0)>=0) {
            s->codec->get_format=preferred;
            s->codec->thread_count=1;
        }
    }
    if (avcodec_open2(s->codec,codec,NULL)<0) goto failure;
    s->pkt=av_packet_alloc();
    s->frame=av_frame_alloc();
    if (!s->pkt || !s->frame) goto failure;
    if (s->audio) {
        AudioStreamBasicDescription pcm={48000,kAudioFormatLinearPCM,
            kAudioFormatFlagIsSignedInteger|kAudioFormatFlagIsPacked,4,1,4,2,16,0};
        if (CMAudioFormatDescriptionCreate(NULL,&pcm,0,NULL,0,NULL,NULL,&s->audioDesc)!=noErr) goto failure;
    }
    meta[0]=v->codecpar->width; meta[1]=v->codecpar->height; meta[2]=s->fps;
    meta[3]=s->duration; meta[4]=audio>=0;
    s->first=1;
    return s;
failure:
    wr_close(s);
    return NULL;
}

int wr_seek(Source *s,double seconds,int fast) {
    if (!s || !isfinite(seconds)) return -1;
    double preroll=s->audio ? 0.12:0.0;
    double start=fmax(0,seconds-preroll);
    int64_t t=(int64_t)floor((start+s->origin)/av_q2d(s->stream->time_base)+0.00001);
    if (av_seek_frame(s->fmt,s->stream->index,t,AVSEEK_FLAG_BACKWARD)<0) {
        if (av_seek_frame(s->fmt,-1,0,AVSEEK_FLAG_BACKWARD)<0) return -1;
        start=0;
    }
    avcodec_flush_buffers(s->codec);
    av_packet_unref(s->pkt);
    av_frame_unref(s->frame);
    swr_free(&s->resample);
    s->next=start;
    s->draining=0;
    s->target=seconds;
    s->first=1;
    s->fast=fast;
    return 0;
}

static int receive(Source *s) {
    for (;;) {
        int r=avcodec_receive_frame(s->codec,s->frame);
        if (r==0) return 1;
        if (r==AVERROR_EOF) return 0;
        if (r!=AVERROR(EAGAIN) || s->draining) return -1;
        while ((r=av_read_frame(s->fmt,s->pkt))>=0 && s->pkt->stream_index!=s->stream->index)
            av_packet_unref(s->pkt);
        if (r<0 && r!=AVERROR_EOF) return -1;
        s->draining=r<0;
        r=avcodec_send_packet(s->codec,s->draining ? NULL:s->pkt);
        av_packet_unref(s->pkt);
        if (r<0 && r!=AVERROR_EOF) return -1;
    }
}


static CVPixelBufferRef pixelBuffer(Source *s) {
    AVFrame *f=s->frame;
    if (f->format==AV_PIX_FMT_VIDEOTOOLBOX && f->data[3]) {
        s->hardware=1;
        return CVPixelBufferRetain((CVPixelBufferRef)f->data[3]);
    }
    int w=f->width,h=f->height;
    int full=f->color_range==AVCOL_RANGE_JPEG;
    enum AVPixelFormat input=f->format;
    switch (input) {
        case AV_PIX_FMT_YUVJ420P: input=AV_PIX_FMT_YUV420P;full=1;break;
        case AV_PIX_FMT_YUVJ422P: input=AV_PIX_FMT_YUV422P;full=1;break;
        case AV_PIX_FMT_YUVJ444P: input=AV_PIX_FMT_YUV444P;full=1;break;
        default: break;
    }
    if (w<=0 || h<=0 || w>16384 || h>16384) return NULL;
    if (!s->pool || w!=s->poolWidth || h!=s->poolHeight || full!=s->poolFull) {
        if (s->pool) CVPixelBufferPoolRelease(s->pool);
        s->pool=NULL;
        const OSType fmt=full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
        NSDictionary *attrs=@{(id)kCVPixelBufferWidthKey:@(w),(id)kCVPixelBufferHeightKey:@(h),
            (id)kCVPixelBufferPixelFormatTypeKey:@(fmt),(id)kCVPixelBufferIOSurfacePropertiesKey:@{}};
        if (CVPixelBufferPoolCreate(NULL,NULL,(__bridge CFDictionaryRef)attrs,&s->pool)) return NULL;
        s->poolWidth=w;s->poolHeight=h;s->poolFull=full;
    }
    CVPixelBufferRef image=NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(NULL,s->pool,&image)) return NULL;
    s->scale=sws_getCachedContext(s->scale,w,h,input,w,h,AV_PIX_FMT_NV12,SWS_FAST_BILINEAR,NULL,NULL,NULL);
    if (!s->scale || CVPixelBufferLockBaseAddress(image,0)) {CVPixelBufferRelease(image);return NULL;}
    uint8_t *data[4]={CVPixelBufferGetBaseAddressOfPlane(image,0),CVPixelBufferGetBaseAddressOfPlane(image,1)};
    int stride[4]={(int)CVPixelBufferGetBytesPerRowOfPlane(image,0),(int)CVPixelBufferGetBytesPerRowOfPlane(image,1)};
    int rec709=f->colorspace==AVCOL_SPC_BT709 || (f->colorspace==AVCOL_SPC_UNSPECIFIED && h>=720);
    const int *matrix=sws_getCoefficients(rec709 ? SWS_CS_ITU709:SWS_CS_ITU601);
    sws_setColorspaceDetails(s->scale,matrix,full,matrix,full,0,1<<16,1<<16);
    int height=sws_scale(s->scale,(const uint8_t *const *)f->data,f->linesize,0,h,data,stride);
    CVPixelBufferUnlockBaseAddress(image,0);
    if (height!=h) {CVPixelBufferRelease(image);return NULL;}
    CVBufferSetAttachment(image,kCVImageBufferYCbCrMatrixKey,rec709 ?
        kCVImageBufferYCbCrMatrix_ITU_R_709_2 : kCVImageBufferYCbCrMatrix_ITU_R_601_4,kCVAttachmentMode_ShouldPropagate);
    return image;
}

static CMSampleBufferRef videoSample(Source *s,double seconds) {
    CVPixelBufferRef pb=pixelBuffer(s);
    if (!pb) return NULL;
    if (!s->videoDesc || !CMVideoFormatDescriptionMatchesImageBuffer(s->videoDesc,pb)) {
        if (s->videoDesc) CFRelease(s->videoDesc);
        s->videoDesc=NULL;
        CMVideoFormatDescriptionCreateForImageBuffer(NULL,pb,&s->videoDesc);
    }
    CMSampleBufferRef result=NULL;
    CMSampleTimingInfo timing={timestamp(1/s->fps),timestamp(fmax(0,seconds)),kCMTimeInvalid};
    if (s->videoDesc) CMSampleBufferCreateReadyWithImageBuffer(NULL,pb,s->videoDesc,&timing,&result);
    CVPixelBufferRelease(pb);
    if (result && s->first) {
        CFArrayRef a=CMSampleBufferGetSampleAttachmentsArray(result,true);
        if (a) CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(a,0),
                                    kCMSampleAttachmentKey_DisplayImmediately,kCFBooleanTrue);
    }
    return result;
}

static int audioSample(Source *s,double pts,CMSampleBufferRef *out) {
    AVFrame *f=s->frame;
    if (f->sample_rate<=0 || f->nb_samples<=0) return -1;
    if (!s->resample) {
        AVChannelLayout stereo=AV_CHANNEL_LAYOUT_STEREO;
        if (swr_alloc_set_opts2(&s->resample,&stereo,AV_SAMPLE_FMT_S16,48000,
              &f->ch_layout,f->format,f->sample_rate,0,NULL)<0 || swr_init(s->resample)<0) return -1;
    }
    const int capacity=swr_get_out_samples(s->resample,f->nb_samples);
    if (capacity<1 || capacity>48000*4) return -1;
    int16_t *pcm=malloc((size_t)capacity*4);
    if (!pcm) return -1;
    uint8_t *dst[1]={(uint8_t *)pcm};
    const int count=swr_convert(s->resample,dst,capacity,(const uint8_t *const*)f->extended_data,f->nb_samples);
    if (count<0) {free(pcm);return -1;}
    int skip=(int)llround(fmin(count,fmax(0,(s->target-pts)*48000.0)));
    if (skip>=count) {free(pcm);return 2;}
    CMBlockBufferRef data=NULL;
    OSStatus err=CMBlockBufferCreateWithMemoryBlock(NULL,pcm,(size_t)capacity*4,kCFAllocatorMalloc,NULL,
                         (size_t)skip*4,(size_t)(count-skip)*4,0,&data);
    if (err!=noErr) {free(pcm);return -1;}
    CMTime at=CMTimeMake(llround(pts*48000)+skip,48000);
    err=CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL,data,s->audioDesc,count-skip,at,NULL,out);
    CFRelease(data);
    return err==noErr ? 1:-1;
}

// Return an owned sample, EOF, error, or a skipped preroll frame. Swift checks
// the current seek generation between skipped frames instead of draining a GOP.
int wr_read(Source *s,CMSampleBufferRef *out) {
    *out=NULL;
    av_frame_unref(s->frame);
    int r=receive(s);
    if (r!=1) return r;
    AVFrame *f=s->frame;
    int64_t ts=f->best_effort_timestamp;
    double pts=ts==AV_NOPTS_VALUE ? s->next : ts*av_q2d(s->stream->time_base)-s->origin;
    if (s->audio) {
        if (!s->first && fabs(pts-s->next)<0.003) pts=s->next;
        s->next=pts+f->nb_samples/(double)MAX(f->sample_rate,1);
        r=audioSample(s,pts,out);
        if (r==1) s->first=0;
        return r;
    }
    // AVI streams without PTS use decode timestamps, delayed by the B-frame count.
    if (s->avi && f->pts==AV_NOPTS_VALUE && ts!=AV_NOPTS_VALUE)
        pts-=s->codec->has_b_frames/s->fps;
    if (s->first && !s->fast && pts+0.5/s->fps<s->target) {
        s->next=pts+1/s->fps;
        return 2;
    }
    s->next=pts+1/s->fps;
    *out=videoSample(s,pts);
    s->first=0;
    return *out ? 1:-1;
}
