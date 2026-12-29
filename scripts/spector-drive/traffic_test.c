/* Run from the iOS project root:
   cc -std=c99 -O2 -Wall -Wextra -Werror scripts/spector-drive/traffic_test.c -lm -o /tmp/drive-traffic
   /tmp/drive-traffic
   No copy of the player's motion model or AI lives in this test. */
#include "../../Spector/Features/DriveTraffic.h"
#include <stdio.h>
#include <stdlib.h>

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "traffic_test.c:%d: %s\n",__LINE__,#test); exit(1); } } while (0)

typedef struct { SDState car; SDTraffic flow; } Trial;
static Trial ready(void) {
    Trial run = {sd_initial(), sd_traffic_initial()};
    return run;
}

static void paused(void) {
    Trial a=ready();
    SDActor first=sd_actor(&a.flow,0);
    CHECK(sd_actor(NULL,0).uid==0 && sd_actor(&a.flow,-1).uid==0 && sd_actor(&a.flow,SD_CAP).uid==0);
    for (int i=0; i<100; ++i) sd_drive(&a.car,&a.flow,.1,0,0,0);
    CHECK(!a.car.started && a.flow.cars[0].y==first.y && a.flow.passes==0);
    sd_drive(&a.car,&a.flow,NAN,1,0,0);
    sd_drive(&a.car,&a.flow,INFINITY,1,0,0);
    sd_drive(&a.car,&a.flow,-1,1,0,0);
    sd_drive(&a.car,&a.flow,.1,NAN,INFINITY,NAN);
    CHECK(!a.car.started && a.flow.cars[0].y==first.y);
    sd_drive(&a.car,&a.flow,600,1,0,0);
    CHECK(a.car.ticks==30 && a.flow.cars[0].y>first.y);
    puts("Stationary start, invalid times and commands, slot bounds, 250 ms catch-up cap PASS");
}

static Trial replay(int spacing) {
    Trial run=ready();
    static const int irregular[]={2,3,4,1,5,8,3,2,1};
    int phase=0;
    for(int second=0;second<66;second++) {
        int left=120;
        while(left>0) {
            int n=spacing?spacing:irregular[(phase++)%9];
            if(n>left)n=left;
            left-=n;
            float u=second==5 || second==44 ? -1:second==36 ? 1:0;
            sd_drive(&run.car,&run.flow,n/120.0,1,second==26?.4f:0,u);
        }
    }
    return run;
}
static void cadence(void) {
    Trial ref=replay(1);
    CHECK(ref.flow.passes>0 && ref.flow.serial>SD_CAP);
    for(int n=0;n<5;n+=2) {
        Trial b=replay(n);
        CHECK(b.car.y==ref.car.y && b.car.speed==ref.car.speed && b.car.lane==ref.car.lane);
        CHECK(b.flow.passes==ref.flow.passes && b.flow.contacts==ref.flow.contacts);
        CHECK(b.flow.lastPass==ref.flow.lastPass && b.flow.rng==ref.flow.rng);
        for(int j=0;j<SD_CAP;j++) {
            SDActor a=ref.flow.cars[j], c=b.flow.cars[j];
            CHECK(a.uid==c.uid && a.lane==c.lane && a.y==c.y && a.speed==c.speed);
            CHECK(a.spin==c.spin && a.yaw==c.yaw && a.steer==c.steer && a.brake==c.brake && a.signal==c.signal);
        }
    }
    puts("Identical 66 s replay across 30/60/120 Hz and irregular frame cadence PASS");
}

/* Synthetic event ordering directly tests the scoring boundaries. Every
   remaining actor stays clear of the short test window. */
static void scoring(void) {
    Trial r=ready();
    r.car.lane=1.8f;
    r.car.speed=29;
    SDActor *other=&r.flow.cars[0];
    for(int trial=0;trial<2;trial++) {
        for (int i=0;i<=45;i++) {
            r.car.y=(float)i;
            r.car.ticks++;
            sdt_separation(&r.flow,&r.car);
            if(trial==0 && i<39) CHECK(r.flow.passes==0);
        }
        CHECK(r.flow.passes==1 && r.flow.contacts==0);
    }
    for(int type=0;type<3;type++) {
        r=ready();
        r.car.lane=type==0 ? 5.4f : 1.8f;
        if(type==0)other->lane=1.8f;
        r.car.speed=29;
        for(int i=0;i<=45;i++) {
            r.car.y=(float)i;
            if(type==1 && i==34) r.car.lane=other->lane;
            if(type==2 && i==30) r.car.speed=10;
            sdt_separation(&r.flow,&r.car);
        }
        CHECK(r.flow.passes==0);
        if(type==1)CHECK(r.flow.contacts==1);
    }
    /* Car going the other way is always ineligible. */
    r=ready();
    r.car.lane=1.8f; r.car.speed=30;
    other->lane=1.8f; other->y=100; r.flow.cars[1].y=140;
    for(int i=0;i<=80;i++){r.car.y=(float)i;sdt_separation(&r.flow,&r.car);}
    CHECK(!r.flow.contacts && !r.flow.passes);
    puts("Full clearance, no repeat score, no right-side, contact or oncoming pass PASS");
}

/* Separating axes for 4.9 x 2.0 m rectangular bodies. Local yaw is added
   to the actual tangent at each vehicle, including the lead car in bends.
   A separate envelope in DriveTraffic.h allows more room for mirrors. */
static int overlap(float y, float x, float yaw, const SDActor *b) {
    float dy=b->y-y;
    if(fabsf(dy)>5.5f || fabsf(b->lane-x)>4.0f) return 0;
    float dx=sd_center(b->y)+b->lane-sd_center(y)-x;
    float alpha=atanf(sd_slope(y))+yaw, beta=atanf(sd_slope(b->y))+b->yaw;
    float cosine=fabsf(cosf(alpha-beta)), sine=fabsf(sinf(alpha-beta));
    for(int j=0;j<2;j++) {
        float a=j?beta:alpha;
        float s=sinf(a), c=cosf(a);
        if(fabsf(dx*c-dy*s)>=1+cosine+2.45f*sine ||
           fabsf(dx*s+dy*c)>=2.45f*(1+cosine)+sine) return 0;
    }
    return 1;
}

typedef struct {
    int signals, returns, oncoming, behind, replaced, lit, stops, ticks;
} Observed;

static void check_step(const Trial *before, const Trial *after, Observed *obs) {
    const SDState *s=&after->car;
    const SDTraffic *t=&after->flow;
    CHECK(isfinite(s->y) && s->y>=before->car.y-.001f && s->y<=SD_FINISH);
    CHECK(isfinite(s->speed) && s->speed>=0 && s->lane>=1.17f && s->lane<=5.84f);
    CHECK(t->passes>=before->flow.passes && t->contacts>=before->flow.contacts);
    if(t->passes>before->flow.passes)CHECK(t->lastPass==(int)s->ticks);
    if(t->assist>.085f)obs->stops++;
    for(int j=0;j<SD_CAP;j++) {
        const SDActor *a=&t->cars[j];
        const SDActor *b=&before->flow.cars[j];
        CHECK(a->dir==(j<SD_OUTBOUND?1:-1) && a->dir*a->lane>=1.65f && a->dir*a->lane<=5.6f);
        CHECK(a->uid>0 && a->color>=0 && a->color<8 && a->model>=0 && a->model<4);
        CHECK(a->speed>=0 && a->speed<38 && fabsf(a->yaw)<.5f && fabsf(a->steer)<=.45f);
        CHECK(a->brake>=0 && a->brake<=1 && (a->signal==-1 || a->signal==0 || a->signal==1));
        CHECK(a->spin>=0 && a->spin<6.284f);
        if(a->uid!=b->uid) {
            CHECK(fabsf(a->y-s->y)>205 && fabsf(b->y-before->car.y)>315);
            ++obs->replaced;
        } else {
            CHECK(fabsf(a->y-b->y)<.45f && fabsf(a->lane-b->lane)<.029f);
            if (a->wait>0 && a->signal!=0) ++obs->signals;
            if (a->side==1 && b->side==0) ++obs->returns;
            if (a->brake>.55f) ++obs->lit;
            if (a->dir<0 && b->y>before->car.y && a->y<=s->y) ++obs->oncoming;
            if (a->dir>0 && b->y<before->car.y && a->y>=s->y) ++obs->behind;
        }
        CHECK(!overlap(s->y,s->lane,s->yaw,a));
        for(int k=j+1;k<SD_CAP;k++) {
            const SDActor *r=&t->cars[k];
            CHECK(a->uid!=r->uid);
            CHECK(!overlap(a->y,a->lane,a->yaw,r));
        }
    }
    ++obs->ticks;
}

static void scenario(int profile) {
    Trial drive=ready();
    SDTraffic *t=&drive.flow;
    SDState *p=&drive.car;
    Observed stats={0};
    static const char *titles[]={"following","pass and release","alternate lanes","stopped queue"};
    for(int n=0;n<120*345 && !p->finished;n++) {
        Trial before=drive;
        float steering=0;
        if(profile==1 && n>=600 && n<766) steering=-1;
        if(profile==2) steering=n%1440<720?1:-1;
        float brake=profile==3 && n>600 && n<=120*176;
        sd_drive(p,t,1.0/120,1,brake,steering);
        check_step(&before,&drive,&stats);
        if(profile==3 && n==120*175) {
            CHECK(p->speed==0 && stats.behind>=6 && !t->contacts);
            printf("Stopped: %d AI vehicles moved past the stationary player. ",stats.behind);
            break;
        }
    }
    if(profile!=3) {
        CHECK(p->finished && !t->contacts && p->y==SD_FINISH);
        CHECK(stats.stops>0);
        if(profile==0)CHECK(!t->passes);
        else CHECK(t->passes>=4);
        Trial frozen=drive;
        sd_drive(p,t,.25,1,0,1);
        CHECK(p->y==frozen.car.y && p->ticks==frozen.car.ticks && t->cars[2].y==frozen.flow.cars[2].y);
    }
    CHECK(t->changes>=3 && t->returns>=3 && stats.signals>0);
    CHECK(stats.lit>0 && stats.replaced>=10 && stats.oncoming>=10);
    printf("%s: %.2fs, %.0fm, %d clean passes, %d contacts, AI %d left/%d right, %d oncoming PASS\n",
           titles[profile],p->elapsed,p->distance,t->passes,t->contacts,t->changes,t->returns,stats.oncoming);
}

static float input(uint32_t *x) {
    *x=1664525u*(*x)+1013904223u;
    return (float)(*x>>8)/16777216;
}
static void stress(void) {
    Observed obs={0};
    int contacts=0;
    for(int i=0;i<24;i++) {
        Trial run=ready();
        uint32_t rng=i+1;
        run.flow.rng+=i;
        int next=0;
        float gas=1,brake=0,steer=0;
        for(int n=0;n<120*240 && !run.car.finished;n++) {
            if(n>=next) {
                steer=input(&rng)>.72f?0:(input(&rng)>.5f?1:-1);
                if(steer && input(&rng)>.7f)steer*=input(&rng);
                brake=input(&rng)<.15f?1:0;
                gas=input(&rng)>.1f?1:0;
                next=n+8+(int)(input(&rng)*541);
                if(!n){gas=1;brake=0;}
            }
            Trial before=run;
            sd_drive(&run.car,&run.flow,1.0/120,gas,brake,steer);
            check_step(&before,&run,&obs);
        }
        contacts+=run.flow.contacts;
    }
    printf("24 mixed-control runs: %d ticks, %d distant replacements, %d resolved contacts, no overlapping test bodies PASS\n",
           obs.ticks,obs.replaced,contacts);
}

int main(void) {
    paused();
    cadence();
    scoring();
    for(int i=0;i<4;i++)scenario(i);
    stress();
    return 0;
}
