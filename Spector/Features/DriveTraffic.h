#ifndef SPECTOR_DRIVE_TRAFFIC_H
#define SPECTOR_DRIVE_TRAFFIC_H
#include "DriveDynamics.h"
#include <stdint.h>

/*
   Four lanes in road coordinates. +Y outbound, right hand traffic. A driver
   sees positive lane distance to their right on either carriageway. Planning
   is at 10 Hz, dynamics, lights, occupancy and pass detection run at 120 Hz.
   No heap, timers, global random state or frame-rate-dependent decisions.
 */
#define SD_CAP 24
#define SD_OUTBOUND 16
typedef struct {
    float y, lane, speed, yaw, spin, steer, brake, signal;
    int dir, model, color, uid;
    float acceleration, desired, cruise, headway, bias, phase, spinRate;
    float cooldown, wait, duration, progress, signalTime;
    int side, intent; /* side = 0 passing, 1 cruising. intent relative to driver */
    int scored, eligible, clearLeft, touched;
} SDActor;

typedef struct {
    SDActor cars[SD_CAP];
    int passes, contacts, lastPass;
    float assist;
    int changes, returns;
    uint32_t rng;
    int serial;
} SDTraffic;

static inline SDActor sd_actor(const SDTraffic *t, int i) {
    const SDActor invalid = {0};
    return t && i >= 0 && i < SD_CAP ? t->cars[i] : invalid;
}

static inline float sdt_random(SDTraffic *t) {
    uint32_t x = t->rng;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    t->rng = x;
    return (float)(x >> 8) * (1.0f/16777216.0f);
}
static inline float sdt_lane(int side) { return side ? 5.4f : 1.8f; }

static inline void sdt_spawn(SDTraffic *t, int i, float y, int side, float speed) {
    static const float radius[] = {.34888f, .331f, .32932f, .3830975f};
    SDActor a = {0};
    a.dir = i < SD_OUTBOUND ? 1 : -1;
    a.uid = ++t->serial;
    a.model = (int)(sdt_random(t)*4);
    a.color = (int)(sdt_random(t)*8);
    /* Select finishes once, off camera. Score nearby cars and the gaps as
       projected 12 seconds ahead. Keep paint choices independent of the
       planning RNG so palette changes never alter passing decisions. */
    if (a.uid<=SD_CAP) {
        static const unsigned char launch[SD_CAP][2] = {
            {2,1},{0,2},{1,5},{3,0},{1,6},{2,7},{0,3},{2,4},
            {0,0},{3,1},{2,5},{1,2},{2,6},{0,1},{2,7},{3,4},
            {1,0},{1,5},{2,3},{1,5},{1,4},{0,6},{0,4},{0,7}
        };
        a.model=launch[i][0]; a.color=launch[i][1];
    } else {
        float penalties[8]={0};
        for (int j=0;j<SD_CAP;j++) {
            const SDActor *b=&t->cars[j];
            if (i==j) continue;
            float now=b->y-y, later=now+12*(b->dir*b->speed-a.dir*speed);
            float distance=fminf(fabsf(now),fabsf(later));
            if (a.dir==b->dir && now*later<0) distance=0;
            if (distance>160) continue;
            float weight=(1-distance/160.f)*(a.dir==b->dir?1.f:.35f);
            if (b->model==a.model) weight*=2.7f;
            penalties[b->color]+=weight;
            if (b->color==0 || b->color==7) penalties[7-b->color]+=weight;
        }
        int seed=a.color;
        for (int k=1;k<8;k++) {
            int key=(seed+3*k)%8;
            if (penalties[key]+.08f<penalties[a.color]) a.color=key;
        }
    }
    a.y = y;
    a.side = side;
    a.bias = (sdt_random(t)-.5f)*.21f;
    a.lane = a.dir*(sdt_lane(side) + a.bias);
    a.phase = 6.2831853f*sdt_random(t);
    a.headway = 1.12f + sdt_random(t)*.51f;
    a.spinRate = 1.0f/radius[a.model];
    a.spin = a.phase;
    a.cooldown = .58f + 1.65f*sdt_random(t);
    a.duration = 2.77f + .75f*sdt_random(t);
    a.cruise = speed;
    a.speed = speed;
    t->cars[i] = a;
}

static inline SDTraffic sd_traffic_initial(void) {
    SDTraffic t = {0};
    t.rng = UINT32_C(0x85a4c013);
    /* Deliberate opening composition: a slower outside lane, an open passing
       gap at launch, and a quicker follower preparing to pass well ahead. */
    static const short initial[SD_CAP][3] = {
        {  32,1,15}, {  74,0,24}, { 105,1,20}, { 161,1,26},
        { 214,1,18}, { 278,0,25}, { 290,1,16}, { 341,1,22},
        { -45,1,18}, {-113,1,22}, {-162,0,26}, {-171,1,17},
        {-237,1,18}, {-294,0,27}, {-328,1,24}, {-253,0,24},
        {  64,1,24}, { 138,0,30}, { 163,1,17}, { 234,1,21},
        { 324,0,26}, { 306,1,20}, {-106,1,20}, { -45,0,27}
    };
    for (int i = 0; i < SD_CAP; ++i)
        sdt_spawn(&t,i,initial[i][0],initial[i][1],initial[i][2]);
    return t;
}

/* An announced turn reserves space before lane entry. Once the rear axle
   clears the broken line, release the previous lane for the following car. */
static inline int sdt_occupies(const SDActor *a, int side) {
    return (a->side == side && a->progress < .84f) ||
           (a->intent != 0 && a->side + a->intent == side);
}

static inline void sdt_recycle(SDTraffic *t, int i, float playerY) {
    SDActor *a = &t->cars[i];
    float relative = a->y-playerY;
    if (relative >= -335 && relative <= 390) return;
    int ahead = relative < 0 ? 1 : -1;
    int bestSide = 1;
    float bestY = 0, score = -1000, bestGap = 0;
    /* Re-enter at the opposite, screened end of the corridor. A rejected slot
       stays off camera and retries, rather than jumping into an occupied gap. */
    int prefer = sdt_random(t) < .72f;
    float offset = sdt_random(t)*16;
    for (int j=0;j<16;j++) {
        int side = j%2;
        float y = playerY + ahead*(212 + 14*(j/2) + offset);
        float gap = 1000;
        for (int k=0;k<SD_CAP;k++) {
            const SDActor *b = &t->cars[k];
            if (i==k || a->dir!=b->dir || !sdt_occupies(b,side)) continue;
            gap = fminf(gap,fabsf(b->y-y));
        }
        float value=fminf(gap,68)+(side==prefer ? 20 : 0)+sdt_random(t)*12;
        if (value>score) { score=value; bestY=y; bestSide=side; bestGap=gap; }
    }
    if (bestGap<31) return;
    float speed=bestSide ? 14.4f+9.7f*sdt_random(t) : 23.2f+7.4f*sdt_random(t);
    /* Entering behind a queue: join it at the trailing car's speed. */
    sdt_spawn(t,i,bestY,bestSide,speed);
    for (int k=0;k<SD_CAP;k++) {
        SDActor *b=&t->cars[k];
        if (k==i || b->dir!=a->dir || !sdt_occupies(b,bestSide)) continue;
        float dy = (b->y-bestY)*a->dir;
        if (dy>0 && dy<65) a->speed=fminf(a->speed,b->speed+.17f*(dy-28));
        if (dy<0 && dy>-54) a->speed=fmaxf(a->speed,b->speed-.15f*(-dy-18));
    }
}

typedef struct { float front, speed, back, rearSpeed; } SDTGaps;
static inline SDTGaps sdt_gaps(const SDTraffic *t, const SDState *p, const SDActor *a, int side) {
    SDTGaps g={1000,40,1000,0};
    for (int j=0;j<SD_CAP;j++) {
        const SDActor *b=&t->cars[j];
        if (a==b || a->dir!=b->dir || !sdt_occupies(b,side)) continue;
        float d=(b->y-a->y)*a->dir;
        if (d>0 && d<g.front) { g.front=d; g.speed=b->speed; }
        if (d<=0 && -d<g.back) { g.back=-d; g.rearSpeed=b->speed; }
    }
    if (a->dir>0) {
        float lane=sdt_lane(side);
        float predicted=p->lane+.55f*p->speed*sinf(p->yaw);
        if (fabsf(p->lane-lane)<2.42f || fabsf(predicted-lane)<2.28f) {
            float d=p->y-a->y;
            if (d>0 && d<g.front) { g.front=d; g.speed=p->speed; }
            if (d<=0 && -d<g.back) { g.back=-d; g.rearSpeed=p->speed; }
        }
    }
    return g;
}
static inline int sdt_safe(SDTGaps gap, float v) {
    /* Test both gaps through indicator lead-in and across the dashed line.
       Additional clearance is required for a fast car approaching from behind. */
    float lead = fmaxf(0,v-gap.speed), rear = fmaxf(0,gap.rearSpeed-v);
    return gap.front>9 + .74f*v+2.35f*lead &&
           gap.back>10 + .57f*gap.rearSpeed + 3.4f*rear;
}

/* Car-following uses a dynamic time gap and relative speed. The stopping
   envelope caps that response when the leader brakes sharply or a new
   vehicle cuts into a driver's reserved lane. */
static inline float sdt_follow(float v, float headway, SDTGaps g) {
    float rel=v-g.speed, freeSpace=g.front-5.1f;
    /* Leave a pull-out gap behind a stopped car. Otherwise an immobile
       queue would have no longitudinal room to enter an open passing lane. */
    float pullout=8*(1-sd_smooth(g.speed*.18f));
    float response=.31f*(freeSpace-3.2f-pullout-headway*v)-.81f*rel;
    if (rel>0)
        response=fminf(response,(freeSpace-4-.33f*v)>rel*rel/7.2f ?
                       2.5f : -rel*rel/(2*fmaxf(.2f,freeSpace-2-.2f*v)));
    return response;
}

static inline void sdt_plan(SDTraffic *t, const SDState *p, SDActor *a) {
    SDTGaps here=sdt_gaps(t,p,a,a->side);
    SDTGaps there=sdt_gaps(t,p,a,!a->side);
    float desiredSpeed=a->cruise+.77f*sinf(.163f*p->elapsed+a->phase)
                         +.39f*cosf(.067f*p->elapsed+2.31f*a->phase);
    float v=a->speed;
    if (!a->intent && a->cooldown<=0 && sdt_safe(there,v)) {
        int wantPass = a->side && (v>2 || here.front>14) && here.front < 22+2.57f*v &&
                      here.speed+1.43f<desiredSpeed && there.front>here.front+8;
        int yielding = !a->side && here.back<85 && here.rearSpeed+1.4f>v;
        int keepRight = !a->side && (yielding || there.front>19+2.49f*v ||
                         there.speed>desiredSpeed-.14f);
        if (wantPass || keepRight) {
            a->intent=a->side ? -1 : 1;
            a->wait=.84f+.37f*sdt_random(t);
            a->signalTime=0;
        }
    }
    if (a->intent && a->wait>0 && !sdt_safe(there,v)) {
        a->intent=0; a->wait=0; a->cooldown=.8f;
    }
    float accel=sd_clamp((desiredSpeed-v)*.83f,-2.4f,2.12f);
    if (a->progress<.68f) {
        float follow=sdt_follow(v,a->headway,here);
        if (a->intent && a->wait<=0 && here.front>5.85f && v<2.75f) {
            /* Move out at walking pace while signalling. Never pull through
               a blocked lane, or translate sideways at a standstill. */
            follow=fmaxf(follow,(2.6f-v)*.9f);
        }
        accel=fminf(accel,follow);
    }
    if (a->intent) accel=fminf(accel,sdt_follow(v,a->headway,there));
    a->desired=sd_clamp(accel,-8.7f,2.12f);
}

static inline void sdt_motion(SDTraffic *t, SDActor *a) {
    const float dt=1.0f/120;
    static const float wheelbase[4]={2.962f,2.775f,2.865f,2.684f};
    float jerkDown=a->desired< -5 ? 31 : 5.2f;
    a->acceleration+=sd_clamp(a->desired-a->acceleration,-jerkDown*dt,3.84f*dt);
    float old=a->speed;
    a->speed=fmaxf(0,old+a->acceleration*dt);
    float v=.5f*(old+a->speed);
    float brake=a->acceleration < -.68f || a->speed < .32f ? 1.f : 0.f;
    a->brake=sd_approach(a->brake,brake,.065f,dt);
    if (a->cooldown>0) a->cooldown-=dt;
    float dxPerMetre=0;
    a->signal=0;
    if (a->intent) {
        float time=a->signalTime;
        a->signalTime+=dt;
        if (fmodf(time,.78f)<.4f) a->signal=(float)a->intent;
        if (a->wait>0) a->wait=fmaxf(0,a->wait-dt);
        else {
            float rate=fminf(1/a->duration,v*.067f);
            float u=a->progress=fminf(1,a->progress+dt*rate);
            /* Fifth order lane change with zero endpoint velocity and jerk-
               limited entry/exit. Position derivative gives actual wheel yaw. */
            float fraction=u*u*u*(10+u*(6*u-15));
            /* dx/ds remains defined while stopped mid-manoeuvre. */
            float stepPerMetre=v>.12f ? rate/v : .067f;
            dxPerMetre=a->intent*3.6f*(30*u*u*(1-u)*(1-u))*stepPerMetre;
            a->lane=a->dir*(sdt_lane(a->side)+a->bias+a->intent*3.6f*fraction);
            if (u>=1) {
                if (a->intent>0) t->returns++; else t->changes++;
                a->side+=a->intent;
                a->intent=0; a->progress=0; a->cooldown=1.55f;
            }
        }
    }
    float k=sd_slope(a->y), c=1/sqrtf(1+k*k);
    float yaw=asinf(sd_clamp(dxPerMetre*c,-.46f,.46f));
    float cosine=c*(cosf(yaw)-k*sinf(yaw));
    float curvature=sd_bend(a->y)*a->dir*cosine*c*c;
    float target=sd_clamp(atanf(wheelbase[a->model]*(curvature+(yaw-a->yaw)/(dt*fmaxf(v,1)))),-.45f,.45f);
    a->steer+=sd_clamp(target-a->steer,-dt*2.4f,dt*2.4f);
    a->yaw=yaw;
    a->y+=dt*v*a->dir*cosine;
    a->spin+=dt*v*a->spinRate;
    if (a->spin>=6.2831853f) a->spin-=6.2831853f;
}

/* Soft intervention only when a predicted side impact or a closing lead car
   would otherwise leave too little space for a human to react. The throttle
   is reduced before braking. Steering back into a safe gap is never locked. */
static inline void sdt_protect(SDTraffic *t,const SDState *s,float *gas,float *brake,float *steer) {
    float allowed=1, demand=0;
    float lateralVelocity=s->speed*sinf(s->yaw);
    float corridor=sd_slope(s->y);
    float scale=sqrtf(1+corridor*corridor);
    for(int i=0;i<SD_OUTBOUND;i++) {
        SDActor *a=&t->cars[i];
        float distance=a->y-s->y;
        float dx=a->lane-s->lane;
        float side=copysignf(1,dx);
        float dv=s->speed-a->speed;
        float lateralRate=lateralVelocity-a->speed*sinf(a->yaw);
        if (distance>0 && distance<175 && fabsf(dx-.31f*lateralRate)<2.29f*scale) {
            float gap=distance-5.25f;
            float margin=gap-2.4f-.46f*s->speed;
            float safeClosing=sd_clamp(margin*.38f,-8,30);
            float stop=dv>0 ? dv*dv/(2*fmaxf(1,gap-3.4f-.29f*s->speed)):0;
            float risk=fmaxf(dv-safeClosing,stop>2.55f ? stop-1.9f : -100);
            if (risk>-3) {
                allowed=fminf(allowed,sd_clamp(.235f-.24f*risk,0,1));
                if (risk>.42f) demand=fmaxf(demand,sd_clamp(fmaxf(.76f*risk,stop)/8.1f,0,1)
                                           *sd_smooth((risk-.42f)*1.74f));
            }
        }
        if (fabsf(distance-.68f*dv)<8.8f || fabsf(distance)<7.4f ||
            (distance*dv>0 && fabsf(distance)<9+.76f*fabsf(dv))) {
            float predicted=fabsf(dx)/scale-fmaxf(0,.43f*lateralRate*side)
                            -.93f*fabsf(s->yaw);
            if (predicted<2.84f && (*steer)*side>0 && fabsf(dx)>1.45f) {
                *steer *= sd_smooth((predicted-2.45f)/.39f);
            }
        }
    }
    t->assist=sd_approach(t->assist,demand,.035f,1.0f/120);
    if (t->assist<.005f) t->assist=0;
    *gas*=allowed;
    *brake=fmaxf(*brake,t->assist);
}

/* Local road tangent frame. Using displacement along the normal rather than
   just comparing x coordinates is essential on the bends. */
static inline void sdt_separation(SDTraffic *t, SDState *s) {
    float slope=sd_slope(s->y), c=1/sqrtf(1+slope*slope);
    for (int i=0;i<SD_OUTBOUND;i++) {
        SDActor *a=&t->cars[i];
        float dy=a->y-s->y, dx=a->lane-s->lane;
        float along=dy/c+dx*slope*c;
        float across=dx*c;
        if (along>=11 && !a->scored && !a->touched) {
            a->eligible=1;
            a->clearLeft=0;
        }
        if (fabsf(along)<5.95f) {
            float width=2.24f+2.4f*(fabsf(a->yaw)+fabsf(s->yaw));
            float length=5.18f+.81f*(fabsf(a->yaw)+fabsf(s->yaw));
            if (fabsf(across)<width && fabsf(along)<length) {
                if (!a->touched) { a->touched=1; ++t->contacts; }
                a->eligible=0;
                /* Resolve the shallow axis. Match the other vehicle's
                   longitudinal velocity at bumper contact. */
                if (width-fabsf(across) < length-fabsf(along) && fabsf(across)>1.55f) {
                    s->lane=sd_clamp(a->lane-copysignf(width/c,across),1.17f,5.84f);
                    if (across*s->yaw>0) s->yaw=0;
                } else if (along>=0) {
                    s->speed=fminf(s->speed,a->speed);
                    float correction=c*(length-along);
                    s->y=fmaxf(0,s->y-correction);
                    s->distance=fmaxf(0,s->distance-correction/c);
                    s->spin=s->distance/.34888f;
                    s->finished=s->y>=SD_FINISH;
                    t->assist=1;
                } else {
                    a->speed=fminf(a->speed,s->speed);
                    a->y-=c*(length+along);
                    a->brake=1;
                }
            }
            if (a->eligible && fabsf(along)<1.0f) {
                /* An overtake on the shoulder or on the right is not a pass. */
                if (across>2.33f && s->lane<3.6f && a->lane>3.6f && s->speed>a->speed)
                    a->clearLeft=1;
                else { a->eligible=0; a->clearLeft=0; }
            }
        }
        if (along< -7.75f && a->eligible && a->clearLeft && !a->touched && !a->scored) {
            a->scored=1;
            ++t->passes;
            t->lastPass=(int)s->ticks;
        }
    }
}

/* A player's emergency cut-in can stop a lead actor between two planning
   steps. A bumper constraint prevents the following car from occupying that
   actor's geometry during the residual reaction time. A second pass is only
   needed for a chain of close vehicles in the same queue. */
static inline void sdt_queue(SDTraffic *t) {
    for(int pass=0;pass<SD_CAP;pass++) {
        int changed=0;
        for(int i=0;i<SD_CAP;i++) {
            SDActor *a=&t->cars[i];
            int limit=i<SD_OUTBOUND ? SD_OUTBOUND : SD_CAP;
            for(int j=i+1;j<limit;j++) {
                SDActor *b=&t->cars[j];
                float delta=(b->y-a->y)*a->dir;
                if(fabsf(delta)>6.4f) continue;
                float dx=fabsf(a->lane-b->lane);
                float turning=fabsf(a->yaw)+fabsf(b->yaw);
                if (dx>2.28f+2.31f*turning) continue;
                float clearance=5.35f+.31f*dx+.6f*turning;
                if (fabsf(delta)>=clearance) continue;
                SDActor *rear=delta>=0?a:b, *front=delta>=0?b:a;
                rear->y=front->y-rear->dir*(clearance+.002f);
                rear->speed=fminf(rear->speed,front->speed);
                rear->brake=1;
                rear->desired=-8.7f;
                changed=1;
            }
        }
        if(!changed) break;
    }
}

static inline void sd_drive(SDState *s, SDTraffic *t, double dt, float gas, float brake, float steer) {
    if (!s || !t || s->finished || !(dt>0) || !isfinite(dt)) return;
    gas=isfinite(gas)?sd_clamp(gas,0,1):0;
    brake=isfinite(brake)?sd_clamp(brake,0,1):0;
    steer=isfinite(steer)?sd_clamp(steer,-1,1):0;
    s->remainder+=fmin(dt,.25)*120.0;
    while (s->remainder>=1.0-1e-9 && !s->finished) {
        s->remainder-=1.0;
        if (!s->started && !(gas>0 && brake==0)) {
            sd_tick(s,gas,brake,steer);
            continue;
        }
        if (s->ticks%12==0) {
            for(int i=0;i<SD_CAP;i++) sdt_recycle(t,i,s->y);
            for(int i=0;i<SD_CAP;i++) sdt_plan(t,s,&t->cars[i]);
        }
        float g=gas, b=brake, u=steer;
        sdt_protect(t,s,&g,&b,&u);
        sd_tick(s,g,b,u);
        for(int i=0;i<SD_CAP;i++) sdt_motion(t,&t->cars[i]);
        sdt_separation(t,s);
        sdt_queue(t);
    }
}
#endif
