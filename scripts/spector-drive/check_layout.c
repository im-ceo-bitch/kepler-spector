/* Compile as a separate C17 tool from the repository root. Compare the same
   decode and material boundary functions Swift calls with a raw reference. */
#include "../../Spector/Features/DriveLayout.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>

static unsigned char *load(const char *path, size_t *length) {
    FILE *file = fopen(path, "rb");
    assert(file && fseek(file,0,SEEK_END)==0);
    long n=ftell(file);
    assert(n>12 && n<32*1024*1024);
    rewind(file);
    *length=(size_t)n;
    unsigned char *b=malloc(*length);
    assert(b && fread(b,1,*length,file)==*length);
    fclose(file);
    return b;
}
int main(int argc, char **argv) {
    assert(argc==3);
    unsigned char unaligned[1+4*16384]={0};
    unsigned char *indices=unaligned+1;
    assert(sd_indices_valid(indices,16384*4,3));
    assert(!sd_indices_valid(NULL,4,3));
    assert(!sd_indices_valid(indices,0,3));
    assert(!sd_indices_valid(indices,4,2));
    assert(!sd_indices_valid(indices,3,3));
    assert(!sd_indices_valid(indices,4*16385,3));
    indices[16383*4]=3;
    assert(!sd_indices_valid(indices,16384*4,3));
    assert(sd_indices_valid(indices,16383*4,3));
    indices[16383*4]=2;
    assert(sd_indices_valid(indices,16384*4,3));
    memset(indices,0xff,4);
    assert(!sd_indices_valid(indices,4,UINT32_MAX));
    size_t n,m;
    unsigned char *packed=load(argv[1],&n);
    unsigned char *expected=load(argv[2],&m);
    unsigned char *mesh=malloc(m);
    assert(mesh && n==m+4);
    assert(!sd_decode_asset(packed,n-1,mesh,m,0));
    assert(!sd_decode_asset(packed,n,mesh,m,1));
    assert(sd_decode_asset(packed,n,mesh,m,0));
    assert(!memcmp(mesh,expected,m));
    int opaque=sd_opaque_indices(mesh,m);
    uint32_t nv,ni;
    memcpy(&nv,mesh,4);memcpy(&ni,mesh+4,4);
    assert(opaque>0 && opaque%3==0 && (uint32_t)opaque<ni);
    assert(sd_opaque_indices(mesh,m-4)==-1);
    unsigned char *first=mesh+8+48*nv;
    memcpy(first,first+opaque*4,12);
    assert(sd_opaque_indices(mesh,m)==-1);
    memcpy(first,&nv,4);
    assert(sd_opaque_indices(mesh,m)==-1);
    printf("PASS: C decode identical to raw model. %d solid and %d glass triangles, invalid partitions rejected.\n",
           opaque/3, ((int)ni-opaque)/3);
    free(mesh);free(expected);free(packed);
    return 0;
}
