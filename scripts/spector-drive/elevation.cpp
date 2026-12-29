// Z-buffered orthographic mesh projection. Reads a raw Comfort mesh on stdin.
// +X to passenger side, +Y forward, Z up. Output is a 2D stream of swatch IDs.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>
using namespace std;
struct V {float x,y,z,n[3],r,g,b,k,u,v;};
static_assert(sizeof(V)==48);
struct P {double x,y,z;};
int main(int argc,char **argv) {
  if(argc!=5)return 1;
  int dir=atoi(argv[1]),w=atoi(argv[2]),h=atoi(argv[3]);
  const double scale=atof(argv[4]);
  if(dir<0||dir>3||w<1||h<1||w>8192||h>8192||scale<=0)return 2;
  uint32_t nv,ni;
  if(!fread(&nv,4,1,stdin)||!fread(&ni,4,1,stdin)||!nv||nv>500000||!ni||ni>2000000||ni%3)return 3;
  vector<V> v(nv);
  vector<uint32_t> I(ni);
  vector<unsigned char> alpha(1640*244);
  if(fread(v.data(),sizeof(V),nv,stdin)!=nv||fread(I.data(),4,ni,stdin)!=ni||
     fread(alpha.data(),1,alpha.size(),stdin)!=alpha.size())return 4;
  vector<P> p;
  vector<float> z(w*h,-10);
  vector<unsigned char> img(w*h,0);
  for(auto vert:v){
    P t=dir==0?P{-vert.y,-vert.z,-vert.x}:dir==1?P{-vert.y,-vert.x,vert.z}:
        dir==2?P{-vert.x,-vert.z,vert.y}:P{vert.x,-vert.z,-vert.y};
    t.x=w*.5+(t.x-(dir<2?.1:0))*scale;
    t.y=h*.5+(t.y+(dir==1?0:.74))*scale;
    p.push_back(t);
  }
  for(uint32_t j=0;j<ni;j+=3){
    if(max({I[j],I[j+1],I[j+2]})>=nv)return 5;
    P a=p[I[j]],b=p[I[j+1]],c=p[I[j+2]];
    auto A=v[I[j]],B=v[I[j+1]],C=v[I[j+2]];
    int k=int(A.k)%100;
    auto den=(b.x-a.x)*(c.y-a.y)-(c.x-a.x)*(b.y-a.y);
    if(fabs(den)<1e-8)continue;
    int l=max(0,int(ceil(min({a.x,b.x,c.x})))),r=min(w-1,int(floor(max({a.x,b.x,c.x}))));
    int t=max(0,int(ceil(min({a.y,b.y,c.y})))),d=min(h-1,int(floor(max({a.y,b.y,c.y}))));
    for(int y=t;y<=d;y++)for(int x=l;x<=r;x++){
      double u=((x-a.x)*(c.y-a.y)-(y-a.y)*(c.x-a.x))/den;
      double q=((b.x-a.x)*(y-a.y)-(b.y-a.y)*(x-a.x))/den;
      if(u<0||q<0||u+q>1)continue;
      int offset=x+y*w;
      float value=(1-u-q)*a.z+b.z*u+c.z*q;
      if(value<=z[offset])continue;
      int id=3;
      if(k==11){
        int s=int(1639*((1-u-q)*A.u+u*B.u+q*C.u)),t0=int(243*((1-u-q)*A.v+u*B.v+q*C.v));
        if(alpha[t0*1640+s]<120)continue;
      }else if(k==1)id=1;
      else if(k==12||k==13||k==14||k==2)id=2;
      else if(k==3||k==16)id=A.r>.46?4:3;
      else if(k==17||k==18)continue;
      else if(k>=5&&k<=7)id=5;
      else if(k==10)id=6;
      else if(k==4)id=7;
      else if(k==0&&A.r>.34)id=4;
      z[offset]=value;
      img[offset]=id;
    }
  }
  return fwrite(img.data(),1,img.size(),stdout)==img.size()?0:6;
}
