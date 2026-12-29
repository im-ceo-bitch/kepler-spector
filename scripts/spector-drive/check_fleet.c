// Portable safety tests against the same native loader used by DriveRenderer.
#include "../../Spector/Features/DriveLayout.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <math.h>

int main(int argc,char **argv){
    assert(argc==2);
    FILE *f=fopen(argv[1],"rb");
    assert(f && fseek(f,0,SEEK_END)==0);
    size_t n=(size_t)ftell(f);
    assert(n>28 && n<=64u*1024u*1024u);
    rewind(f);
    unsigned char *data=malloc(n);
    assert(data && fread(data,1,n,f)==n);
    fclose(f);
    assert(!sd_vehicle(data,n,0,NULL,0) && !sd_vehicle(data,n,4,NULL,0));
    size_t start=28;
    for(int id=1;id<=3;id++){
        size_t size=sd_vehicle(data,n,id,NULL,0);
        assert(size>8 && size<=32u*1024u*1024u);
        void *out=malloc(size);
        assert(out && !sd_vehicle(data,n,id,out,size-1));
        assert(!sd_vehicle(data,n-1,id,out,size));
        assert(sd_vehicle(data,n,id,out,size)==size);
        uint32_t v,i;
        memcpy(&v,out,4);
        memcpy(&i,(unsigned char*)out+4,4);
        assert(size==8+48u*v+4u*i);
        int opaque=sd_opaque_indices(out,size);
        assert(opaque>0 && (uint32_t)opaque<i);
        unsigned char *vertices=(unsigned char*)out+8;
        unsigned char *indices=vertices+48*v;
        unsigned seen[256]={0};
        int mat=-1;
        for(uint32_t j=0;j<i;j++){
            uint32_t idx;
            memcpy(&idx,indices+4*j,4);
            assert(idx<v);
            float a[12];
            memcpy(a,vertices+48*idx,48);
            for(int k=0;k<12;k++) assert(isfinite(a[k]));
            assert(fabsf(a[3]*a[3]+a[4]*a[4]+a[5]*a[5]-1.f)<.005f);
            int k=(int)a[9];
            if(j%3==0) mat=k;
            assert(k==mat && k>=0 && k<256);
            seen[k]++;
            assert((j>=(uint32_t)opaque)==(k==12||k==13||k==14||k==17||k==18));
        }
        int parts[]={1,6,7,8,9,10,12,13,14,17,18,103,104,200};
        for(unsigned j=0;j<sizeof(parts)/sizeof(int);j++) assert(seen[parts[j]]);
        size_t last=start+18u*v+3u*i;
        data[last]^=0x80;
        assert(!sd_vehicle(data,n,id,out,size));
        data[last]^=0x80;
        start+=18u*v+4u*i;
        printf("PASS slot %d: %u vertices, %u triangles, %u translucent triangles\n",id,v,i/3,(i-opaque)/3);
        free(out);
    }
    assert(start==n);
    free(data);
    puts("PASS truncation, bounds, index corruption, normals, materials and glass ordering");
    return 0;
}
