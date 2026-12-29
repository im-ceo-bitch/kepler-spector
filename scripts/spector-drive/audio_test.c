/* Exercise the same bus as AVAudioSourceNode with a live producer. Run with
   assertions enabled. Requires the packaged comfort.sdb as the only argument. */
#include "DriveAudio.h"
#include <assert.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <sched.h>

typedef struct {
    SDBus *bus;
    atomic_int phase;
} Test;

static void *producer(void *context) {
    Test *test = context;
    SDState state = sd_initial();
    SDTraffic flow = sd_traffic_initial();
    state.started = 1;
    unsigned n = 0;
    while (atomic_load(&test->phase) < 2) {
        state.rpm = 780 + n % 6000;
        state.speed = (float)(n % 48);
        state.y = (float)(n % 750);
        state.load = (float)(n % 11) * 0.1f;
        sd_publish(test->bus, state, n % 2);
        sd_publish_traffic(test->bus, &state, &flow);
        if (n % 13 == 0) sd_horn(test->bus);
        n++;
        if (n == 200) atomic_store(&test->phase, 1);
        if ((n & 255u) == 0) sched_yield();
    }
    return NULL;
}

int main(int argc, char **argv) {
    assert(argc == 2);
    FILE *file = fopen(argv[1], "rb");
    assert(file);
    unsigned char *data = malloc(512 * 1024);
    assert(data);
    size_t bytes = fread(data, 1, 512 * 1024, file);
    assert(feof(file) && bytes > 4);
    fclose(file);
    assert(!sd_create(NULL, bytes) && !sd_create(data, bytes-1));
    unsigned char first = data[0];
    data[0] = 0;
    assert(!sd_create(data, bytes));
    data[0] = first;
    Test test = { .bus = sd_create(data, bytes) };
    atomic_init(&test.phase, 0);
    assert(test.bus);
    free(data);

    enum { maxBlock = 4096 };
    float left[maxBlock+1], right[maxBlock+1];
    const unsigned sizes[] = {0, 1, 63, 128, 257, 384, 1024, maxBlock};
    pthread_t thread;
    int status = pthread_create(&thread, NULL, producer, &test);
    assert(status == 0);
    while (!atomic_load(&test.phase)) sched_yield();
    double energy = 0;
    for (int i = 0; i < 1024; i++) {
        unsigned count = sizes[i % (sizeof sizes/sizeof *sizes)];
        left[count] = 3; right[count] = 4;
        if (i == 512) sd_retire(test.bus);
        sd_mix(test.bus, left, right, count);
        assert(left[count] == 3 && right[count] == 4);
        for (unsigned j = 0; j < count; j++) {
            assert(isfinite(left[j]) && fabsf(left[j]) < .951f);
            assert(isfinite(right[j]) && fabsf(right[j]) < .951f);
            if (i >= 512) assert(left[j] == 0 && right[j] == 0);
            energy += left[j]*left[j] + right[j]*right[j];
        }
    }
    atomic_store(&test.phase, 2);
    status = pthread_join(thread, NULL);
    assert(status == 0 && energy > 0.01);
    sd_release(test.bus);
    puts("PASS mixer: invalid banks, concurrent controls, variable buffers, silence after retirement");
    return 0;
}
