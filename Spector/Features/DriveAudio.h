#pragma once
#include <stdint.h>
#include <stddef.h>
#include "DriveDynamics.h"
#include "DriveTraffic.h"

// One owner on the UI thread and a single audio consumer. No callback touches
// an AVAudioSession, a file, the main thread, or a Swift observable object.
typedef struct SDBus SDBus;
SDBus *sd_create(const void *bank, size_t length);
void sd_release(SDBus *bus);
void sd_publish(SDBus *bus, SDState vehicle, int signal);
void sd_publish_traffic(SDBus *bus, const SDState *player, const SDTraffic *flow);
void sd_horn(SDBus *bus);
// Irreversibly silence an outgoing run while its engine stops asynchronously.
void sd_retire(SDBus *bus);
void sd_mix(SDBus *bus, float *left, float *right, uint32_t count);
