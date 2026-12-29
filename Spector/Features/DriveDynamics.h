#ifndef SPECTOR_DRIVE_DYNAMICS_H
#define SPECTOR_DRIVE_DYNAMICS_H

/* Comfort, forward-drive game calibration. All quantities use SI unless stated.
   One value-type simulation per player. No timers, allocations or global state.
   The numbers tune the game's sedan; they are not a manufacturer's data sheet. */
#include <math.h>

#define SD_FINISH 3600.0f
// Shared with corridor.py. Bounds on the 2nd derivative preserve steering
// authority even with a held accelerator. Right hand traffic, +Y outbound.
static inline float sd_center(float y) {
    return 17.f*(1-cosf(y/105.f))+16.f*sinf(y/194.f)-5.f*sinf(y/78.f);
}
static inline float sd_slope(float y) {
    return (17.f/105.f)*sinf(y/105.f)+(16.f/194.f)*cosf(y/194.f)-(5.f/78.f)*cosf(y/78.f);
}
static inline float sd_bend(float y) {
    return (17.f/11025.f)*cosf(y/105.f)-(16.f/37636.f)*sinf(y/194.f)+(5.f/6084.f)*sinf(y/78.f);
}
static inline float sd_remaining(float y) {
    // Piecewise Simpson integration of the center line, called only for HUD updates.
    float h=(SD_FINISH-y)/96.f;
    float length=0;
    for(int i=0;i<=96;i++) {
        float k=sd_slope(y+i*h);
        length+=(i==0||i==96?1:(i%2?4:2))*sqrtf(1+k*k);
    }
    return length*h/3;
}


typedef struct {
    /* Public telemetry. Positive angles: steer/yaw right, nose up, right side down.
       y is the authored road coordinate. distance follows the actual tyre path. */
    float speed, y, lane, elapsed, rpm, gear, throttle, brake;
    float steering, yaw, spin, pitch, roll, acceleration, load, shift, slip;
    float distance, lateralAcceleration;
    int started, finished;

    /* Integrator state. Leave untouched between calls. */
    double remainder;
    float changeTime, lockout, steeringAssist, pitchRate, rollRate;
    int fromGear, toGear;
    unsigned int ticks;
} SDState;

static inline SDState sd_initial(void) {
    SDState s = {0};
    s.lane = 5.4f;
    s.rpm = 780.0f;
    s.gear = 1;
    s.fromGear = s.toGear = 1;
    return s;
}

static inline float sd_clamp(float x, float lo, float hi) {
    return fminf(hi, fmaxf(lo, x));
}

static inline float sd_smooth(float x) {
    x = sd_clamp(x, 0, 1);
    return x*x*(3.0f - 2.0f*x);
}

static inline float sd_approach(float current, float target, float tau, float dt) {
    return current + (target - current) * (1.0f - expf(-dt / tau));
}

/* Drivetrain. Wheel RPM per m/s = 60/(2*pi*r). Ratio includes final drive.
   At low speed the torque converter allows revs to rise above wheel speed. */
static inline float sd_ratio(int gear) {
    static const float gears[6] = {4.32f, 2.50f, 1.66f, 1.22f, 0.92f, 0.73f};
    return 3.71f * gears[gear - 1];
}

static inline float sd_torque(float rpm) {
    /* Piecewise linear full-load crank torque in N m at 1k RPM intervals. */
    static const float curve[] = {118, 156, 198, 224, 236, 231, 214, 175};
    const float p = sd_clamp(rpm * .001f, 0, 6.999f);
    const int n = (int)p;
    return curve[n] + (curve[n+1] - curve[n]) * (p - (float)n);
}

static inline float sd_automatic(SDState *s, float wheelRPM, float pedal, float dt) {
    int current = (int)s->gear;
    s->lockout = fmaxf(0, s->lockout - dt);
    if (s->speed < .75f) {
        current = s->fromGear = s->toGear = 1;
        s->gear = 1;
        s->lockout = s->changeTime = s->shift = 0;
    } else if (s->fromGear == s->toGear) {
        float coupledRPM = wheelRPM * sd_ratio(current);
        /* A newly pressed pedal must inhibit an economy upshift before
           filtered throttle and engine torque have had time to catch up. */
        const float demand = fmaxf(pedal, s->throttle);
        float up = 1970.0f + 3610.0f*demand;
        float down = 1110.0f + 2100.0f * sd_smooth((demand - .37f) / .61f);
        int request = current;
        if (current < 6 && coupledRPM > up && s->throttle > .03f &&
            s->brake < .02f && s->lockout <= 0) {
            request++;
        } else if (current > 1 && coupledRPM < down &&
                   (s->lockout <= 0 || coupledRPM < 1030.0f)) {
            /* Kick down as far as the present road speed permits. Hysteresis
               keeps a post-shift drop from causing an immediate gear hunt. */
            while (request > 1 && wheelRPM * sd_ratio(request) < down &&
                   wheelRPM * sd_ratio(request - 1) < up - 175.0f) {
                request--;
            }
        }
        s->toGear = request;
    }

    float ratio = sd_ratio(current);
    if (s->fromGear != s->toGear) {
        const float duration = s->toGear > s->fromGear ? .31f : .235f;
        s->changeTime += dt;
        const float t = sd_clamp(s->changeTime / duration, 0, 1);
        const float change = sd_smooth((t - .1f) / .75f);
        const float before = sd_ratio(s->fromGear);
        ratio = before + (sd_ratio(s->toGear) - before) * change;
        s->shift = sd_smooth(t/.35f) * sd_smooth((1.0f - t)/.43f);
        if (t >= .5f) s->gear = (float)s->toGear;
        if (t >= 1.0f) {
            s->fromGear = s->toGear;
            s->changeTime = 0;
            s->lockout = .52f;
        }
    }
    const float coupled = wheelRPM * ratio;
    const float stall = 780.0f + 1600.0f * s->throttle;
    const float target = fmaxf(stall, coupled + 115.0f*s->throttle);
    s->rpm = sd_approach(s->rpm, target, target > s->rpm ? .09f : .07f, dt);
    return ratio;
}

/* Target a speed-sensitive heading relative to the road, then steer a bicycle
   model toward it. Releasing the wheel gives a short counter-steer. Steering
   anticipates the edge so the car doesn't skate sideways against a boundary. */
static inline void sd_steer(SDState *s, float input, float slope, float dt) {
    const float v = s->speed;
    const float wheelbase = 2.96192f;
    const float roadAngle = atanf(slope);
    const float headingRate = sd_bend(s->y)
                            * cosf(roadAngle + s->yaw) / (1.0f + slope*slope);
    // Taper towards each lane centre. On release capture the lane at
    // the predicted end of the lateral movement, not where the finger lifted.
    const float edge = input < 0 ? s->lane-1.17f : 5.84f-s->lane;
    const float commanded = input * (1 - sd_smooth(v / 3) * (1 - sd_clamp(edge/2.28f,0,1)));
    float wanted = commanded * fminf(.245f, 2.82f*cosf(roadAngle) / fmaxf(v, 1.0f));
    if (input==0 && v>0) {
        float projected=s->lane+.31f*v*s->yaw;
        float error=(projected < 3.6f ? 1.8f : 5.4f)-s->lane;
        wanted = sd_clamp(1.2f*error,-1.25f,1.25f)*cosf(roadAngle)/fmaxf(7,v);
    }
    const float error = wanted - s->yaw;
    const float k = 3.65f / fmaxf(v, 1.3f);
    const float turn = sd_clamp(k * error, -4.45f/fmaxf(v*v, 1.0f),
                                            4.45f/fmaxf(v*v, 1.0f));
    const float parking = .43f * sd_clamp(error / .245f, -1, 1);
    const float rolling = atanf(wheelbase * turn);
    const float target = parking + (rolling - parking) * sd_smooth(v / 2.4f);
    const float steer = sd_approach(s->steeringAssist, target, .074f, dt);
    s->steeringAssist += sd_clamp(steer - s->steeringAssist, -2.25f*dt, 2.25f*dt);
    const float follow = atanf(wheelbase * headingRate) * sd_smooth(v / .8f);
    const float limit = fminf(.44f, atanf(8.1f * wheelbase / fmaxf(1, v*v)));
    s->steering = sd_clamp(s->steeringAssist + follow, -limit, limit);
    s->lateralAcceleration = v*v*tanf(s->steering) / wheelbase;
}

/* Lightly damped body rotation about the suspension. Wheels stay on the ground. */
static inline void sd_spring(float *angle, float *rate, float target,
                             float frequency, float limit, float dt) {
    const float omega = 6.28318531f * frequency;
    *rate += (omega*omega * (target - *angle) - 1.49f*omega * *rate) * dt;
    *angle = sd_clamp(*angle + dt * (*rate), -limit, limit);
}

static inline void sd_tick(SDState *s, float gas, float brake, float steer) {
    const float dt = 1.0f / 120.0f;
    const float mass = 1550.0f, radius = .34888f, wheelbase = 2.96192f;
    const float v = s->speed;
    if (brake > 0) gas = 0;
    if (gas > 0) s->started = 1;
    s->throttle = sd_approach(s->throttle, gas, gas > s->throttle ? .145f : .062f, dt);
    s->brake = sd_approach(s->brake, brake, brake > s->brake ? .10f : .045f, dt);
    if (s->throttle < .0001f) s->throttle = 0;
    if (s->brake < .0001f) s->brake = 0;

    const float wheelRPM = v * (60.0f / (6.28318531f * radius));
    const float ratio = sd_automatic(s, wheelRPM, gas, dt);
    /* Brake override also cuts any torque remaining from the smoothed pedal. */
    s->load = brake > 0 ? 0 : s->throttle * (1.0f - .78f*s->shift);
    const float force = (1.f-sd_smooth((v-38.f)/5.f))*sd_torque(s->rpm) * s->load * ratio * .90f / radius;
    const float resistance = mass*.132f + .397f*v*v;
    const float compression = (1.0f - s->throttle) * sd_smooth(v / 3.0f)
        * (.29f + .000145f * (s->rpm - 780.0f));

    const float slope = sd_slope(s->y);
    sd_steer(s, steer, slope, dt);
    /* Friction circle couples braking and turning. slip is a normalized
       near-limit tire cue, not a separate four-wheel ABS simulation. */
    const float ay = s->lateralAcceleration;
    const float grip = sqrtf(fmaxf(0, 9.1f*9.1f - ay*ay));
    const float requested = fminf(force/mass, 4.40f) - s->brake*8.1f
                          - resistance/mass - compression;
    const float a = sd_clamp(requested, -grip, grip);
    const float next = fmaxf(0, v + a*dt);
    s->acceleration = (next - v) / dt;
    s->slip = sd_smooth((sqrtf(a*a + ay*ay) - 7.5f) / 1.56f) * sd_smooth(v / 4);
    s->speed = next;

    /* Integrate heading and arc length at the midpoint. x = road(y) + lane,
       so d(lane) = sin(heading)*ds - road'(y)*dy. */
    const float ds = .5f * (v + next) * dt;
    const float bend = tanf(s->steering) / wheelbase;
    const float angle = atanf(slope) + s->yaw;
    const float mid = angle + .5f*bend*ds;
    const float dy = fminf(SD_FINISH - s->y, ds*cosf(mid));
    const float travelled = dy / cosf(mid);
    const float slopeMid = sd_slope(s->y + .5f*dy);
    s->lane += travelled*sinf(mid) - slopeMid*dy;
    s->y += dy;
    s->yaw = angle + travelled*bend - atanf(sd_slope(s->y));
    if (s->lane < 1.17f || s->lane > 5.84f) {
        if ((s->lane < 1.17f) == (s->yaw < 0)) s->yaw = 0;
        s->lane = sd_clamp(s->lane,1.17f,5.84f);
    }
    s->distance += travelled;
    s->spin = s->distance / radius;
    sd_spring(&s->pitch, &s->pitchRate, .00325f*s->acceleration, 1.67f, .029f, dt);
    sd_spring(&s->roll, &s->rollRate, -.0049f*ay, 1.45f, .035f, dt);
    if (s->started) s->elapsed = (float)++s->ticks / 120.0f;
    s->finished = s->y >= SD_FINISH;
}

static inline void sd_advance(SDState *s, double dt, float gas, float brake, float steer) {
    if (!s || s->finished || !(dt > 0) || !isfinite(dt)) return;
    gas = isfinite(gas) ? sd_clamp(gas, 0, 1) : 0;
    brake = isfinite(brake) ? sd_clamp(brake, 0, 1) : 0;
    steer = isfinite(steer) ? sd_clamp(steer, -1, 1) : 0;
    /* At most 30 steps after a rendering stall. Never replay background time.
       Keep fractional ticks in double precision, independent of render rate. */
    s->remainder += fmin(dt, .25) * 120.0;
    while (s->remainder >= 1.0 - 1e-9 && !s->finished) {
        s->remainder -= 1.0;
        sd_tick(s, gas, brake, steer);
    }
}
#endif
