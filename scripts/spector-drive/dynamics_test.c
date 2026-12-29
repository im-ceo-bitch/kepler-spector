/* The same C header is imported by the iOS app. Run from the repository root:
   cc -std=c99 -O2 -Wall -Wextra -Werror scripts/spector-drive/dynamics_test.c \
      -lm -o /tmp/drive-dynamics && /tmp/drive-dynamics */
#include "../../Spector/Features/DriveDynamics.h"
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>

#define CHECK(cond) do { if (!(cond)) { \
    fprintf(stderr, "FAIL at line %d: %s\n", __LINE__, #cond); exit(1); \
} } while (0)
#define NEAR(a,b,tolerance) CHECK(fabs((double)(a) - (double)(b)) <= (tolerance))

static void run(SDState *s, int ticks, float gas, float brake, float steer) {
    for (int i = 0; i < ticks; ++i)
        sd_advance(s, 1.0/120.0, gas, brake, steer);
}

static SDState reach(float kmh) {
    SDState s = sd_initial();
    for (int i = 0; i < 2400 && s.speed*3.6f < kmh; i++)
        run(&s, 1, 1, 0, 0);
    CHECK(!s.finished && s.speed*3.6f >= kmh);
    return s;
}

static void full_throttle(void) {
    SDState s = sd_initial();
    int shifts = 0;
    float time100 = 0, dip = 0, lastPeak = 0, previousLoad = 0;
    for (int i = 0; i < 15600 && !s.finished; i++) {
        SDState previous = s;
        run(&s, 1, 1, 0, 0);
        CHECK(s.rpm >= 780 && s.rpm < 6100);
        CHECK(s.speed >= previous.speed - .005f);
        if (s.speed * 3.6f >= 100 && time100 == 0) time100 = s.elapsed;
        if (s.shift > 0 && previous.shift == 0) {
            lastPeak = previous.rpm;
            previousLoad = previous.load;
        }
        if (s.gear != previous.gear) {
            CHECK(s.gear == previous.gear + 1);
            CHECK(s.shift > .9f && s.load < .4f * previousLoad);
            shifts++;
        }
        if (previous.shift > 0 && s.shift == 0) {
            dip = lastPeak - s.rpm;
            CHECK(dip > 900 && s.load > .9f);
            printf("D%.0f at %.1f km/h, RPM %.0f -> %.0f\n",
                   s.gear, s.speed*3.6f, lastPeak, s.rpm);
        }
        NEAR(s.lane, 5.4f, .012);
    }
    CHECK(s.finished && s.y == SD_FINISH && s.speed > 30);
    CHECK(shifts == 3 && time100 > 8.4f && time100 < 9.5f);
    NEAR(s.distance, sd_remaining(0), .6);
    NEAR(s.distance, s.spin * .34888f, .003);
    printf("0-100 km/h %.3f s. Finish %.3f s, %.2f m, %.1f km/h.\n",
           time100, s.elapsed, s.distance, 3.6f*s.speed);
    SDState frozen = s;
    run(&s, 120, 0, 1, -1);
    CHECK(s.distance == frozen.distance && s.speed == frozen.speed && s.ticks == frozen.ticks);
}

static void pressure_and_braking(void) {
    SDState full = reach(80), half = full, coast = full, both = full;
    float v = full.speed, d = full.distance, t = full.elapsed;
    run(&coast, 240, 0, 0, 0);
    CHECK(coast.load == 0 && coast.speed < v && coast.speed > .88f*v);
    run(&half, 240, 0, .5f, 0);
    run(&full, 240, 0, 1, 0);
    run(&both, 240, 1, 1, 0);
    CHECK(full.speed < half.speed && half.speed < coast.speed);
    CHECK(full.pitch < half.pitch && half.pitch < 0 && full.slip > .5f && half.slip == 0);
    CHECK(both.speed == full.speed && both.load == 0);
    for (int i = 0; i < 180 && full.speed > 0; i++) run(&full, 1, 0, 1, 0);
    CHECK(full.speed == 0 && full.gear == 1);
    CHECK(full.distance - d > 27 && full.distance - d < 34);
    printf("%.2f km/h, coast after 2 s %.2f km/h, full brake %.3f s / %.2f m.\n",
           v*3.6f, coast.speed*3.6f, full.elapsed - t, full.distance - d);
    const float stopped = full.spin;
    run(&full, 180, 1, 1, 1);
    CHECK(full.speed == 0 && full.spin == stopped && full.steering > .3f);
    NEAR(full.pitch, 0, .0001);
    NEAR(full.rpm, 780, 1);
    run(&full, 120, 1, 0, 0);
    CHECK(full.speed > 2 && full.pitch > 0 && full.spin > stopped);
}

static void kickdown(void) {
    SDState s = sd_initial(), half = s;
    run(&s, 720, 1, 0, 0);
    run(&half, 720, .5f, 0, 0);
    CHECK(half.speed > 0 && half.speed < .8f*s.speed);
    run(&s, 480, .38f, 0, 0);
    SDState cruise = s;
    CHECK(cruise.gear >= 4);
    run(&s, 90, 1, 0, 0);
    CHECK(s.gear < cruise.gear && s.rpm > cruise.rpm + 500);
    CHECK(s.acceleration > cruise.acceleration + 1);
    printf("Kickdown D%.0f -> D%.0f, %.0f -> %.0f RPM.\n",
           cruise.gear, s.gear, cruise.rpm, s.rpm);
}

static void lane_change(void) {
    SDState s = reach(70);
    const float from = s.lane;
    run(&s, 45, 1, 0, -1);
    CHECK(s.steering < 0 && s.yaw < 0 && s.roll > 0);
    run(&s, 105, 1, 0, -1);
    run(&s, 25, 1, 0, 0);
    CHECK(s.steering > 0 && s.yaw < 0);
    run(&s, 360, 1, 0, 0);
    NEAR(s.yaw, 0, .001);
    NEAR(from - s.lane, 3.6, .25);
    printf("1.25 s steering from 70 km/h, settled displacement %.3f m.\n", from - s.lane);
    for (int side = -1; side <= 1; side += 2) {
        s = sd_initial();
        for (int i = 0; i < 900; i++) {
            float previous = s.yaw;
            run(&s, 1, 1, 0, (float)side);
            CHECK(s.lane >= 1.17f && s.lane <= 5.84f && fabsf(previous - s.yaw) < .01f);
        }
        NEAR(s.lane, side<0 ? 1.17f : 5.84f, .005);
        run(&s, 120, 1, 0, (float)-side);
        CHECK(side<0 ? s.lane>2.62f : s.lane<4.5f);
    }
}

/* Keep control events at identical simulation times, varying only the
   render callback spacing (including a mixture of shorter and longer frames). */
static SDState replay(int fps) {
    SDState s = sd_initial();
    static const int cadence[] = {3, 1, 5, 2, 7, 3, 1, 2};
    int f = 0;
    for (int phase = 0; phase < 12; phase++) {
        int left = 120;
        while (left > 0) {
            int step = fps ? 120 / fps : cadence[(f++)%8];
            if (step > left) step = left;
            left -= step;
            sd_advance(&s, step/120.0, phase < 7 || phase == 9,
                       phase >= 10 ? .7f : 0, phase == 4 ? -1 : phase == 7 ? 1 : 0);
        }
    }
    return s;
}

static void timing(void) {
    SDState s = sd_initial();
    sd_advance(&s, NAN, 1, 0, 0);
    sd_advance(&s, INFINITY, 1, 0, 0);
    sd_advance(&s, -1, 1, 0, 0);
    sd_advance(&s, .1, NAN, INFINITY, -INFINITY);
    CHECK(!s.started && s.speed == 0 && s.rpm == 780 && s.lane == 5.4f);
    sd_advance(&s, 20, 1, 0, 0);
    CHECK(s.ticks == 30);
    SDState ref = replay(120);
    int fps[] = {30, 60, 0};
    for (int i = 0; i < 3; i++) {
        SDState v = replay(fps[i]);
        CHECK(v.ticks == 1440 && v.ticks == ref.ticks);
        CHECK(v.y == ref.y && v.lane == ref.lane && v.speed == ref.speed);
        CHECK(v.steering == ref.steering && v.yaw == ref.yaw && v.spin == ref.spin);
        CHECK(v.rpm == ref.rpm && v.gear == ref.gear && v.load == ref.load);
        CHECK(v.pitch == ref.pitch && v.roll == ref.roll && v.slip == ref.slip);
    }
    puts("30/60/120 Hz and variable cadence, identical 12 s replay.");
}

static uint32_t seed = 20261229;
static float random_input(void) {
    seed = 1664525u*seed + 1013904223u;
    return (float)(seed >> 8) / 16777216.0f;
}

static void stress(void) {
    for (int drive = 0; drive < 100; drive++) {
        SDState s = sd_initial();
        for (int block = 0; block < 80; block++) {
            float gas = random_input();
            float brake = random_input() < .18f ? random_input() : 0;
            float steer = 2*random_input() - 1;
            for (int i = 0; i < 60; i++) {
                if (s.finished) s = sd_initial();
                SDState p = s;
                run(&s, 1, gas, brake, steer);
                CHECK(s.y >= p.y && s.y <= SD_FINISH && s.distance >= p.distance);
                CHECK(s.speed >= 0 && s.rpm >= 779 && s.rpm < 6500);
                CHECK(s.gear >= 1 && s.gear <= 6 && s.load >= 0 && s.load <= 1);
                CHECK(s.slip >= 0 && s.slip <= 1 && s.shift >= 0 && s.shift <= 1);
                CHECK(fabsf(s.pitch) <= .029f && fabsf(s.roll) <= .035f);
                CHECK(s.lane >= 1.17f && s.lane <= 5.84f && fabsf(s.yaw) < .34f);
                CHECK(fabsf(s.steering) <= .44f && isfinite(s.spin));
                CHECK(hypotf(s.acceleration, s.lateralAcceleration) <= 9.102f);
                if (brake > 0) CHECK(s.speed <= p.speed && s.load == 0);
            }
        }
    }
    puts("480000 mixed-pedal and steering steps within bounds.");
}

int main(void) {
    full_throttle();
    pressure_and_braking();
    kickdown();
    lane_change();
    timing();
    stress();
    puts("DriveDynamics PASS");
    return 0;
}
