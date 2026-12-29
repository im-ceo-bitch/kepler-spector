// Deterministic player input replay for the same C functions that iOS calls.
// Output: stereo f32le at 48 kHz and a CSV at 60 Hz. No prerecorded engine.
#include "DriveAudio.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
enum { RATE=60, N=48000/RATE };
int main(int argc,char **argv){
    assert(argc==4 || (argc==5 && !strcmp(argv[4],"--showcase")));
    const int feature=argc==5;
    FILE *in=fopen(argv[1],"rb"),*audio=fopen(argv[2],"wb"),*out=fopen(argv[3],"w");
    assert(in&&audio&&out);
    fseek(in,0,SEEK_END);
    long size=ftell(in);
    assert(size>4 && size<1048576);
    rewind(in);
    unsigned char *buffer=malloc((size_t)size);
    assert(buffer && (long)fread(buffer,1,(size_t)size,in)==size);
    assert(!sd_create(buffer,size-1));
    SDBus *b=sd_create(buffer,size);
    free(buffer);
    assert(b);
    fclose(in);
    fprintf(out,"t,y,lane,distance,kmh,rpm,gear,spin,yaw,steer,pitch,roll,throttle,brake,load,signal,shift,slip\n");
    SDState s=sd_initial();
    float l[N],r[N],mix[N*2],last=0,peak=0,maxstep=0,top=0;
    double sum=0;
    int shifts=0;
    const int frames=(feature?20:16)*RATE;
    for(int k=0;k<frames;k++){
        const float clock=(float)k/RATE;
        const float t=clock-(feature?4:0);
        const float gas=t>=.85f && t<8.8f ? 1:0;
        const float brake=t<10.6f?0:(t<11?.38f:(t<13?.76f:.91f));
        const float steer=(feature && clock>2.5f && clock<3.94f)?-.91f:(t>=5.5f && t<6.75f)?-1:((t>=8.5f && t<9.75f)?1:0);
        float since=t>=8.5f?t-8.5f:t-5.5f;
        int signal=since>=0 && since<2.3f && fmodf(since,.78f)<.41f?(t>=8.5f?1:-1):0;
        if(feature && clock>=2.5f && clock<4.75f)signal=fmodf(clock-2.5f,.78f)<.41f?-1:0;
        if(feature && clock>=17.6f)signal=fmodf(clock-17.6f,.78f)<.41f?2:0;
        if(feature && k==RATE*4)sd_horn(b);
        const float gear=s.gear;
        sd_advance(&s,1./RATE,gas,brake,steer);
        if(gear!=s.gear && t<8.8f) {printf("shift %.2fs D%.0f -> D%.0f\n",clock,gear,s.gear);shifts++;}
        sd_publish(b,s,signal);
        sd_mix(b,l,r,N);
        for(int i=0;i<N;i++){
            assert(isfinite(l[i])&&isfinite(r[i]));
            peak=fmaxf(peak,fmaxf(fabsf(l[i]),fabsf(r[i])));
            maxstep=fmaxf(maxstep,fabsf(l[i]-last)); last=l[i];
            sum+=l[i]*l[i]+r[i]*r[i];
            mix[i*2]=l[i];mix[i*2+1]=r[i];
        }
        assert(fwrite(mix,sizeof(float),N*2,audio)==N*2);
        top=fmaxf(top,s.speed*3.6f);
        fprintf(out,"%.6f,%.6f,%.6f,%.6f,%.5f,%.2f,%d,%.6f,%.6f,%.6f,%.6f,%.6f,%.2f,%.2f,%.3f,%d,%.3f,%.3f\n",
                clock,s.y,s.lane,s.distance,s.speed*3.6f,s.rpm,(int)s.gear,s.spin,s.yaw,s.steering,s.pitch,s.roll,s.throttle,brake,s.load,signal,s.shift,s.slip);
    }
    double rms=sqrt(sum/(2*N*frames));
    printf("max %.2f km/h; stopped at %.2f m; audio peak %.3f; RMS %.2f dBFS; max delta %.3f\n",top,s.distance,peak,20*log10(rms),maxstep);
    assert(peak<.96 && rms>.025 && rms<.22 && maxstep<.40);
    assert(top>80 && !s.finished && s.speed==0 && shifts>=2);
    sd_release(b);
    fclose(audio);fclose(out);
    return 0;
}
