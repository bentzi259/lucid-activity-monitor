// Metal Shading Language source for the Neural cosmos. The Command Line Tools have no `metal` compiler, so this is
// compiled at run time with MTLDevice.makeLibrary(source:). It is a port of the approved web showpiece (WebGL2 / GLSL).
// Buffer 0 = the scene uniforms `S` (layout = CosmosScene.O), buffer 1 = a per-draw float4, buffer 2 = per-draw data.
enum CosmosShaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

struct S {
  float4x4 uVP; float4 uCam; float4 uCore; float4 uView; float4 uRight; float4 uUp; float4 uFwd; float4 uFocus;
  float4 uB[12]; float4 uC[12]; float4 uO[12]; float4 uRip[4]; float4 uS0[14]; float4 uS1[14]; float4 uFan; float4 uGpu;
};

inline uint pcg(uint v){ uint s=v*747796405u+2891336453u; uint w=((s>>((s>>28u)+4u))^s)*277803737u; return (w>>22u)^w; }
inline float rnd(uint v){ return float(pcg(v))*(1.0/4294967295.0); }
inline float ss(float a,float b,float x){ float t=clamp((x-a)/(b-a),0.0,1.0); return t*t*(3.0-2.0*t); }

float hx(constant S& u, float2 p, int skip){
  float r2=dot(p,p); float h=-u.uCore.x/sqrt(r2+0.22)-u.uCore.y*exp(-r2/7.0);
  for(int i=0;i<12;i++){ if(i==skip) continue; float2 d=p-u.uB[i].xy; h-=u.uB[i].z/sqrt(dot(d,d)+0.16); }
  if(skip>=0) h-=u.uB[skip].z*2.5;
  float DM=u.uCore.z;
  h = h<0.0 ? -DM*(1.0-exp(h/DM)) : h;
  for(int i=0;i<4;i++){ float age=u.uRip[i].z; if(age<0.0) continue; float x=length(p-u.uRip[i].xy)-age*1.7; h+=u.uRip[i].w*exp(-x*x*3.0)*cos(x*7.0)*exp(-age*0.55)*smoothstep(0.0,0.25,age); }
  return h;
}
float dimOf(constant S& u, int b){
  float f=1.0; if(u.uFocus.x>-0.5) f=mix(1.0,(b==int(u.uFocus.x+0.5))?1.0:0.14,u.uFocus.y);
  float h=1.0; if(u.uFocus.z>-0.5) h=mix(1.0,(b==int(u.uFocus.z+0.5))?1.0:0.5,u.uFocus.w);
  return f*h;
}
float3 pcol(float P){ float3 c0=float3(0.12,0.72,1.0), c1=float3(1.0,0.5,0.12), c2=float3(1.0,0.12,0.08); return P<0.6? mix(c0,c1,P/0.6) : mix(c1,c2,(P-0.6)/0.4); }
float3 hazeTint(float far){ return mix(float3(1.0),float3(0.55,0.72,1.35),far); }

struct FS { float4 pos [[position]]; float2 uv; float2 tuv; };
vertex FS fsq_vs(uint vid [[vertex_id]]){ float2 p=float2(float((vid<<1)&2),float(vid&2)); FS o; o.uv=p; o.tuv=float2(p.x,1.0-p.y); o.pos=float4(p*2.0-1.0,0.5,1.0); return o; }

struct LV { float4 pos [[position]]; float4 c; };
struct PV { float4 pos [[position]]; float psize [[point_size]]; float4 c; float4 e; };
inline LV hidden(){ LV o; o.pos=float4(2.0,2.0,2.0,1.0); o.c=float4(0.0); return o; }
inline PV hiddenP(){ PV o; o.pos=float4(2.0,2.0,2.0,1.0); o.psize=0.0; o.c=float4(0.0); o.e=float4(0.0); return o; }

// ---- nebula bake (equirect, once)
inline float h3(float3 i){ int3 q=int3(i); return rnd(pcg(uint(q.x)*73856093u)^pcg(uint(q.y)*19349663u+7u)^pcg(uint(q.z)*83492791u+13u)); }
inline float n3(float3 p){ float3 i=floor(p), f=fract(p); f=f*f*(3.0-2.0*f);
  return mix(mix(mix(h3(i),h3(i+float3(1,0,0)),f.x),mix(h3(i+float3(0,1,0)),h3(i+float3(1,1,0)),f.x),f.y),
             mix(mix(h3(i+float3(0,0,1)),h3(i+float3(1,0,1)),f.x),mix(h3(i+float3(0,1,1)),h3(i+float3(1,1,1)),f.x),f.y),f.z); }
inline float fbm(float3 p){ float a=0.5,s=0.0; for(int i=0;i<6;i++){ s+=a*n3(p); p=p*2.03+float3(11.3,7.1,3.7); a*=0.5; } return s; }
fragment float4 bake_fs(FS in [[stage_in]]){
  float2 vUv=in.tuv; float lon=vUv.x*6.2831853, lat=(vUv.y-0.5)*3.1415927; float3 d=float3(cos(lat)*cos(lon),sin(lat),cos(lat)*sin(lon));
  float3 w=d*2.0+float3(fbm(d*1.5),fbm(d*1.5+5.0),fbm(d*1.5+9.0))*1.3;
  float n1=fbm(w*1.4), n2=fbm(w*2.6+4.0), n3v=fbm(d*5.0+20.0);
  float band=0.28+0.72*smoothstep(-0.15,0.55,d.y);
  float3 c=float3(0.0);
  c+=float3(0.30,0.20,0.85)*pow(smoothstep(0.42,0.85,n1),1.6)*0.55;
  c+=float3(0.05,0.45,0.75)*pow(smoothstep(0.50,0.9,n2),1.8)*0.40;
  c+=float3(0.75,0.25,0.55)*pow(smoothstep(0.62,0.95,n3v*0.6+n1*0.5),2.0)*0.22;
  c*=band; c+=float3(0.006,0.008,0.02);
  return float4(c*0.75,1.0); }

fragment float4 bg_fs(FS in [[stage_in]], constant S& u [[buffer(0)]], texture2d<float> neb [[texture(0)]]){
  constexpr sampler sm(filter::linear, s_address::repeat, t_address::clamp_to_edge);
  float2 q=in.uv*2.0-1.0; float3 d=normalize(u.uFwd.xyz+q.x*u.uRight.w*u.uRight.xyz+q.y*u.uFwd.w*u.uUp.xyz);
  // texture rows run top to bottom: the bake wrote latitude along the texture's y
  float2 uv=float2(atan2(d.z,d.x)/6.2831853+0.5, asin(clamp(d.y,-1.0,1.0))/3.1415927+0.5);
  float3 c=neb.sample(sm,uv).rgb*1.5;
  float P=u.uCore.w; float3 hz=pcol(P);
  float up=exp(-max(d.y,0.0)*16.0), dn=exp(-max(-d.y,0.0)*9.0);
  float g=(d.y>=0.0?up:dn*0.85);
  c+=hz*g*(0.07+0.30*P)*0.9;
  c+=float3(0.10,0.16,0.55)*exp(-abs(d.y)*5.0)*0.12;
  float below=ss(0.0,-0.55,d.y); c=mix(c,c*0.35+float3(0.006,0.01,0.03),below*0.7);
  return float4(c,1.0); }

// ---- stars
vertex PV stars_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]]){
  uint id=vid; float z=rnd(id*4u+1u)*2.0-1.0, ph=rnd(id*4u+2u)*6.2831853; float r=sqrt(1.0-z*z); float3 d=float3(r*cos(ph),z,r*sin(ph));
  float m=rnd(id*4u+3u); float br=0.6+pow(rnd(id*4u+4u),4.0)*16.0;
  float tw=0.85+0.15*sin(u.uCam.w*(0.6+m*2.4)+m*40.0);
  PV o; o.pos=u.uVP*float4(u.uCam.xyz+d*100.0,1.0); o.psize=(1.1+2.4*pow(m,3.0))*u.uView.y;
  float3 col=mix(float3(0.7,0.8,1.0),float3(1.0,0.85,0.7),rnd(id*4u+5u));
  o.c=float4(col*br*tw*smoothstep(-0.12,0.06,d.y)*0.9,1.0); o.e=float4(0.0); return o; }
fragment float4 stars_fs(PV in [[stage_in]], float2 pc [[point_coord]]){ float2 q=pc*2.0-1.0; float a=exp(-dot(q,q)*3.0); return float4(in.c.rgb*a,1.0); }

// ---- event horizon disc, lens ring
struct DV { float4 pos [[position]]; float2 vP; };
vertex DV disc_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]]){
  float2 c=float2((vid&1u)==0u?-1.0:1.0,(vid&2u)==0u?-1.0:1.0); float Q=u.uView.x*3.4; float2 p=c*Q;
  float y=hx(u,float2(u.uView.x,0.0),-1)-0.02; DV o; o.vP=c*3.4; o.pos=u.uVP*float4(p.x,y,p.y,1.0); return o; }
fragment float4 disc_fs(DV in [[stage_in]], constant S& u [[buffer(0)]], constant float4& k [[buffer(1)]]){
  float r=length(in.vP); float ang=atan2(in.vP.y,in.vP.x); float3 pc=pcol(u.uCore.w);
  if(k.x<0.5){ if(r>=1.0) discard_fragment(); return float4(0.0,0.0,0.0,1.0); }
  if(r<1.0) discard_fragment();
  float t=u.uCam.w;
  // the fans: uFan.x = strength (idle = a hint), uFan.y = the flow phase that advances with the fan effort, uFan.z = heat 0...1
  // (how hard the fans work). The core keeps its memory-pressure colour; the heat shows as a faint shimmer on its glow, and the
  // streamlines below carry warm light outwards from the horizon.
  float fs=u.uFan.x, heat=u.uFan.z, fph=u.uFan.y; float3 coolC=float3(0.34,0.78,1.0), warmC=float3(1.0,0.40,0.10);
  float shimW=heat*exp(-(r-1.0)*2.2);
  float shim=1.0+0.30*shimW*sin(r*34.0-t*5.5+3.0*ang+1.6*sin(ang*5.0+t*0.8));
  float ring=exp(-pow((r-1.035)/0.045,2.0))*(1.0+0.10*heat*sin(ang*9.0-t*3.0));
  float halo=(0.55*exp(-pow((r-1.0)/0.32,2.0))+0.18*exp(-(r-1.0)*2.2))*shim;
  float hot=0.62+0.38*cos(ang-t*0.55)+0.15*sin(ang*3.0+t*0.9);
  float3 inner=mix(pc,float3(1.0,0.95,0.85),0.65);
  float3 col=inner*ring*(2.4+3.4*hot)+pc*halo*(0.9+0.9*hot);
  float a=1.0-smoothstep(1.0,1.03,r);
  // airflow: thin streamlines in the disc plane, circulating round the core and spiralling outwards (log-spiral field).
  // Three layers (36, 72, 144 lines) so the density holds with distance; pulses travel outwards along each line; only a share of
  // the lines is lit at low effort. fwidth keeps every line one pixel wide at any perspective.
  float lr=log(max(r,1.0));
  float angB=atan2(-in.vP.y,-in.vP.x);
  float wA=min(fwidth(ang),fwidth(angB)); float wL=fwidth(lr);
  float dens=mix(0.28,1.0,ss(0.0,0.8,fs));
  float3 air=float3(0.0);
  for(int k=0;k<3;k++){
    float N=30.0*float(1<<k);
    float inK=(k==0)?1.0:ss(1.05+0.45*float(k),1.55+0.55*float(k),r);
    float wob=(0.035+0.03*heat*exp(-(r-1.0)*1.1))*sin(ang*2.0+r*1.6+0.7*float(k)+0.6*heat*sin(r*7.0-t*3.0));
    float sA=(ang+2.1*lr+wob)/6.2831853*N;
    float cI=floor(sA); float f=fract(sA)-0.5;
    float w=max(N/6.2831853*(wA+2.1*wL),1e-3);
    float d=abs(f)/w;
    float line=1.0-ss(0.3,1.0,d);
    float h=rnd(uint(int(cI+977.0*float(k)+4000.0)));
    float on=step(h,dens);
    float L=0.8+1.0*rnd(uint(int(cI))+17u+uint(k)*131u);
    float tq=fract((r-fph*0.45*(0.8+0.4*rnd(uint(int(cI))+29u)))/L+h*3.7);
    float pulse=exp(-pow((tq-0.5)/0.12,2.0));
    float lum=line*on*inK*(0.06+0.94*pulse)*(1.2-0.3*float(k));
    float warm=heat*exp(-(r-1.0)*0.7)*(0.7+0.3*pulse);
    air+=mix(mix(coolC,float3(0.75,0.93,1.0),pulse*0.2),warmC,clamp(warm,0.0,0.95))*lum;
  }
  float airF=ss(1.03,1.22,r)*(1.0-ss(2.0,3.25,r));
  col+=air*airF*fs*1.15;
  // the GPU: a magenta aurora ring outside the lens ring. uGpu.x = strength (0.1 idle ... 1 fully busy), uGpu.y = the phase of the bright
  // arc that travels round the core. A thin ring, a wider soft veil with slow ripples, and a comet-like arc: all in the disc plane.
  float gs=u.uGpu.x, gph=u.uGpu.y; float3 gC=float3(1.0,0.36,0.72), gH=float3(1.0,0.78,0.92);
  float gring=exp(-pow((r-1.34)/0.028,2.0));
  float gveil=exp(-pow((r-1.38)/0.20,2.0))*(0.45+0.55*sin(ang*5.0-gph*1.7+3.0*sin(ang*2.0+gph*0.6)));
  float garc=pow(0.5+0.5*cos(ang-gph),5.0);
  float gtick=pow(0.5+0.5*sin(ang*36.0+gph*2.0),8.0)*exp(-pow((r-1.46)/0.05,2.0));
  float3 gcol=gC*(gring*(0.35+1.9*garc)+gveil*0.20)+gH*(gring*garc*0.9+gtick*0.35);
  col+=gcol*gs*smoothstep(1.2,1.26,r)*(1.0-ss(1.9,2.4,r))*1.5;
  return float4(col*smoothstep(1.0,1.012,r)*(1.0-smoothstep(2.6,3.3,r)),a); }
vertex DV lens_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]]){
  float2 c=float2((vid&1u)==0u?-1.0:1.0,(vid&2u)==0u?-1.0:1.0); float R=u.uView.x; float3 cen=float3(0.0,hx(u,float2(R,0.0),-1)-0.02,0.0);
  DV o; o.vP=c*2.2; float3 wp=cen+(u.uRight.xyz*c.x+u.uUp.xyz*c.y)*R*2.2; o.pos=u.uVP*float4(wp,1.0); return o; }
fragment float4 lens_fs(DV in [[stage_in]], constant S& u [[buffer(0)]]){
  float r=length(in.vP); float3 pc=pcol(u.uCore.w);
  float ya=in.vP.y/max(r,1e-3); float arc=0.05+0.95*pow(ss(-0.1,0.95,ya),1.8); float ring=exp(-pow((r-1.16)/0.016,2.0))*arc; float glow=exp(-pow((r-1.16)/0.16,2.0))*0.14*arc;
  float3 c=mix(pc,float3(1.0,0.95,0.9),0.5)*ring*1.3+pc*glow*0.8; return float4(c,1.0); }

// ---- neural lattice
inline float2 nodeP(float4 L,int i,int j){ float2 cell=float2(2.0*L.x/(L.z-1.0),2.0*L.y/(L.w-1.0)); float2 g=float2(-L.x+float(i)*cell.x,-L.y+float(j)*cell.y); uint id=uint(j*int(L.z)+i); float2 jit=float2(rnd(id*2u+11u),rnd(id*2u+12u))-0.5; return g+jit*cell*0.85; }
float3 latLit(constant S& u, float2 p){ float3 c=float3(0.0);
  for(int j=0;j<14;j++){ float4 s0=u.uS0[j]; float4 s1=u.uS1[j]; if(s1.x<=0.001) continue; float2 pa=s0.xy, pb=s0.zw; float2 ab=pb-pa; float t=clamp(dot(p-pa,ab)/max(dot(ab,ab),1e-4),0.0,1.0); float d=length(p-pa-ab*t);
    float wd=(s1.z>0.5)?0.075:0.07; float w=exp(-d*d/wd); float pulse=exp(-pow((t-s1.y)/(s1.z>0.5?0.11:0.075),2.0));
    if(s1.z<0.5){ c+=float3(0.55,0.42,1.0)*w*(0.18+0.5*s1.x)+float3(0.85,0.78,1.0)*w*pulse*(0.9+1.6*s1.x); }
    else { c+=float3(1.0,0.78,0.40)*w*pulse*5.5*s1.x+float3(1.0,0.5,0.2)*w*0.55*s1.x*step(0.0,s1.y)*smoothstep(0.0,0.12,s1.y)*(1.0-0.6*s1.y); } }
  for(int i=0;i<12;i++){ float2 d=p-u.uB[i].xy; float w=exp(-dot(d,d)/(0.9+1.6*u.uB[i].z)); c+=u.uC[i].rgb*(0.10+u.uC[i].a)*u.uB[i].w*w*1.25; }
  return c; }
vertex LV lat_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]], constant float4& L [[buffer(1)]]){
  const int SEG=14; int id=int(vid); int e=id/(SEG*2); int w=id%(SEG*2); int seg=w/2+(w&1); float s=float(seg)/float(SEG);
  int node=e/3; int k=e%3; int nx=int(L.z); int ny=int(L.w); int i=node%nx; int j=node/nx;
  int i2=i+((k!=1)?1:0), j2=j+((k!=0)?1:0); bool ok=(i2<nx&&j2<ny)&&(rnd(uint(e)*5u+3u)>((k==2)?0.72:0.10));
  if(!ok) return hidden();
  float2 p=mix(nodeP(L,i,j),nodeP(L,i2,j2),s); float h=hx(u,p,-1)-0.62; float3 wp=float3(p.x,h,p.y);
  LV o; o.pos=u.uVP*float4(wp,1.0);
  float dist=length(wp-u.uCam.xyz); float far=1.0-exp(-dist*0.04); float edge=max(abs(p.x)/L.x,abs(p.y)/L.y); float ef=1.0-smoothstep(0.55,1.0,edge);
  float hor=smoothstep(u.uView.x*0.9,u.uView.x*1.2,length(p));
  float3 Lc=latLit(u,p); float3 col=float3(0.50,0.40,1.0)*0.20+Lc;
  o.c=float4(col*hazeTint(far)*(1.0-far*0.5)*ef*hor,1.0); return o; }
fragment float4 line_fs(LV in [[stage_in]]){ return float4(in.c.rgb,1.0); }
vertex PV node_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]], constant float4& L [[buffer(1)]]){
  int id=int(vid); int nx=int(L.z); int i=id%nx, j=id/nx; float2 p=nodeP(L,i,j); float h=hx(u,p,-1)-0.62; float3 wp=float3(p.x,h,p.y);
  PV o; o.pos=u.uVP*float4(wp,1.0);
  float dist=length(wp-u.uCam.xyz); float far=1.0-exp(-dist*0.04); float edge=max(abs(p.x)/L.x,abs(p.y)/L.y); float ef=1.0-smoothstep(0.55,1.0,edge);
  float hor=smoothstep(u.uView.x*0.9,u.uView.x*1.2,length(p)); float3 Lc=latLit(u,p); float m=max(Lc.r,max(Lc.g,Lc.b));
  o.psize=(1.9+6.5*clamp(m,0.0,1.4))*u.uView.y*clamp(10.0/dist,0.6,1.4);
  o.c=float4((float3(0.6,0.5,1.0)*0.42+Lc*1.2)*hazeTint(far)*(1.0-far*0.5)*ef*hor,1.0); o.e=float4(0.0); return o; }
fragment float4 node_fs(PV in [[stage_in]], float2 pc [[point_coord]]){ float2 q=pc*2.0-1.0; float a=exp(-dot(q,q)*3.2); return float4(in.c.rgb*a,1.0); }

// ---- spacetime fabric
vertex LV fabric_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]], constant float4& G [[buffer(1)]]){
  int id=int(vid); int segs=int(G.z); int n=int(G.y); int per=segs*2; int line=id/per; int w=id%per; int seg=w/2; int e=w&1;
  float s=float(seg+e)/G.z; int dir=line/n; int li=line%n; float E=G.x;
  float a=-E+2.0*E*float(li)/float(n-1); float b=-E+2.0*E*s; float2 p=(dir==0)?float2(b,a):float2(a,b);
  float h=hx(u,p,-1); float sl=length(float2(hx(u,p+float2(0.06,0.0),-1)-h,hx(u,p+float2(0.0,0.06),-1)-h))/0.06; float3 wp=float3(p.x,h,p.y);
  LV o; o.pos=u.uVP*float4(wp,1.0);
  float dist=length(wp-u.uCam.xyz); float far=1.0-exp(-dist*0.035);
  float edge=max(abs(p.x),abs(p.y))/E; float ef=1.0-smoothstep(0.5,1.0,edge); ef*=ef;
  float dT=clamp(-h/2.6,0.0,1.0);
  float3 base=mix(mix(float3(0.34,0.38,1.0),float3(0.30,0.70,1.0),clamp(sl*0.7,0.0,1.0)),float3(0.10,0.9,1.0),dT);
  float3 hot=pcol(u.uCore.w); base=mix(base,hot,u.uCore.w*smoothstep(0.45,1.0,dT)*0.9);
  float rr=length(p); float r2g=rr*rr; float hor=smoothstep(u.uView.x*0.98,u.uView.x*1.22,rr);
  float spot=0.38+0.62*exp(-r2g/26.0); float lum=(G.w)*spot*(0.20+1.1*dT*dT+0.55*clamp(sl,0.0,2.2)+0.25*smoothstep(0.0,0.4,-h));
  float rip=max(h,0.0)*1.6;
  o.c=float4((base*lum+float3(0.55,0.6,1.0)*rip*G.w)*hazeTint(far)*(1.0-far*0.55)*ef*hor,1.0); return o; }

// ---- dust
vertex PV dust_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]]){
  uint id=vid; float a=rnd(id*7u+1u), b=rnd(id*7u+2u), c=rnd(id*7u+3u), m=rnd(id*7u+4u), t=rnd(id*7u+5u);
  float2 p; float wgt=1.0;
  if(m<0.50){ p=float2((a*2.0-1.0)*9.0,(b*2.0-1.0)*9.0); }
  else if(m<0.74){ float r=pow(a,1.7)*6.2; float an=b*6.2831853; p=float2(cos(an)*r,sin(an)*r*0.82); }
  else { int k=int(a*12.0)%12; float al=u.uB[k].w; float rr=pow(b,1.8)*(0.25+3.2*sqrt(max(u.uB[k].z,0.0))); float an=c*6.2831853+u.uCam.w*0.35/(rr+0.3); p=u.uB[k].xy+float2(cos(an),sin(an))*rr; wgt=al*(0.6+1.6*sqrt(max(u.uB[k].z,0.0))); }
  float h=hx(u,p,-1)+(c-0.5)*0.05+0.015; float3 wp=float3(p.x,h,p.y);
  PV o; o.pos=u.uVP*float4(wp,1.0);
  float dist=length(wp-u.uCam.xyz); float far=1.0-exp(-dist*0.04);
  float edge=max(abs(p.x),abs(p.y))/9.0; float ef=1.0-smoothstep(0.5,1.0,edge);
  float dT=clamp(-h/2.6,0.0,1.0); float tw=0.55+0.45*sin(u.uCam.w*(0.5+t*1.5)+t*50.0);
  float hor=smoothstep(u.uView.x*1.0,u.uView.x*1.3,length(p));
  float3 col=mix(float3(0.62,0.7,1.0),mix(float3(0.3,0.95,1.0),pcol(u.uCore.w),u.uCore.w*0.8),dT);
  o.psize=(0.8+1.5*c*c+1.4*dT)*u.uView.y;
  o.c=float4(col*(0.06+0.28*dT+0.30*c*c)*tw*wgt*ef*hor*(1.0-far*0.6)*hazeTint(far),1.0); o.e=float4(0.0); return o; }
fragment float4 dust_fs(PV in [[stage_in]], float2 pc [[point_coord]]){ float2 q=pc*2.0-1.0; float a=exp(-dot(q,q)*2.5); return float4(in.c.rgb*a,1.0); }

// ---- orbit rings and light trails
vertex LV ring_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]], constant float4& A [[buffer(1)]]){
  const int RS=200; int id=int(vid); int per=RS*2; int b=id/per; int w=id%per; int seg=w/2+(w&1); float a=float(seg)/float(RS)*6.2831853;
  float al=u.uB[b].w; if(al<0.01) return hidden();
  float r=u.uO[b].y; float2 p=float2(cos(a)*r,sin(a)*r*0.82); float h=hx(u,p,b)+0.02; float3 wp=float3(p.x,h,p.y);
  LV o; o.pos=u.uVP*float4(wp,1.0);
  float dist=length(wp-u.uCam.xyz); float far=1.0-exp(-dist*0.04);
  float3 col=mix(float3(0.62,0.68,1.0),u.uC[b].rgb,0.45); o.c=float4(col*0.16*A.x*al*dimOf(u,b)*(1.0-far*0.5),1.0); return o; }
vertex PV trail_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]]){
  const int TL=170; int id=int(vid); int b=id/TL; int s=id%TL; float t=float(s)/float(TL); float al=u.uB[b].w;
  if(al<0.01) return hiddenP();
  float4 O=u.uO[b]; float a=O.x-t*O.z; float2 p=float2(cos(a)*O.y,sin(a)*O.y*0.82); float h=hx(u,p,b)+0.06; float3 wp=float3(p.x,h,p.y);
  PV o; o.pos=u.uVP*float4(wp,1.0); float f=pow(1.0-t,2.2);
  float act=u.uC[b].a; float sz=(0.12+0.10*act)*(0.35+0.65*f); o.psize=min(sz*u.uView.z/o.pos.w,u.uView.w)+1.0;
  float3 col=u.uC[b].rgb; o.c=float4(pow(col,float3(1.5))*f*(0.14+0.5*act)*al*dimOf(u,b),1.0); o.e=float4(0.0); return o; }
fragment float4 trail_fs(PV in [[stage_in]], float2 pc [[point_coord]]){ float2 q=pc*2.0-1.0; float a=exp(-dot(q,q)*3.5); return float4(in.c.rgb*a,1.0); }

// ---- instanced bodies, moons and pulse packets (glow sprites, then lit spheres)
vertex PV inst_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]], constant float4& K [[buffer(1)]], constant float4* inst [[buffer(2)]]){
  float4 aP=inst[vid*3u], aC=inst[vid*3u+1u], aD=inst[vid*3u+2u];
  PV o; o.pos=u.uVP*float4(aP.xyz,1.0); float px=2.0*aP.w*u.uView.z/o.pos.w; float sc=K.x>0.5?K.x:1.0; o.psize=clamp(px*sc,1.0,u.uView.w);
  o.c=float4(aC.rgb,aD.x); o.e=float4(aC.a,aD.y,sc,0.0); return o; }
fragment float4 inst_fs(PV in [[stage_in]], float2 pc [[point_coord]]){
  float2 q=pc*2.0-1.0; float r2=dot(q,q);
  if(in.e.z>1.5){ if(r2>1.0) discard_fragment(); float fall=(1.0-r2); fall*=fall; float g=exp(-r2*4.0)*fall; float amt=in.e.z>5.0?0.04:0.105; return float4(in.c.rgb*g*(0.3+in.e.x*0.4)*amt*in.c.a,1.0); }
  if(r2>1.0) discard_fragment(); float3 n=float3(q.x,-q.y,sqrt(1.0-r2)); float3 L=normalize(float3(-0.45,0.65,0.62));
  float ndl=max(dot(n,L),0.0); float fr=pow(1.0-n.z,3.0); float3 R=reflect(-L,n); float sp=pow(max(R.z,0.0),48.0);
  float3 hue=pow(in.c.rgb,float3(1.6)); float3 em=hue*(0.42+0.35*in.e.x)*(0.35+0.9*pow(n.z,1.5));
  float3 col=hue*0.04+hue*ndl*0.35+em+fr*mix(in.c.rgb,float3(0.8,0.9,1.0),0.12)*(0.4+in.e.x*0.2)+sp*float3(0.6,0.65,0.8);
  float edge=1.0-ss(0.93,1.0,sqrt(r2)); return float4(col*in.c.a*edge,1.0); }

vertex LV mline_vs(uint vid [[vertex_id]], constant S& u [[buffer(0)]], constant float4& K [[buffer(1)]], constant float4* lv [[buffer(2)]]){
  float4 a=lv[vid]; LV o; o.pos=u.uVP*float4(a.xyz,1.0); o.c=float4(K.xyz*a.w,1.0); return o; }

// ---- post: half-res copy, bloom pyramid, composite
vertex FS post_vs(uint vid [[vertex_id]]){ float2 p=float2(float((vid<<1)&2),float(vid&2)); FS o; o.uv=p; o.tuv=float2(p.x,1.0-p.y); o.pos=float4(p*2.0-1.0,0.0,1.0); return o; }
constexpr sampler lin(filter::linear, mip_filter::linear, address::clamp_to_edge);
fragment float4 copy_fs(FS in [[stage_in]], texture2d<float> T [[texture(0)]], constant float4& K [[buffer(1)]]){
  float2 uv=in.tuv, tx=K.xy;
  float3 c=T.sample(lin,uv+tx*float2(-0.5,-0.5),level(0)).rgb+T.sample(lin,uv+tx*float2(0.5,-0.5),level(0)).rgb+T.sample(lin,uv+tx*float2(-0.5,0.5),level(0)).rgb+T.sample(lin,uv+tx*float2(0.5,0.5),level(0)).rgb;
  return float4(min(c*0.25,float3(64.0)),1.0); }
inline float3 preF(float3 c, float first){ if(first<0.5) return c; float l=max(c.r,max(c.g,c.b)); float k=max(l-0.75,0.0)/max(l,1e-4); return c*k; }
fragment float4 down_fs(FS in [[stage_in]], texture2d<float> T [[texture(0)]], constant float4& K [[buffer(1)]]){
  float2 vUv=in.tuv; float2 tx=K.xy; float first=K.z;
  #define SMP(dx,dy) preF(T.sample(lin,vUv+float2(dx,dy)*tx,level(0)).rgb,first)
  float3 a=SMP(-2,2),b=SMP(0,2),c=SMP(2,2),d=SMP(-2,0),e=SMP(0,0),f=SMP(2,0),g=SMP(-2,-2),h=SMP(0,-2),i=SMP(2,-2),j=SMP(-1,1),k=SMP(1,1),l=SMP(-1,-1),m=SMP(1,-1);
  float3 g0=(a+b+d+e)*0.25, g1=(b+c+e+f)*0.25, g2=(d+e+g+h)*0.25, g3=(e+f+h+i)*0.25, g4=(j+k+l+m)*0.25;
  float w0=(first>0.5?1.0/(1.0+dot(g0,float3(0.33))):1.0)*0.125, w1=(first>0.5?1.0/(1.0+dot(g1,float3(0.33))):1.0)*0.125, w2=(first>0.5?1.0/(1.0+dot(g2,float3(0.33))):1.0)*0.125, w3=(first>0.5?1.0/(1.0+dot(g3,float3(0.33))):1.0)*0.125, w4=(first>0.5?1.0/(1.0+dot(g4,float3(0.33))):1.0)*0.5;
  return float4((g0*w0+g1*w1+g2*w2+g3*w3+g4*w4)/(w0+w1+w2+w3+w4),1.0); }
fragment float4 up_fs(FS in [[stage_in]], texture2d<float> T [[texture(0)]], constant float4& K [[buffer(1)]]){
  float2 vUv=in.tuv; float2 d=K.xy*K.z;
  float3 c=T.sample(lin,vUv,level(0)).rgb*4.0;
  c+=(T.sample(lin,vUv+float2(-d.x,0),level(0)).rgb+T.sample(lin,vUv+float2(d.x,0),level(0)).rgb+T.sample(lin,vUv+float2(0,-d.y),level(0)).rgb+T.sample(lin,vUv+float2(0,d.y),level(0)).rgb)*2.0;
  c+=T.sample(lin,vUv+d,level(0)).rgb+T.sample(lin,vUv-d,level(0)).rgb+T.sample(lin,vUv+float2(d.x,-d.y),level(0)).rgb+T.sample(lin,vUv+float2(-d.x,d.y),level(0)).rgb;
  return float4(c/16.0*K.w,1.0); }
inline float3 aces(float3 x){ return clamp((x*(2.51*x+0.03))/(x*(2.43*x+0.59)+0.14),0.0,1.0); }
inline float hash2(float2 p){ float3 p3=fract(float3(p.xyx)*0.1031); p3+=dot(p3,p3.yzx+33.33); return fract((p3.x+p3.y)*p3.z); }
struct CP { float4 P; float4 Q; float4 F; float4 G; };
fragment float4 comp_fs(FS in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float> half_ [[texture(1)]], texture2d<float> bloom [[texture(2)]], constant CP& k [[buffer(1)]]){
  float2 uv=in.tuv; float2 d=uv-0.5; d.x*=k.P.x; float r2=dot(d,d);
  float2 off=(uv-0.5)*k.F.y*(0.35+r2*2.6);
  float3 sh; sh.r=scene.sample(lin,uv+off,level(0)).r; sh.g=scene.sample(lin,uv,level(0)).g; sh.b=scene.sample(lin,uv-off,level(0)).b;
  float3 bl=half_.sample(lin,uv,level(1.6)).rgb;
  float tilt=smoothstep(0.75,1.0,abs(uv.y-0.5)*2.0)*0.3;
  float fd=length((uv-k.Q.zw)*float2(k.P.x,1.0)); float fo=k.Q.y*smoothstep(0.12,0.75,fd)*0.95;
  float coc=clamp(max(tilt*(1.0-k.Q.y*0.6),fo),0.0,1.0);
  float3 c=mix(sh,bl,coc);
  float3 b=bloom.sample(lin,uv,level(0)).rgb; c+=b*k.P.z;
  c*=k.F.z; c=aces(c);
  float lum=dot(c,float3(0.299,0.587,0.114)); c=mix(c*float3(0.93,0.97,1.08),c*float3(1.04,1.0,0.97),smoothstep(0.25,0.9,lum));
  c=mix(float3(dot(c,float3(0.299,0.587,0.114))),c,1.22); c=pow(max(c,0.0),float3(1.0/2.2));
  c*=1.0-0.62*smoothstep(0.25,1.05,sqrt(r2)*1.25);
  if(k.G.y>0.001){
    // storage: a faint ellipse around the scene; the bright part (from 12 o'clock, clockwise) is the share of the disk in use
    float2 q=(uv-float2(0.5,k.G.z))*float2(k.P.x,1.0); float2 ab=float2(0.43*k.P.x,0.385);
    float e=length(q/ab); float lw=1.0-smoothstep(0.0,fwidth(e)*1.3,abs(e-1.0));
    float t=atan2(q.x/ab.x,-q.y/ab.y)/6.2831853; t=t<0.0?t+1.0:t;
    float fill=step(t,k.G.x); float a=k.G.x*6.2831853; float2 pe=ab*float2(sin(a),-cos(a));
    float knob=(1.0-smoothstep(0.0,0.011,length(q-pe)));
    // subtle pressure: the bright arc warms from blue to amber to red as the SSD gets busy (nothing below 40 %)
    float3 hot=mix(float3(0.52,0.78,1.0),mix(float3(1.0,0.72,0.28),float3(1.0,0.38,0.32),smoothstep(0.75,0.9,k.G.w)),smoothstep(0.35,0.5,k.G.w));
    c+=(mix(float3(0.50,0.60,0.88)*0.16,hot*0.55,fill)*lw+float3(0.7,0.88,1.0)*0.8*knob)*k.G.y;
  }
  float gr=hash2(in.pos.xy+k.Q.x*61.7)+hash2(in.pos.yx*1.3+k.Q.x*17.1)-1.0; c+=gr*k.P.w*(1.0-0.5*lum);
  return float4(c,1.0); }
"""#
}

/// The shader source the renderer compiles, for the launch prewarm (HeroPrewarm).
public enum CosmosPrewarm { public static var librarySource: String { CosmosShaders.source } }
