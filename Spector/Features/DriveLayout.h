#ifndef SPECTOR_DRIVE_LAYOUT
#define SPECTOR_DRIVE_LAYOUT
#include <stdint.h>
#include <stddef.h>
#include <string.h>

// Inverse byte-plane delta. It restores the same little-endian bytes that
// Blender tooling and the GPU expect. Run once on load, never per frame.
static inline void sd_plane(const uint8_t *src, uint8_t *dst, size_t count, size_t stride) {
    for (size_t k=0;k<stride;k++) {
        uint8_t value=0;
        const uint8_t *stream=src+k*count;
        for(size_t i=0;i<count;i++) {
            value=(uint8_t)(value + stream[i]);
            dst[i*stride+k]=value;
        }
    }
}
static inline int sd_decode_asset(const void *input, size_t length,
                                  void *output, size_t capacity, int shade) {
    if (!input || !output || length<12 || length-4!=capacity ||
        length>32*1024*1024 || memcmp(input,"SDD1",4)) return 0;
    const uint8_t *src=(const uint8_t *)input+4;
    uint8_t *dst=(uint8_t *)output;
    if (shade) return 0; // Stage 4 shadow atlas is native R8.
    {
        uint32_t nv, ni;
        memcpy(&nv,src,4);
        memcpy(&ni,src+4,4);
        if(nv<3 || ni<3 || ni%3 || 8ull+48ull*nv+4ull*ni!=capacity) return 0;
        memcpy(dst,src,8);
        sd_plane(src+8,dst+8,nv,48);
        sd_plane(src+8+48*nv,dst+8+48*nv,ni,4);
    }
    return 1;
}
// A bounded chunk keeps debug Swift from dispatching one unsafe read for
// every triangle index. No alignment is assumed of mapped Data or slices.
static inline int sd_indices_valid(const void *src, size_t length, uint32_t vertices) {
    if (!src || vertices < 3 || !length || length % 4 || length > 16384u * 4) return 0;
    const uint8_t *p = (const uint8_t *)src;
    for (size_t i=0; i<length; i+=4) {
        uint32_t index;
        memcpy(&index,p+i,4);
        if (index >= vertices) return 0;
    }
    return 1;
}
// Index partition made by contact.cpp. Reject malformed streams instead of
// treating opaque paint as alpha-blended or sampling outside the vertex data.
static inline int sd_opaque_indices(const void *src, size_t length) {
    if (!src || length<8 || length>32*1024*1024) return -1;
    const uint8_t *p=(const uint8_t *)src;
    uint32_t nv, ni;
    memcpy(&nv,p,4);memcpy(&ni,p+4,4);
    if(nv<3 || !ni || ni%3 || length!=8ull+48ull*nv+4ull*ni)return -1;
    int opaque=(int)ni;
    for(uint32_t j=0;j<ni;j+=3){
        uint32_t index;
        float k;
        memcpy(&index,p+8+48*nv+4*j,4);
        if(index>=nv)return -1;
        memcpy(&k,p+8+48*index+36,4);
        if(k==12 || k==13 || k==14 || k==17 || k==18){
            if(opaque==(int)ni) opaque=(int)j;
        }else if(opaque!=(int)ni)return -1;
    }
    return opaque;
}
// Native fleet stream. Three pairs of counts, followed by delta planes for
// position (.083 mm), normals, paint, optical groups, local UV and topology.
static inline size_t sd_vehicle(const void *input,size_t length,int slot,void *output,size_t capacity) {
    if(!input || length<28 || length>64u*1024u*1024u || slot<1 || slot>3 ||
       memcmp(input,"SDF1",4)) return 0;
    const uint8_t *src=(const uint8_t *)input;
    size_t offset=28, selected=0;
    uint32_t nv=0,ni=0;
    for(int s=1;s<=3;s++) {
        uint32_t v,i;
        memcpy(&v,src+s*8-4,4);
        memcpy(&i,src+s*8,4);
        if(v<3 || !i || i%3 || 8ull+48ull*v+4ull*i>32u*1024u*1024u) return 0;
        if(slot==s){nv=v;ni=i;selected=offset;}
        offset+=18u*v+4u*i;
    }
    if(offset!=length) return 0;
    const size_t size=8+48u*nv+4u*ni;
    if(!output) return size;
    if(size!=capacity) return 0;
    uint8_t *dst=(uint8_t *)output;
    memcpy(dst,src+slot*8-4,8);
    const uint8_t *p=src+selected;
    uint16_t wide[6]={0};
    uint8_t narrow[6]={0};
    for(uint32_t j=0;j<nv;j++) {
        float x[12];
        for(unsigned k=0;k<6;k++) {
            wide[k]=(uint16_t)(wide[k]+p[j+2*k*nv]+256u*p[j+(2*k+1)*nv]);
            narrow[k]=(uint8_t)(narrow[k]+p[j+(12+k)*nv]);
            x[k]=(int16_t)wide[k]/(k<3?12000.f:1023.f);
            x[k+6]=narrow[k]/(k==3?1.f:255.f);
        }
        int m=narrow[3]%100;
        if(m>=20 || narrow[3]>=220) return 0;
        if(x[3]*x[3]+x[4]*x[4]+x[5]*x[5]<.01f) return 0;
        memcpy(dst+8+48*j,x,48);
    }
    p+=18u*nv;
    uint32_t index=0;
    for(uint32_t j=0;j<ni;j++) {
        index+=p[j] | ((uint32_t)p[j+ni]<<8) | ((uint32_t)p[j+2*ni]<<16) | ((uint32_t)p[j+3*ni]<<24);
        if(index>=nv) return 0;
        memcpy(dst+8+48*nv+4*j,&index,4);
    }
    int solid=sd_opaque_indices(output,size);
    return solid>0 && solid<(int)ni ? size : 0;
}
#endif
