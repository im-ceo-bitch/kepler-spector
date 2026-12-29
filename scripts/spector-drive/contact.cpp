// Bake short-range ambient occlusion from the real Comfort mesh.
// Usage: c++ -O3 -std=c++17 contact.cpp -o contact && ./contact car.bin
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <vector>
#include <cstdlib>
#include <cassert>

struct V {
 float x,y,z;
 float operator[](int j)const{return j==0?x:(j==1?y:z);}
 V operator+(V a)const{return {x+a.x,y+a.y,z+a.z};}
 V operator-(V a)const{return {x-a.x,y-a.y,z-a.z};}
 V operator*(float a)const{return {x*a,y*a,z*a};}
};
V cross(V a,V b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
float dot(V a,V b){return a.x*b.x+a.y*b.y+a.z*b.z;}
V unit(V a){return a*(1/std::sqrt(std::max(1e-10f,dot(a,a))));}
struct Vertex{V p,n,c;float k,u,v;};
static_assert(sizeof(Vertex)==48);
struct Facet { V a,e,f,mid; };
struct Branch {
 V lo{10,10,10},hi{-10,-10,-10}; int left=-1,right=-1,start=0,end=0;
 void add(V p){
  lo={std::min(lo.x,p.x),std::min(lo.y,p.y),std::min(lo.z,p.z)};
  hi={std::max(hi.x,p.x),std::max(hi.y,p.y),std::max(hi.z,p.z)};
 }
};
std::vector<Facet> tris;
std::vector<Branch> nodes;
int build(int a,int b){
 Branch n;
 for(int i=a;i<b;i++){const Facet&t=tris[i];n.add(t.a);n.add(t.a+t.e);n.add(t.a+t.f);}
 n.start=a;n.end=b;
 if(b-a>7){
  V w=n.hi-n.lo;int axis=w.x>w.y?0:1;if(w.z>w[axis])axis=2;
  int c=(a+b)/2;
  std::nth_element(tris.begin()+a,tris.begin()+c,tris.begin()+b,[axis](const Facet&x,const Facet&y){return x.mid[axis]<y.mid[axis];});
  n.left=build(a,c);n.right=build(c,b);
 }
 nodes.push_back(n);return int(nodes.size())-1;
}
float hit(V o,V d,int root,float maxD){
 int stack[48]={root},j=1;
 V inv={1/(d.x+1e-19f),1/(d.y+1e-19f),1/(d.z+1e-19f)};
 while(j>0){
  const Branch& n=nodes[stack[--j]];
  float near=.0015f,far=maxD;
  for(int a=0;a<3;a++){
   float t1=(n.lo[a]-o[a])*inv[a],t2=(n.hi[a]-o[a])*inv[a];
   near=std::max(near,std::min(t1,t2));far=std::min(far,std::max(t1,t2));}
  if(near>far) continue;
  if(n.left!=-1){stack[j++]=n.left;stack[j++]=n.right;continue;}
  for(int i=n.start;i<n.end;i++){
   const Facet&t=tris[i];V p=cross(d,t.f);float det=dot(t.e,p);
   if(std::abs(det)<1e-11f)continue;
   float r=1/det;V q=o-t.a;float a=dot(q,p)*r;if(a<0||a>1)continue;
   V u=cross(q,t.e);float b=dot(d,u)*r;if(b<0||a+b>1)continue;
   float h=dot(t.f,u)*r;if(h>.0015f&&h<maxD)maxD=h;
  }
 }
 return maxD;
}
bool transparent(int k){return k==12||k==13||k==14||k==17||k==18;}
int main(int argc,char **argv){
 if(argc!=2)return 1;
 FILE*file=fopen(argv[1],"rb");assert(file); uint32_t nv,ni;
 assert(fread(&nv,4,1,file)&&fread(&ni,4,1,file)&&ni%3==0&&nv<500000&&ni<2000000);
 std::vector<Vertex> v(nv);std::vector<std::array<uint32_t,3>> faces(ni/3);
 assert(fread(v.data(),48,nv,file)==nv&&fread(faces.data(),4,ni,file)==ni);fclose(file);
 for(auto &f:faces){
  assert(f[0]<nv&&f[1]<nv&&f[2]<nv);
  Vertex a=v[f[0]],b=v[f[1]],c=v[f[2]];
  assert(a.k==b.k&&a.k==c.k);
  if(dot(cross(b.p-a.p,c.p-a.p),a.n+b.n+c.n)<0)std::swap(f[1],f[2]);
  if(transparent(int(a.k))||a.k==11)continue;
  tris.push_back({a.p,b.p-a.p,c.p-a.p,(a.p+b.p+c.p)*(1.f/3)});
 }
 int root=build(0,(int)tris.size());
 constexpr int N=64;
 std::array<V,N> hemi;
 for(int i=0;i<N;i++){
  float r=(i+.5f)/N,theta=i*2.39996323f;
  hemi[i]={sqrtf(r)*cosf(theta),sqrtf(r)*sinf(theta),sqrtf(1-r)};
 }
 #pragma omp parallel for schedule(dynamic,128)
 for(int i=0;i<int(nv);i++){
  Vertex& u=v[i];int k=int(u.k);
  if(transparent(k)||(k==0&&std::abs(u.c.x-85.f/255)<.0001f)||(k>=5&&k<=10))continue;
  V n=unit(u.n);V x=unit(cross(n,std::abs(n.z)>.85f?V{1,0,0}:V{0,0,1})),y=cross(n,x);
  V o=u.p+n*.0035f;
  float occlusion=0,reach=(k==15?.38f:.22f);
  for(V h:hemi){
   V d=x*h.x+y*h.y+n*h.z;float t=hit(o,d,root,reach);
   occlusion+=(1-t/reach)/(1+9*t);
  }
  // Thin trim should not throw a discontinuous vertex-shadow across a door.
  // Keep contact on concave material, reduce it on smooth white enamel.
  float energy=(k==1||k==11)?.43f:.82f;
  float factor=1-std::min(.66f,occlusion*(energy/N));
  factor=roundf(factor*100)*.01f;
  u.c=u.c*factor;
 }
 // Native, GLES and the standalone viewer all consume the same index ranges.
 std::stable_partition(faces.begin(),faces.end(),[&](auto f){return !transparent(int(v[f[0]].k));});
 file=fopen(argv[1],"wb");assert(file);
 assert(fwrite(&nv,4,1,file)&&fwrite(&ni,4,1,file));
 assert(fwrite(v.data(),48,nv,file)==nv&&fwrite(faces.data(),4,ni,file)==ni);
 fclose(file);
 printf("Comfort: %u vertices, %u triangles, %d rays/vertex.\n",nv,ni/3,N);
}
