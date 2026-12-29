#include "DriveAudio.h"
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>

enum { CYCLE = 1024, GRAIN = 32768, HORN = 19200, ROAD = 5 * CYCLE,
       AIR = ROAD + GRAIN, RUB = AIR + GRAIN, BEEP = RUB + GRAIN, BANK = BEEP + HORN };

enum { VOICES=4 };
typedef struct {
    unsigned key, write;
    int band;
    float level, pan, step, tyre, cutoff, engine, rumble, hiss;
    float phase, tread, air, filtered, ear[32];
} SDPassVoice;

/* One lock-free publication per source per video frame. A late producer never
   blocks the mixer, and a late mixer never plays a backlog of old controls. */
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Drive requires lock-free 64-bit stores");
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "Drive requires lock-free 32-bit stores");
struct SDBus {
    atomic_ullong frame;
    atomic_uint horn, retired;
    atomic_ullong scene[VOICES];
    unsigned owner[VOICES];
    SDPassVoice voices[VOICES];
    unsigned seen, pos, tick, lastSignal;
    float rpm, load, speed, pressure, slip, shift, phase, level, wobble;
    float tread, wind, scrub, pan, click, clickPitch, recent, tail, turbulence, exhaust, band, stop;
    float samples[BANK];
};

SDBus *sd_create(const void *data, size_t length) {
    if (!data || length != 4+2*BANK || memcmp(data,"SD01",4)) return NULL;
    SDBus *bus=calloc(1,sizeof *bus);
    if (!bus) return NULL;
    const uint8_t *bytes=(const uint8_t *)data+4;
    for (int i=0;i<BANK;i++) {
        int16_t pcm=(int16_t)(bytes[i*2] | (bytes[i*2+1]<<8));
        bus->samples[i]=(float)pcm/32768.0f;
    }
    bus->pos=HORN;
    bus->rpm=780;
    atomic_init(&bus->frame,780);
    atomic_init(&bus->horn,0);
    atomic_init(&bus->retired,0);
    for (int i=0;i<VOICES;i++) atomic_init(&bus->scene[i],0);
    return bus;
}
void sd_release(SDBus *bus) { free(bus); }
void sd_retire(SDBus *bus) {
    if (bus) atomic_store_explicit(&bus->retired,1,memory_order_release);
}
void sd_horn(SDBus *bus) {
    if (bus) atomic_fetch_add_explicit(&bus->horn,1,memory_order_relaxed);
}

static uint64_t bits(float x,float scale,int max,int shift) {
    return ((uint64_t)(sd_clamp(x*scale,0,(float)max)+.5f))<<shift;
}
void sd_publish(SDBus *bus, SDState v, int signal) {
    if (!bus) return;
    uint64_t frame=bits(v.rpm,1,8191,0) | bits(v.speed,16,1023,13)
        | bits(v.load,127,127,23) | bits(v.brake,127,127,30)
        | bits(v.slip,127,127,37) | bits(v.shift,127,127,44)
        | bits(v.lateralAcceleration+10,12,255,51) | ((uint64_t)(signal!=0)<<59);
    atomic_store_explicit(&bus->frame,frame,memory_order_release);
}
static inline float lerp(float a,float b,float p){return a+(b-a)*p;}
static inline float lookup(const float *bank,int offset,float pos,int mask) {
    int i=(int)pos;
    return lerp(bank[offset+(i&mask)],bank[offset+((i+1)&mask)],pos-(float)i);
}
static inline float wrap(float pos, float size) {return pos>=size ? pos-size : pos;}
static inline float limit(float x) {
    // Leave ordinary sound untouched. Compress only simultaneous extreme peaks.
    float excess=fabsf(x)-.73f;
    if(excess<=0) return x;
    return copysignf(.73f+.22f*excess/(.22f+excess),x);
}


/* Publish at most four nearby engines. Slot ownership persists through a pass,
   even when two cars exchange distance order. Only the producer reads owner[].
   One 64-bit snapshot contains all parameters of a voice, including identity. */
void sd_publish_traffic(SDBus *bus, const SDState *player, const SDTraffic *flow) {
    if (!bus) return;
    const int active=player && flow && player->started && !player->finished;
    uint64_t frames[VOICES]={0};
    unsigned owners[VOICES]={0};
    if (active) {
        int chosen[VOICES]={0};
        float best[VOICES]={1e5f,1e5f,1e5f,1e5f};
        const float origin=sd_center(player->y)+player->lane;
        const float heading=atanf(sd_slope(player->y))+player->yaw;
        const float cs=cosf(heading), sn=sinf(heading);
        for (int j=0;j<SD_CAP;j++) {
            const SDActor *a=&flow->cars[j];
            float dy=a->y-player->y;
            if (a->uid<=0 || fabsf(dy)>48.f) continue;
            float dx=sd_center(a->y)+a->lane-origin;
            float rank=dx*dx+dy*dy;
            if (!(rank<48.f*48.f)) continue;
            for (int i=0;i<VOICES;i++)
                if (bus->owner[i]==(unsigned)a->uid) rank*=.81f;
            for (int i=0;i<VOICES;i++) {
                if (best[i]<=rank) continue;
                for (int k=VOICES-1;k>i;k--) {
                    chosen[k]=chosen[k-1];
                    best[k]=best[k-1];
                }
                chosen[i]=j;
                best[i]=rank;
                break;
            }
        }
        // Reserve the retained voices first so a newcomer cannot steal one.
        for (int i=0;i<VOICES;i++) {
            if (best[i]>=1e5f) break;
            const unsigned uid=(unsigned)flow->cars[chosen[i]].uid;
            for (int k=0;k<VOICES;k++)
                if (bus->owner[k]==uid) owners[k]=uid;
        }
        for (int i=0;i<VOICES;i++) {
            if (best[i]>=1e5f) break;
            const SDActor *a=&flow->cars[chosen[i]];
            int slot=0;
            while (slot<VOICES && owners[slot]!=(unsigned)a->uid) slot++;
            if (slot==VOICES) {
                slot=0;
                while (slot<VOICES && owners[slot]) slot++;
                if (slot==VOICES) continue;
                owners[slot]=(unsigned)a->uid;
            }

            // Unit vector from listener to source. The finite emitter radius
            // prevents a singularity during near contact. Project velocities
            // separately because the two cars may be at different bends.
            const float dx=sd_center(a->y)+a->lane-origin, dy=a->y-player->y;
            const float range=sqrtf(1.8f+dx*dx+dy*dy);
            const float side=(cs*dx-sn*dy)/range;
            const float ahead=(sn*dx+cs*dy)/range;
            const float angle=atanf(sd_slope(a->y))+a->yaw;
            const float away=a->dir*(sinf(angle)*dx+cosf(angle)*dy)/range;
            const float gain=(1-sd_smooth((range-26.f)/22.f)) *
                (4.4f/sqrtf(7.8f+range*range))*(.92f+.08f*ahead);
            const float doppler=(343.f+player->speed*ahead)/
                (343.f+sd_clamp(a->speed,0,64)*away);
            // Bits 0..15 are the oscillator key, zero is reserved for silence.
            frames[slot]=1u+((unsigned)a->uid%65535u);
            frames[slot]|=bits((float)a->model,1,3,16)
                | bits(a->speed,8,511,18) | bits(gain,800,1023,27)
                | bits(side+1,255,510,37) | bits(doppler-.5f,1024,1023,46)
                | bits(away+1,7,14,56) | bits(a->acceleration+4,2,15,60);
        }
    }
    for (int i=0;i<VOICES;i++) {
        bus->owner[i]=owners[i];
        atomic_store_explicit(&bus->scene[i],frames[i],memory_order_release);
    }
}

/* Passing tyres and the exhaust are sampled from the same 48 kHz sound
   design bank as the player, with different grain offsets and order ranges.
   Work is bounded independently of traffic density and audio buffer length. */
typedef struct {
    float level, pan, step, tyre, cutoff, engine, rumble, hiss;
    int band;
} SDPassTarget;

static SDPassTarget pass_target(SDPassVoice *v, uint64_t f) {
    SDPassTarget t={0};
    const unsigned key=(unsigned)(f&65535u);
    if (v->key!=key && v->level>.0002f) {
        // When the fourth, quietest car leaves the audible set, fade it
        // before reseeding instead of restarting a waveform mid-cycle.
        t.level=0;
        t.pan=v->pan;
        t.step=v->step;
        t.tyre=v->tyre;
        t.engine=v->engine;
        t.rumble=v->rumble;
        t.hiss=v->hiss;
        t.cutoff=v->cutoff;
        t.band=v->band;
        return t;
    }
    if (!key) {
        v->key=0;
        v->level=0;
        return t;
    }
    const int model=(int)((f>>16)&3u);
    const float speed=(float)((f>>18)&511u)*.125f;
    const float doppler=(float)((f>>46)&1023u)/1024.f+.5f;
    const float rear=(float)((f>>56)&15u)/14.f;
    const float acceleration=(float)(f>>60)*.5f-4.f;
    const float pull=sd_smooth(.42f*acceleration);
    const float braking=sd_smooth(-.25f*acceleration);
    const float drive=sd_clamp(speed/30.f,0,1.45f);
    const float motion=sd_smooth(speed*.21f);
    const float weight=model==3?1.13f:(model==2?.96f:1.f);
    const float variation=.94f+.001f*(float)((key*73u)%121u);
    const float rpm=770.f+motion*(490.f+33.f*speed)+pull*635.f;
    t.level=(float)((f>>27)&1023u)/800.f;
    t.pan=(float)((f>>37)&511u)/255.f-1;
    t.step=rpm*(1024.f/(120*48000))*variation*doppler/weight;
    t.tyre=(.181f+.155f*drive)*doppler*variation;
    t.engine=(.046f+.035f*rear+.019f*drive+.063f*pull-.018f*braking)*weight;
    t.rumble=(.035f*motion+.099f*drive)*weight;
    t.hiss=((.022f+.043f*braking)*motion+.126f*drive*drive)*(1.04f-.25f*rear);
    t.cutoff=.12f+.37f*sd_clamp(t.level,0,1);
    t.band=(1+model%3)*CYCLE;
    if (key!=v->key) {
        memset(v,0,sizeof *v);
        v->key=key;
        v->pan=t.pan;
        v->step=t.step;
        v->tyre=t.tyre;
        v->cutoff=t.cutoff;
        v->band=t.band;
        v->phase=(float)((key*701u)&(CYCLE-1));
        v->tread=(float)((key*11353u)&(GRAIN-1));
        v->air=(float)((key*7151u)&(GRAIN-1));
    }
    return t;
}

static inline void pass_sample(const float *bank, SDPassVoice *v,
                               const SDPassTarget *t, float *left, float *right) {
    v->level=lerp(v->level,t->level,t->level==0?.004f:.0014f);
    if (v->level<.000001f && t->level==0) { v->level=0; return; }
    v->pan=lerp(v->pan,t->pan,.0018f);
    v->step=lerp(v->step,t->step,.0016f);
    v->tyre=lerp(v->tyre,t->tyre,.0016f);
    v->engine=lerp(v->engine,t->engine,.0012f);
    v->rumble=lerp(v->rumble,t->rumble,.0012f);
    v->hiss=lerp(v->hiss,t->hiss,.0012f);
    v->cutoff=lerp(v->cutoff,t->cutoff,.0012f);
    float motor=lookup(bank,v->band,v->phase,CYCLE-1);
    float grit=lookup(bank,ROAD,v->tread,GRAIN-1);
    float air=lookup(bank,AIR,v->air,GRAIN-1);
    float tread=lookup(bank,RUB,v->tread+4329.f,GRAIN-1);
    v->phase=wrap(v->phase+v->step,CYCLE);
    v->tread=wrap(v->tread+v->tyre,GRAIN);
    v->air=wrap(v->air+.87f*v->tyre,GRAIN);
    float mono=v->engine*motor*(1+.17f*air)
             + v->rumble*(.74f*grit+.57f*air)+v->hiss*tread;
    v->filtered=lerp(v->filtered,mono,v->cutoff);
    // Interaural delay spans up to 24 samples (0.50 ms). Fractional reads
    // prevent clicks while the source crosses the listener's centre line.
    v->ear[v->write]=v->filtered;
    const float pos=(float)(v->write+32)-12.f;
    const float delta=12.f*v->pan;
    const float level=v->level*(1.20f-.11f*v->pan*v->pan);
    *left+=level*(1-.51f*v->pan)*lookup(v->ear,0,pos-delta,31);
    *right+=level*(1+.51f*v->pan)*lookup(v->ear,0,pos+delta,31);
    v->write=(v->write+1)&31u;
}

void sd_mix(SDBus *b, float *l, float *r, uint32_t count) {
    if (!b || !l || !r || !count) return;
    if (atomic_load_explicit(&b->retired,memory_order_acquire)) {
        memset(l,0,(size_t)count*sizeof *l);
        memset(r,0,(size_t)count*sizeof *r);
        return;
    }
    const uint64_t f=atomic_load_explicit(&b->frame,memory_order_acquire);
    const float rpm=sd_clamp((float)(f&8191),680,7200);
    const float speed=(float)((f>>13)&1023)*(1.f/16.f);
    const float load=(float)((f>>23)&127)*(1.f/127.f);
    const float brake=(float)((f>>30)&127)*(1.f/127.f);
    const float slip=(float)((f>>37)&127)*(1.f/127.f);
    const float shift=(float)((f>>44)&127)*(1.f/127.f);
    const float pan=sd_clamp(((float)((f>>51)&255)/12-10)*.022f,-.17f,.17f);
    const unsigned signal=(unsigned)(f>>59);
    const unsigned horn=atomic_load_explicit(&b->horn,memory_order_relaxed);
    if (horn!=b->seen) {
        b->seen=horn;
        if (b->pos==HORN) b->pos=0;
    }
    if(b->lastSignal!=signal) {
        b->lastSignal=signal;
        b->tick=0;
        b->click=signal?.039f:.024f;
        b->clickPitch=signal?.172f:.133f;
    }
    // Start immediately in the current gear when the player unmutes at speed.
    if (b->level==0) { b->rpm=rpm; b->speed=speed; b->load=load; }
    const float *bank=b->samples;
    SDPassTarget targets[VOICES];
    int audible[VOICES], countAudible=0;
    for (int j=0;j<VOICES;j++) {
        uint64_t frame=atomic_load_explicit(&b->scene[j],memory_order_acquire);
        targets[j]=pass_target(&b->voices[j],frame);
        if (b->voices[j].key) audible[countAudible++]=j;
    }
    for (uint32_t i=0;i<count;i++) {
        b->rpm=lerp(b->rpm,rpm,.0016f);
        b->speed=lerp(b->speed,speed,.0009f);
        b->load=lerp(b->load,load,.00125f);
        b->pressure=lerp(b->pressure,brake,.001f);
        b->slip=lerp(b->slip,slip,.0012f);
        b->shift=lerp(b->shift,shift,.002f);
        b->pan=lerp(b->pan,pan,.0006f);
        b->level=lerp(b->level,1,.0012f);
        const float v=sd_clamp(b->speed/30,0,1.35f);
        const float run=sd_smooth(b->speed*.52f);
        const float high=sd_clamp((b->rpm-780)/4930,0,1);
        const float trans=high*3.9999f;
        const int band=(int)trans;
        float cycle=lerp(lookup(bank,band*CYCLE,b->phase,CYCLE-1),
                         lookup(bank,(band+1)*CYCLE,b->phase,CYCLE-1),trans-band);
        // Advance by crank angle, not by the age of a sound clip.
        const float air=lookup(bank,AIR,b->wind,GRAIN-1);
        b->wobble=lerp(b->wobble,air,.0014f);
        b->phase=wrap(b->phase+b->rpm*(1024.f/(120*48000))*(1+.36f*b->wobble),CYCLE);
        float power=.109f+.054f*high+(.177f+.150f*high)*b->load;
        float motor=cycle*power*(1-.29f*b->shift);
        // Broadband intake/exhaust in addition to the harmonic order spectrum.
        // Advect a different grain through a low, breathing exhaust resonance.
        float intake=lookup(bank,ROAD,b->turbulence,GRAIN-1);
        b->turbulence=wrap(b->turbulence+.085f+.24f*high,GRAIN);
        float feedback=(intake-b->exhaust-.55f*b->band);
        float resonance=.021f+.036f*high;
        b->band+=resonance*feedback;
        b->exhaust+=resonance*b->band;
        float growl=.36f*intake+.64f*b->exhaust;
        motor=motor*(.91f+.035f*growl);
        motor+=(.026f+.099f*b->load)*growl*(1+cycle);
        motor+=.066f*b->load*air*(.7f+cycle);
        motor+=.023f*(1-high)*cycle*cycle*cycle;
        // The coast-to-stop transition has a short, damped pad rub.
        float pad=sd_smooth(b->speed/.55f)*sd_smooth((5.f-b->speed)/4.f);
        b->stop=lerp(b->stop,pad*b->pressure,.00083f);
        motor+=b->stop*.042f*lookup(bank,RUB,b->scrub+3765,GRAIN-1);
        // Reduce bass-only dependence on phone speakers, keep headroom for the horn.
        motor+=.28f*(motor*motor-b->recent);
        b->recent=lerp(b->recent,motor*motor,.003f);
        const float asphalt=.140f*v+.033f*run;
        const float wind=.136f*v*v;
        const float scrub=(.061f*b->pressure+.081f*b->slip)*run;
        float body=0;
        if (b->pos<HORN) body+=.41f*bank[BEEP+b->pos++];
        if (b->click>.00005f) {
            float t=(float)b->tick++*b->clickPitch;
            body+=b->click*(sinf(t)+.35f*sinf(2.63f*t));
            b->click*=.994f;
        }
        b->tail=lerp(b->tail,motor,.245f);
        body+=.82f*motor+.18f*b->tail;
        float roadL=asphalt*lookup(bank,ROAD,b->tread,GRAIN-1);
        float roadR=asphalt*lookup(bank,ROAD,b->tread+17231,GRAIN-1);
        float rubL=scrub*lookup(bank,RUB,b->scrub,GRAIN-1);
        float rubR=scrub*lookup(bank,RUB,b->scrub+7229,GRAIN-1);
        float airR=lookup(bank,AIR,b->wind+25519,GRAIN-1);
        float envL=(roadL+rubL)*(1+b->pan)+air*wind;
        float envR=(roadR+rubR)*(1-b->pan)+airR*wind;
        float localL=body+.83f*envL+.17f*envR;
        float localR=body+.83f*envR+.17f*envL;
        for (int n=0;n<countAudible;n++) {
            int j=audible[n];
            pass_sample(bank,&b->voices[j],&targets[j],&localL,&localR);
        }
        l[i]=limit(b->level*localL);
        r[i]=limit(b->level*localR);
        b->tread=wrap(b->tread+.13f+.22f*v,GRAIN);
        b->wind=wrap(b->wind+.298f+.044f*v,GRAIN);
        b->scrub=wrap(b->scrub+.22f+.109f*v,GRAIN);
    }
}
