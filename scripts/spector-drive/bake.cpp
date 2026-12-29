// Orthographic sunlight depth map, two adjacent 128 x 2048 m strips.
// Sixteen centimetre depth steps, four samples per metre across the highway.
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <algorithm>
#include <vector>
using namespace std;
struct V {float x,y,z,n[3],rgb[3],m,uv[2];};
static uint8_t dep[8192][1024];
int main(int n,char **files){
 for(int k=1;k<n;k++){
  auto f=fopen(files[k],"rb");if(!f)return 2;
  uint32_t nv,ni;if(fread(&nv,4,1,f)!=1||fread(&ni,4,1,f)!=1||nv>1000000||ni%3)return 3;
  vector<V> vs(nv);if(fread(vs.data(),sizeof(V),nv,f)!=nv)return 4;
  for(auto &v:vs){v.x=(v.x+1.40f*v.z+48.f)*4.f-.5f; v.y=(v.y-.45f*v.z+124.f)*4.f-.5f;}
  for(unsigned i=0;i<ni;i+=3){
   uint32_t idx[3];if(fread(idx,4,3,f)!=3||max({idx[0],idx[1],idx[2]})>=nv)return 5;
   auto a=vs[idx[0]],b=vs[idx[1]],c=vs[idx[2]];
   if(a.m==23||a.m==24)continue;
   int x0=max(0,(int)ceil(min({a.x,b.x,c.x}))),x1=min(511,(int)floor(max({a.x,b.x,c.x})));
   int y0=max(0,(int)ceil(min({a.y,b.y,c.y}))),y1=min(16383,(int)floor(max({a.y,b.y,c.y})));
   float det=(b.x-a.x)*(c.y-a.y)-(b.y-a.y)*(c.x-a.x); if(abs(det)<1e-7)continue;
   for(int y=y0;y<=y1;y++)for(int x=x0;x<=x1;x++){
    float u=((x-a.x)*(c.y-a.y)-(y-a.y)*(c.x-a.x))/det;
    float v=((b.x-a.x)*(y-a.y)-(b.y-a.y)*(x-a.x))/det;
    if(u<0||v<0||u+v>1)continue;
    int z=clamp(int(6.25f*(a.z+(b.z-a.z)*u+(c.z-a.z)*v)+.5f),0,255);
    auto &pixel=dep[y%8192][x+(y/8192)*512];pixel=max(pixel,(uint8_t)z);
   }
  }
  fclose(f);
 }
 auto out=fopen("shade.rg","wb");if(!out)return 6;
 if(fwrite(dep,sizeof(dep),1,out)!=1)return 7;
 return fclose(out);
}
