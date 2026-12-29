#pragma once
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

// SPCRDZ01 transports SPCTRT01 without changing the graph or any release ID.
// Only fixed-width little-endian words. The caller supplies a pinned byte
// count and authenticates the reconstructed graph before any routing.
typedef struct {
    const uint8_t *next;
    size_t remaining;
} SpectorRoadInput;

typedef enum { SGRLiteral, SGRDelta, SGRRoadPair } SpectorRoadLane;

static inline int spectorRoadLane(SpectorRoadInput *src, uint32_t *out, size_t count,
                                  size_t stride, SpectorRoadLane kind) {
    if (!count) return 1;
    if (src->remaining < 4 || count > 9000000) return 0;
    uint32_t size;
    memcpy(&size, src->next, 4);
    if (!size || size > src->remaining - 4) return 0;
    uint8_t *planes = (uint8_t *)malloc(count * 4);
    if (!planes) return 0;
    z_stream decoder = {0};
    decoder.next_in = (Bytef *)(src->next + 4);
    decoder.avail_in = size;
    decoder.next_out = planes;
    decoder.avail_out = (uInt)(count * 4);
    int valid = 0;
    if (inflateInit(&decoder) == Z_OK) {
        valid = inflate(&decoder, Z_FINISH) == Z_STREAM_END &&
                decoder.avail_in == 0 && decoder.avail_out == 0;
        inflateEnd(&decoder);
    }
    if (valid) {
        uint32_t previous = 0;
        for (size_t i = 0; i < count; i++) {
            uint32_t v = (uint32_t)planes[i] | ((uint32_t)planes[i+count] << 8)
                | ((uint32_t)planes[i+2*count] << 16) | ((uint32_t)planes[i+3*count] << 24);
            if (kind != SGRLiteral) {
                previous += (v >> 1) ^ (0u - (v & 1u));
                v = previous;
            }
            out[kind == SGRRoadPair ? 4*(i/2) + (i&1) : stride*i] = v;
        }
        src->next += (size_t)size + 4;
        src->remaining -= (size_t)size + 4;
    }
    free(planes);
    return valid;
}

// Turn ranks address only the outgoing edges of the incoming road's endpoint.
// Build a bounded, temporary index. A malformed rank never indexes raw memory.
static inline int spectorRoadTargets(uint32_t nodes, uint32_t edges, uint32_t states,
                                      uint32_t count, const uint32_t *roads,
                                      const uint32_t *remap, const uint32_t *offset,
                                      uint32_t *targets) {
    if (offset[0] || offset[states] != count) return 0;
    uint32_t *end = (uint32_t *)calloc(nodes + edges + 1, 4);
    if (!end) return 0;
    uint32_t *order = end + nodes + 1;
    int valid = 0;
    for (uint32_t i = 0; i < edges; i++) end[roads[4*i]+1]++;
    for (uint32_t i = 1; i <= nodes; i++) end[i] += end[i-1];
    for (uint32_t i = 0; i < edges; i++) order[end[roads[4*i]]++] = i;
    for (uint32_t state = 0; state < states; state++) {
        uint32_t incoming = state < edges ? state : remap[state-edges];
        if (incoming >= edges || offset[state] > offset[state+1] || offset[state+1] > count) goto done;
        uint32_t node = roads[4*incoming + 1];
        uint32_t first = node ? end[node-1] : 0;
        for (uint32_t i = offset[state]; i < offset[state+1]; i++) {
            uint32_t token = targets[i];
            if (token & 0x80000000u) {
                targets[i] = token & 0x7fffffffu;
                if (targets[i] >= states) goto done;
            } else {
                if (token >= end[node] - first) goto done;
                targets[i] = order[first + token];
            }
        }
    }
    valid = 1;
done:
    free(end);
    return valid;
}

static inline int spectorUnpackRoad(const void *bytes, size_t length, void *output, size_t capacity) {
    if (!bytes || !output || length <= 152 || capacity < 144 || capacity > 36000000 ||
        ((uintptr_t)output & 3u) || memcmp(bytes, "SPCRDZ01SPCTRT01", 16)) return 0;
    uint32_t *w = (uint32_t *)output;
    memcpy(w, (const uint8_t *)bytes + 8, 144);
    uint32_t n = w[22], e = w[23], states = w[24], arcs = w[25], refs = w[28];
    if (!n || n > 1000000 || !e || e > states || states > 1000000 || !w[26] || !w[27]) return 0;
    uint64_t grid = (uint64_t)w[26] * w[27] + 1;
    if (grid > 9000000 || 4 * (36 + 2*n + 4*e + states-e + states+1 + grid + arcs + refs) != capacity) return 0;
    SpectorRoadInput src = {(const uint8_t *)bytes + 152, length - 152};
    uint32_t *roads = w + 36 + 2*n;
    uint32_t *remap = roads + 4*e;
    uint32_t *offsets = remap + (states-e);
    uint32_t *turns = offsets + states + 1;
    uint32_t *cells = turns + arcs;
    if (!spectorRoadLane(&src, w+36, n, 2, SGRDelta) ||
        !spectorRoadLane(&src, w+37, n, 2, SGRDelta) ||
        !spectorRoadLane(&src, roads, 2*e, 0, SGRRoadPair) ||
        !spectorRoadLane(&src, roads+2, e, 4, SGRLiteral) ||
        !spectorRoadLane(&src, roads+3, e, 4, SGRLiteral)) return 0;
    uint32_t previous = 0;
    for (uint32_t i = 0; i < e; i++) {
        uint32_t *pair = roads + 4*i;
        if (pair[0] >= n || pair[1] >= n) return 0;
        if (!pair[2]) pair[2] = previous;
        previous = pair[2];
        uint32_t key = pair[3];
        if (!key || !previous) return 0;
        if (key & 0x80000000u) pair[3] = key & 0x7fffffffu;
        else {
            if (key > 255) return 0;
            uint64_t duration = (36ull*previous + 10*key - 1) / (10*key);
            if (duration > UINT32_MAX) return 0;
            pair[3] = (uint32_t)duration;
        }
    }
    return spectorRoadLane(&src, remap, states-e, 1, SGRLiteral) &&
           spectorRoadLane(&src, offsets, states+1, 1, SGRDelta) &&
           spectorRoadLane(&src, turns, arcs, 1, SGRLiteral) &&
           spectorRoadTargets(n, e, states, arcs, roads, remap, offsets, turns) &&
           spectorRoadLane(&src, cells, (size_t)grid, 1, SGRDelta) &&
           spectorRoadLane(&src, cells+grid, refs, 1, SGRDelta) &&
           src.remaining == 0;
}
