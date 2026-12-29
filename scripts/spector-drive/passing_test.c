/* Render through the 48 kHz iOS mixer. Subtract an otherwise identical mix
   of the player to measure just the traffic, without exposing test hooks. */
#include "DriveAudio.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { HZ=48000, RATE=60, N=HZ/RATE };
typedef struct {double left, right, far; float peak, step; int before, after;} Meter;

static Meter crossing(const unsigned char *bank, size_t bytes, int side, int oncoming, int dense) {
    SDBus *full=sd_create(bank,bytes), *dry=sd_create(bank,bytes);
    assert(full && dry);
    SDState s=sd_initial();
    s.speed=oncoming ? 28 : 35;
    s.rpm=2450;
    s.load=.51f;
    s.lane=side<0 && !oncoming?5.4f:1.8f;
    SDTraffic t={0};
    float left[N],right[N],l0[N],r0[N],last=0;
    Meter m={0};
    int count=0;
    for (int k=-2*RATE;k<3*RATE;k++) {
        const float time=(float)k/RATE;
        s.y=123.f+time*s.speed;
        s.started=k>-2*RATE;
        s.finished=k>2*RATE;
        for (int j=0;j<(dense?SD_CAP:1);j++) {
            SDActor *a=&t.cars[j];
            a->uid=dense?1+j+SD_CAP*((k+2*RATE)/11):47;
            a->speed=(oncoming?29:20)+(dense?(j%5):0);
            a->lane=s.lane+3.6f*side;
            a->dir=oncoming?-1:1;
            a->model=j%4;
            a->acceleration=dense?(j%8)-4:0;
            a->y=123.f+time*a->dir*a->speed;
            if (dense) {
                a->y=s.y+(float)(j-4)*3.8f;
                a->lane=(j%4-1.5f)*3.6f;
            }
        }
        if (dense && k==0) {sd_horn(full);sd_horn(dry);}
        sd_publish(full,s,0);
        sd_publish(dry,s,0);
        sd_publish_traffic(full,&s,&t);
        sd_publish_traffic(dry,&s,NULL);
        // Include non-power-of-two blocks and a short tail, as in AVAudio.
        for (int p=0;p<N;) {
            const unsigned n=(N-p)<257?(unsigned)(N-p):257u;
            sd_mix(full,left+p,right+p,n);
            sd_mix(dry,l0+p,r0+p,n);
            p+=(int)n;
        }
        for (int i=0;i<N;i++) {
            const float l=left[i]-l0[i], r=right[i]-r0[i];
            const float now=time+(float)i/HZ;
            assert(isfinite(left[i]) && isfinite(right[i]));
            assert(fabsf(left[i])<.951f && fabsf(right[i])<.951f);
            if (!s.started || now>2.4f) assert(l==0 && r==0);
            if (fabsf(now)<.08f) {
                m.left+=l*l;
                m.right+=r*r;
                count++;
            }
            if (now<-.65f) m.far+=l*l+r*r;
            float mono=.5f*(l+r);
            if (last<=0 && mono>0) {
                if (now>-.46f && now<-.09f) m.before++;
                if (now>.09f && now<.46f) m.after++;
            }
            m.peak=fmaxf(m.peak,fmaxf(fabsf(l),fabsf(r)));
            m.step=fmaxf(m.step,fabsf(mono-last));
            last=mono;
        }
    }
    sd_release(full);
    sd_release(dry);
    m.left=sqrt(m.left/count);
    m.right=sqrt(m.right/count);
    m.far=sqrt(m.far/(2*1.35*HZ));
    return m;
}

static void whole_route(const unsigned char *bank, size_t bytes) {
    SDState s=sd_initial();
    SDTraffic traffic=sd_traffic_initial();
    SDBus *full=sd_create(bank,bytes), *dry=sd_create(bank,bytes);
    assert(full && dry);
    float left[N],right[N],l0[N],r0[N];
    double power=0, trafficPower=0;
    float peak=0, delta=0, previous=0, maxPassing=0;
    int frames=0;
    for (;frames<RATE*300 && !s.finished;frames++) {
        const float time=(float)frames/RATE;
        const float steer=time>=6.f && time<7.66f?-1:0;
        sd_drive(&s,&traffic,1./RATE,1,0,steer);
        int signal=steer!=0 && fmodf(time-6,.78f)<.41f?-1:0;
        sd_publish(full,s,signal);
        sd_publish(dry,s,signal);
        sd_publish_traffic(full,&s,&traffic);
        sd_mix(full,left,right,N);
        sd_mix(dry,l0,r0,N);
        double local=0;
        for (int i=0;i<N;i++) {
            assert(isfinite(left[i]) && isfinite(right[i]));
            float dl=left[i]-l0[i],dr=right[i]-r0[i];
            local+=dl*dl+dr*dr;
            power+=left[i]*left[i]+right[i]*right[i];
            peak=fmaxf(peak,fmaxf(fabsf(left[i]),fabsf(right[i])));
            delta=fmaxf(delta,fabsf(left[i]-previous));
            previous=left[i];
        }
        trafficPower+=local;
        maxPassing=fmaxf(maxPassing,sqrtf((float)local/(2*N)));
    }
    printf("actual route %d passes, %d contacts, %.2f s, peak %.4f, max delta %.4f, RMS %.2f dBFS, traffic %.2f dBFS, peak traffic block %.3f\n",
           traffic.passes,traffic.contacts,(float)frames/RATE,peak,delta,
           10*log10(power/(2.*N*frames)),10*log10(trafficPower/(2.*N*frames)),maxPassing);
    assert(s.finished && traffic.passes>0);
    assert(peak<.95f && delta<.35f && maxPassing>.015f);
    assert(trafficPower>power*.002 && trafficPower<power*.32);
    sd_release(full);
    sd_release(dry);
}

int main(int argc,char **argv) {
    assert(argc==2);
    FILE *f=fopen(argv[1],"rb");
    assert(f);
    fseek(f,0,SEEK_END);
    long n=ftell(f);
    assert(n>5*1024*2 && n<1048576);
    rewind(f);
    unsigned char *bank=malloc((size_t)n);
    assert(bank && fread(bank,1,(size_t)n,f)==(size_t)n);
    fclose(f);
    whole_route(bank,(size_t)n);
    for (int i=0;i<3;i++) {
        int side=i==1?1:-1;
        Meter m=crossing(bank,(size_t)n,side,i==2,0);
        printf("case %d traffic RMS L %.4f R %.4f, far %.5f, peak %.4f, max delta %.4f\n",
               i,m.left,m.right,m.far,m.peak,m.step);
        assert((side<0?m.left:m.right)>1.7*(side<0?m.right:m.left));
        assert(fmax(m.left,m.right)>.012 && fmax(m.left,m.right)<.12);
        assert(m.far<.4*fmax(m.left,m.right));
        assert(m.step<.08);
    }
    Meter stress=crossing(bank,(size_t)n,-1,1,1);
    printf("dense turnover peak %.4f, max delta %.4f\n",stress.peak,stress.step);
    assert(stress.step<.10);
    // A single order and silent tyres isolate Doppler from broadband noise.
    memset(bank+4,0,(size_t)n-4);
    for (int i=0;i<5*1024;i++) {
        int v=(int)(15500*sin(6.28318530718*4.*i/1024.));
        bank[4+i*2]=(unsigned char)v;
        bank[5+i*2]=(unsigned char)((unsigned)v>>8);
    }
    Meter pitch=crossing(bank,(size_t)n,-1,1,0);
    printf("oncoming test tone cycles in each 370 ms window: approach %d, recede %d\n",
           pitch.before,pitch.after);
    assert(pitch.before>1.25*pitch.after && pitch.before<1.55*pitch.after);
    free(bank);
    return 0;
}
