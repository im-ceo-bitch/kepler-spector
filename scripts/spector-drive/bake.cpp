// Offline light-space depth for the static landscape. Packed as two bytes per texel.
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <algorithm>
#include <vector>
using namespace std;
struct V {float x,y,z,n[3],rgb[3],m,uv[2];};
const int w=2048,h=4096;
uint16_t dep[h][w];
int main(int n,char **files){
 for(int k=1;k<n;k++){
  auto f=fopen(files[k],"rb");if(!f)return 2;
  uint32_t nv,ni;fread(&nv,4,1,f);fread(&ni,4,1,f);
  vector<V> vs(nv);fread(vs.data(),sizeof(V),nv,f);
  for(auto &v:vs){v.x=(v.x+1.40f*v.z+60.f)*10.f-.5f; v.y=(v.y-.45f*v.z+48.f)*10.f-.5f;}
  for(unsigned i=0;i<ni;i+=3){
   uint32_t idx[3];fread(idx,4,3,f);
   auto a=vs[idx[0]],b=vs[idx[1]],c=vs[idx[2]];
   if(a.m==23||a.m==24)continue;
   int x0=max(0,(int)ceil(min({a.x,b.x,c.x}))),x1=min(w-1,(int)floor(max({a.x,b.x,c.x})));
   int y0=max(0,(int)ceil(min({a.y,b.y,c.y}))),y1=min(h-1,(int)floor(max({a.y,b.y,c.y})));
   float det=(b.x-a.x)*(c.y-a.y)-(b.y-a.y)*(c.x-a.x); if(abs(det)<1e-7)continue;
   for(int y=y0;y<=y1;y++)for(int x=x0;x<=x1;x++){
    float u=((x-a.x)*(c.y-a.y)-(y-a.y)*(c.x-a.x))/det;
    float v=((b.x-a.x)*(y-a.y)-(b.y-a.y)*(x-a.x))/det;
    if(u<0||v<0||u+v>1)continue;
    int z=clamp(int(256*(8+a.z+(b.z-a.z)*u+(c.z-a.z)*v)),0,65535);
    dep[y][x]=max(dep[y][x],(uint16_t)z);
   }
  }
  fclose(f);
 }
 auto out=fopen("shade.rg","wb");fwrite(dep,sizeof(dep),1,out);fclose(out);
}
