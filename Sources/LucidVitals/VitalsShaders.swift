// Metal Shading Language source for Holographic vitals. The Command Line Tools have no `metal` compiler, so this is compiled at
// run time with MTLDevice.makeLibrary(source:). It is a port of the picture's original WebGL2 / GLSL design.
// Buffer 0 = the scene uniforms `U` (layout = VitalsScene.uniformFloats), buffer 1 = a per-draw float4 array, buffer 2 = per-draw data.
enum VitalsShaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

struct U { float4x4 VP; float4 res; float4 misc; float4 ard[8]; float4 col[8]; float4 exc[24]; };
// res = RW, RH, point scale, dpr.  misc = time, cam yaw*4, cam pitch*4, gain.  ard[l] = fire phase, fire rate, dim.

inline float sq(float x){ return x*x; }
inline float sr(float a,float b,float x){ float t=clamp((x-a)/(b-a),0.0,1.0); return t*t*(3.0-2.0*t); }

struct FS { float4 pos [[position]]; float2 uv; float2 tuv; };
vertex FS fsq_vs(uint vid [[vertex_id]]){ float2 p=float2(float((vid<<1)&2),float(vid&2)); FS o; o.uv=p; o.tuv=float2(p.x,1.0-p.y); o.pos=float4(p*2.0-1.0,0.0,1.0); return o; }

// ---- background: deep gradient + soft volumetric light shafts
inline float h21(float2 p){ p=fract(p*float2(123.34,456.21)); p+=dot(p,p+45.32); return fract(p.x*p.y); }
inline float vn(float2 p){ float2 i=floor(p), f=fract(p); f=f*f*(3.0-2.0*f); return mix(mix(h21(i),h21(i+float2(1,0)),f.x),mix(h21(i+float2(0,1)),h21(i+float2(1,1)),f.x),f.y); }
inline float fbm(float2 p){ float a=0.5, s=0.0; for(int i=0;i<4;i++){ s+=a*vn(p); p=p*2.03+float2(7.1,3.7); a*=0.5; } return s; }
fragment float4 bg_fs(FS in [[stage_in]], constant U& u [[buffer(0)]]){
  float2 uv=in.uv-0.5; uv.x*=u.res.x/u.res.y; float2 cam=u.misc.yz; uv+=cam*0.05;
  float r=length(uv);
  float3 c=float3(0.004,0.007,0.016);
  c+=float3(0.010,0.028,0.052)*exp(-r*r*2.4);
  c+=float3(0.030,0.010,0.050)*exp(-sq(length(uv-float2(0.46,-0.05)))*7.0);
  float n=fbm(uv*3.2+cam*0.4+float2(0.0,u.misc.x*0.004));
  c+=float3(0.006,0.020,0.040)*sr(0.35,0.9,n)*exp(-r*1.6);
  return float4(c,1.0);
}

// ---- grid / monitor frame on a world-space quad.  G0 = c0.xy c1.xy, G1 = z cell pxu a, G2 = col.rgb lanes, G3 = laneH
struct GV { float4 pos [[position]]; float2 w; };
vertex GV grid_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant float4* G [[buffer(1)]]){
  float2 q=float2(float(vid&1), float((vid>>1)&1)); float2 w=mix(G[0].xy,G[0].zw,q); GV o; o.w=w; o.pos=u.VP*float4(w,G[1].x,1.0); return o; }
inline float gline(float2 g){ float2 f=abs(fract(g-0.5)-0.5)/fwidth(g); return 1.0-min(min(f.x,f.y),1.0); }
fragment float4 grid_fs(GV in [[stage_in]], constant float4* G [[buffer(1)]]){
  float2 c0=G[0].xy, c1=G[0].zw; float cell=G[1].y, pxu=G[1].z, ga=G[1].w;
  float minor=gline(in.w/cell), major=gline(in.w/(cell*5.0));
  float2 uv=(in.w-c0)/(c1-c0);
  float edge=sr(0.0,0.07,uv.x)*sr(1.0,0.93,uv.x)*sr(0.0,0.05,uv.y)*sr(1.0,0.95,uv.y);
  float a=(0.045*minor+0.11*major)*edge;
  float ly=uv.y*G[2].w; float sep=1.0-min(abs(fract(ly+0.5)-0.5)/fwidth(ly),1.0);
  a+=0.10*sep*sr(0.0,0.03,uv.x)*sr(1.0,0.97,uv.x);
  float2 sz=(c1-c0)*pxu; float2 p=uv*sz; float2 d=min(p,sz-p); float t=1.4, L=26.0;
  float br=((d.x<t&&d.y<L)?1.0:0.0)+((d.y<t&&d.x<L)?1.0:0.0); br=min(br,1.0);
  a+=br*0.9;
  return float4(G[2].xyz*a*ga,1.0);
}

// ---- tissue nodes (point sprites with depth-of-field bokeh).  Data: 6 floats per node (x y z phase lane size)
struct NV { float4 pos [[position]]; float psize [[point_size]]; float3 c; float coc; };
vertex NV node_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant float4& K [[buffer(1)]], const device float* nd [[buffer(2)]]){
  uint b=vid*6u; float3 aP=float3(nd[b],nd[b+1],nd[b+2]); float aPh=nd[b+3]; int l=int(nd[b+4]+0.5); float aSz=nd[b+5];
  float4 c=u.VP*float4(aP,1.0);
  float4 ard=u.ard[l];
  float age=fract(ard.x-aPh)/max(ard.y,0.05);
  float fl=exp(-age*2.9)*step(age,3.5);
  float boost=0.0;
  for(int i=0;i<24;i++){ float4 e=u.exc[i]; if(e.w>0.0){ float3 d=aP-e.xyz; boost+=e.w*exp(-dot(d,d)*1.1); } }
  float coc=clamp(abs(c.w-K.y)*0.085,0.0,1.25);
  float fog=exp(-max(c.w-10.0,0.0)*0.045);
  float lum=(0.03+fl*0.95+boost*2.4)*ard.z*fog*K.x;
  NV o; o.c=u.col[l].rgb*lum; o.coc=coc;
  float sz=aSz*(1.0+coc*2.2)*(1.0+fl*0.7+boost*0.8);
  o.psize=clamp(sz*u.res.z/c.w,1.0,200.0);
  o.c/=(1.0+coc*coc*9.0);
  o.pos=c; return o; }
fragment float4 node_fs(NV in [[stage_in]], float2 pc [[point_coord]]){
  float2 p=pc*2.0-1.0; float r=length(p);
  float core=exp(-r*r*5.5);
  float disc=sr(1.0,0.78,r)*(0.55+0.45*sr(0.35,1.0,r));
  float s=mix(core,disc,clamp(in.coc*1.4,0.0,1.0));
  return float4(in.c*s,1.0); }

// ---- tissue edges (curved wires; a pulse travels from the firing neuron).  Data: 6 floats per vertex (x y z t phase lane)
struct EV { float4 pos [[position]]; float3 c; float t; float age; float b; };
vertex EV edge_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant float4& K [[buffer(1)]], const device float* ed [[buffer(2)]]){
  uint b=vid*6u; float3 aP=float3(ed[b],ed[b+1],ed[b+2]); float aT=ed[b+3], aPh=ed[b+4]; int l=int(ed[b+5]+0.5);
  float4 c=u.VP*float4(aP,1.0); float4 ard=u.ard[l];
  float age=fract(ard.x-aPh)/max(ard.y,0.05);
  float boost=0.0; for(int i=0;i<24;i++){ float4 e=u.exc[i]; if(e.w>0.0){ float3 d=aP-e.xyz; boost+=e.w*exp(-dot(d,d)*0.9); } }
  float fog=exp(-max(c.w-10.0,0.0)*0.05);
  EV o; o.t=aT; o.age=age; o.b=boost*fog*ard.z; o.c=u.col[l].rgb*ard.z*fog*K.x; o.pos=c; return o; }
fragment float4 edge_fs(EV in [[stage_in]]){
  float front=in.age/0.55;
  float pulse=exp(-sq((in.t-front)/0.11))*step(in.age,0.9)*1.9;
  float tail=exp(-in.age*3.0)*0.35*step(in.t,front);
  float base=0.13;
  return float4(in.c*(base+pulse+tail)+in.c*in.b*2.2,1.0); }

// ---- lane ribbons: columns from a buffer (rows = lanes).  R0 = org.xyz row, R1 = len hs head NC, R2 = zoff w mode gain, R3 = colr.rgb hotk
struct RV { float4 pos [[position]]; float age; float side; float colm; };
inline float3 lp(constant U& u, constant float4* R, const device float* rib, float c){
  float NC=R[1].w; float h=rib[int(R[0].w)*int(NC)+int(clamp(c,0.0,NC-1.0))];
  return float3(R[0].x+c/(NC-1.0)*R[1].x, R[0].y+h*R[1].y, R[0].z+R[2].x); }
vertex RV rib_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant float4* R [[buffer(1)]], const device float* rib [[buffer(2)]]){
  float NC=R[1].w; float c=float(vid>>1); float side=(vid&1u)?1.0:-1.0;
  RV o; o.age=fmod(R[1].z-c+NC,NC)/NC; o.colm=c;
  if(R[2].z>0.5){ float3 p=lp(u,R,rib,c); if(side<0.0){ p.y=R[0].y; } o.side=side<0.0?0.0:1.0; o.pos=u.VP*float4(p,1.0); return o; }
  float3 p0=lp(u,R,rib,c-1.0),p1=lp(u,R,rib,c),p2=lp(u,R,rib,c+1.0);
  float4 a=u.VP*float4(p0,1.0), b=u.VP*float4(p1,1.0), d=u.VP*float4(p2,1.0);
  float2 na=a.xy/a.w, nb=b.xy/b.w, nd=d.xy/d.w;
  float2 t=(nd-na)*u.res.xy*0.5; float L=length(t); t=L>1e-5?t/L:float2(1,0); float2 n=float2(-t.y,t.x);
  float2 off=n*side*R[2].y*0.5*2.0/u.res.xy;
  o.pos=float4((nb+off)*b.w,b.z,b.w); o.side=side; return o; }
fragment float4 rib_fs(RV in [[stage_in]], constant float4* R [[buffer(1)]]){
  float age=in.age;
  float mask=sr(0.0,0.03,1.0-age);
  float per=0.05+0.95*exp(-age*3.3);
  float hot=exp(-age*85.0);
  float3 colr=R[3].xyz; float gain=R[2].w, hotk=R[3].w;
  if(R[2].z>0.5){
    float g=pow(max(in.side,0.0),1.6);
    float st=0.8+0.2*sr(0.25,0.75,abs(fract(in.colm/20.0)-0.5)*2.0);
    float a=g*0.34*per*mask*st*gain; return float4(colr*a,1.0); }
  float prof=0.55*exp(-in.side*in.side*1.3)+1.1*exp(-in.side*in.side*12.0);
  float3 col=colr*per*mask*prof*gain;
  col+=float3(1.0,0.96,0.9)*hot*mask*exp(-in.side*in.side*6.0)*hotk;
  return float4(col,1.0); }

// ---- thick polylines (screen-space width), per-vertex colour.  Instance = 16 floats: a.xyz w, b.xyz 0, ca.rgba, cb.rgba
struct PV { float4 pos [[position]]; float4 c; float s; };
vertex PV poly_vs(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]], const device float4* pd [[buffer(2)]]){
  float4 A=pd[iid*4u], B=pd[iid*4u+1u], CA=pd[iid*4u+2u], CB=pd[iid*4u+3u];
  float endv=float(vid>>1), side=(vid&1u)?1.0:-1.0;
  float4 pa=u.VP*float4(A.xyz,1.0), pb=u.VP*float4(B.xyz,1.0);
  float2 na=pa.xy/pa.w, nb=pb.xy/pb.w; float2 d=(nb-na)*u.res.xy*0.5; float L=length(d); d=L>1e-4?d/L:float2(1,0); float2 n=float2(-d.y,d.x);
  float4 p=mix(pa,pb,endv); float2 ndc=p.xy/p.w; float hw=A.w*0.5;
  float2 off=(n*side*hw+d*(endv*2.0-1.0)*hw)*2.0/u.res.xy;
  PV o; o.pos=float4((ndc+off)*p.w,p.z,p.w); o.c=mix(CA,CB,endv); o.s=side; return o; }
fragment float4 poly_fs(PV in [[stage_in]]){ float a=0.5*exp(-in.s*in.s*1.4)+1.05*exp(-in.s*in.s*13.0); return float4(in.c.rgb*in.c.a*a,1.0); }

// ---- glow / ring / flare sprites (additive).  Data: 9 floats per sprite (x y z size r g b a kind)
struct SV { float4 pos [[position]]; float psize [[point_size]]; float4 c; float k [[flat]]; };
vertex SV spr_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], const device float* sd [[buffer(2)]]){
  uint b=vid*9u; float4 c=u.VP*float4(sd[b],sd[b+1],sd[b+2],1.0);
  SV o; o.c=float4(sd[b+4],sd[b+5],sd[b+6],sd[b+7]); o.k=sd[b+8]; o.psize=clamp(sd[b+3]*u.res.z/c.w,1.0,480.0); o.pos=c; return o; }
fragment float4 spr_fs(SV in [[stage_in]], float2 pc [[point_coord]]){
  float2 p=pc*2.0-1.0; float r=length(p); float a;
  if(in.k<0.5) a=exp(-r*r*11.0)*0.8;
  else if(in.k<1.5) a=exp(-sq((r-0.82)/0.075))*sr(1.0,0.9,r);
  else if(in.k<2.5) a=exp(-r*r*26.0)*1.5+exp(-r*r*5.0)*0.12;
  else a=exp(-r*r*10.0)*0.9+0.7*exp(-abs(p.y)*38.0)*exp(-abs(p.x)*2.2)+0.25*exp(-abs(p.x)*38.0)*exp(-abs(p.y)*3.0);
  return float4(in.c.rgb*in.c.a*a,1.0); }

// ---- vital rings (gauge arc + halo) on a world-space quad facing +z.  K0 = c.xyz r, K1 = col.rgb val, K2 = pulse gain
struct QV { float4 pos [[position]]; float2 q; };
vertex QV ring_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant float4* K [[buffer(1)]]){
  float2 q=float2(float(vid&1),float((vid>>1)&1))*2.0-1.0; QV o; o.q=q*1.9; o.pos=u.VP*float4(K[0].xy+q*K[0].w*1.9,K[0].z,1.0); return o; }
fragment float4 ring_fs(QV in [[stage_in]], constant float4* K [[buffer(1)]]){
  const float PI=3.14159265;
  float r=length(in.q); float ang=atan2(in.q.x,in.q.y);
  float a0=-PI*0.75, a1=PI*0.75; float th=clamp((ang-a0)/(a1-a0),0.0,1.0);
  bool inside=ang>=a0&&ang<=a1;
  float val0=K[1].w, pulse=K[2].x, gain=K[2].y; float3 colr=K[1].xyz;
  float w=sr(0.03,0.0,abs(r-0.86)-0.055);
  float track=(inside?1.0:0.0)*w*0.16;
  float val=(inside&&th<=val0)?1.0:0.0;
  float grad=pow(clamp(th/max(val0,0.02),1e-4,1.0),1.6);
  float arc=val*w*(0.42+0.62*grad);
  float capA=a0+val0*(a1-a0); float2 cp=float2(sin(capA),cos(capA))*0.86; float2 dq=in.q-cp; float cap=exp(-dot(dq,dq)/0.0045)*1.5+exp(-dot(dq,dq)/0.04)*0.12;
  float glow=val*exp(-sq((r-0.86)/0.2))*0.07*grad;
  float tk=0.0; if(inside){ float k=fract((ang-a0)/(a1-a0)*27.0); tk=sr(0.1,0.0,abs(k-0.5)-0.03)*sr(0.76,0.7,r)*sr(0.62,0.68,r)*0.28; }
  float inner=exp(-sq((r-0.56)/0.012))*0.22+exp(-sq((r-0.52)/0.05))*0.04*pulse;
  float shock=exp(-sq((r-(0.95+0.9*(1.0-pulse)))/0.09))*pulse*0.6*step(0.001,pulse);
  float flare=exp(-r*r*3.0)*pulse*0.15;
  float3 col=colr*(track+arc+glow+tk+inner+flare+shock)+float3(1.0)*cap*val*0.7+colr*cap*val*0.35;
  col*=gain*(1.0+0.6*pulse);
  return float4(col,1.0); }

// ---- the Cooling card's gauge: one holographic rotor per fan (twin rotors on this Mac).  World-space quad facing +z, q in design points (y up).
// K0 = c.xyz, world size of a design point | K1 = col.rgb gain | K2 = rotors, separation, rotor radius, - | K3, K4 = per rotor: angle, effort, blur (blade pitches), target effort
// Each rotor: an effort ring (idle speed to top speed) with end ticks and a notch at the target, and seven swept blades. The blades are motion-blurred
// analytically: the blade profile (a rectangle in angle) is averaged over the angle one exposure sweeps, a closed-form overlap; past one blade pitch it
// becomes a soft disc. The drawn angle turns slower than real (FanMotion); the blur carries the real speed.
struct FQ { float4 pos [[position]]; float2 q; };
vertex FQ fan_vs(uint vid [[vertex_id]], constant U& u [[buffer(0)]], constant float4* K [[buffer(1)]]){
  float2 c=float2(float(vid&1),float((vid>>1)&1))*2.0-1.0;
  float2 h=float2(K[2].y+K[2].z*1.45, K[2].z*1.45);
  FQ o; o.q=c*h; o.pos=u.VP*float4(K[0].xy+o.q*K[0].w,K[0].z,1.0); return o; }
fragment float4 fan_fs(FQ in [[stage_in]], constant float4* K [[buffer(1)]]){
  const float PI=3.14159265;
  float3 colr=K[1].xyz; float gain=K[1].w; float R=K[2].z, sep=K[2].y; int n=int(K[2].x+0.5);
  float3 acc=float3(0.0);
  for(int i=0;i<2;i++){
    if(i>=n) break;
    float cx=(n==2)?(i==0?-sep:sep):0.0;
    float2 p=(in.q-float2(cx,0.0))/R; float r=length(p);
    if(r>1.5) continue;
    float4 P=(i==0)?K[3]:K[4];
    float ph=P.x, eff=P.y, blur=P.z, tgt=P.w;
    float px=max(fwidth(p.x),1e-4);
    float ang=atan2(p.x,p.y);
    float a0=-PI*0.75, a1=PI*0.75; float th=clamp((ang-a0)/(a1-a0),0.0,1.0); bool inside=ang>=a0&&ang<=a1;
    // ring
    float w=sr(0.035,0.0,abs(r-0.90)-0.045);
    float track=(inside?1.0:0.0)*w*0.16;
    float e2=max(eff,0.02);
    float lit=(inside&&th<=e2)?1.0:0.0;
    float grad=pow(clamp(th/max(e2,0.02),1e-4,1.0),1.6);
    float arc=lit*w*(0.42+0.70*grad);
    float capA=a0+e2*(a1-a0); float2 cp=float2(sin(capA),cos(capA))*0.90; float2 dq=p-cp;
    float cap=exp(-dot(dq,dq)/0.006)*1.5+exp(-dot(dq,dq)/0.05)*0.12;
    float tk=0.0; if(inside){ float kk=fract((ang-a0)/(a1-a0)*24.0); tk=sr(0.1,0.0,abs(kk-0.5)-0.04)*sr(0.80,0.76,r)*sr(0.66,0.72,r)*0.26; }
    // end ticks (idle speed, top speed) and the target notch
    float dEnd0=abs(ang-a0)*r, dEnd1=abs(ang-a1)*r;
    float endT=(sr(0.03,0.0,min(dEnd0,dEnd1)-0.015))*sr(0.70,0.76,r)*sr(1.10,1.04,r)*0.55;
    float aT=a0+tgt*(a1-a0); float dT=abs(ang-aT)*r;
    float tgtOn=sr(0.015,0.05,abs(tgt-e2));
    float notch=sr(0.035,0.0,dT-0.012)*sr(0.74,0.80,r)*sr(1.16,1.08,r)*tgtOn;
    float3 c=colr*(track+arc+tk+endT*0.6)+float3(1.0)*cap*lit*0.6+colr*cap*lit*0.3+(float3(1.0)*0.5+colr*0.5)*notch*0.9;
    // blades
    const float NB=7.0; float Pt=2.0*PI/NB;
    float a=atan2(p.y,p.x);
    float rr=sr(0.15,0.21,r)*(1.0-sr(0.70,0.745,r));
    float sw=1.25*pow(max(r,0.0),0.85);
    float x=fmod(fmod(a+ph+sw+Pt*0.5,Pt)+Pt,Pt)-Pt*0.5;
    float chord=0.060+0.150*pow(sin(PI*clamp((r-0.13)/0.62,0.0,1.0)),0.8);
    float hw=chord/(2.0*max(r,0.08));
    float D=max(blur*Pt,1.4*px/max(r,0.1));
    float ov=clamp(max(0.0,min(hw,x+D*0.5)-max(-hw,x-D*0.5))/D,0.0,1.0);
    float meanC=clamp(2.0*hw/Pt,0.0,1.0);
    float strobe=sr(0.75,1.25,blur);
    float cov=mix(ov,meanC*0.88+ov*0.22,strobe);
    float rim=exp(-pow(((hw-abs(x))*r)/(1.3*px+0.012),2.0))*(1.0-sr(0.15,0.7,blur))*step(abs(x),hw*1.05);
    c+=colr*rr*(cov*(0.15+0.20*eff)+rim*0.65);
    c+=colr*0.05*rr*cov*sr(0.25,1.0,blur);
    // hub: a ring and a bright dot
    c+=colr*exp(-pow((r-0.18)/0.025,2.0))*0.45+float3(1.0)*sr(0.06,0.04,r)*0.45+colr*sr(0.09,0.03,r)*0.25;
    // faint halo behind the rotor, warmer glow with effort
    c+=colr*exp(-r*r*2.4)*(0.02+0.04*eff);
    acc+=c;
  }
  return float4(acc*gain,1.0); }

// ---- bloom + post
constexpr sampler lin(filter::linear, address::clamp_to_edge);
inline float kar(float3 c){ return 1.0/(1.0+dot(c,float3(0.2126,0.7152,0.0722))); }
fragment float4 down_fs(FS in [[stage_in]], texture2d<float> T [[texture(0)]], constant float4& K [[buffer(1)]]){
  float2 uv=in.tuv, d=K.xy; float first=K.z, thr=K.w;
  #define S(o) T.sample(lin,uv+d*(o)).rgb
  float3 a=S(float2(-2,2)),b=S(float2(0,2)),c=S(float2(2,2)),dd=S(float2(-2,0)),e=S(float2(0,0)),f=S(float2(2,0)),g=S(float2(-2,-2)),h=S(float2(0,-2)),i=S(float2(2,-2));
  float3 j=S(float2(-1,1)),k=S(float2(1,1)),l=S(float2(-1,-1)),m=S(float2(1,-1));
  float3 r;
  if(first>0.5){
    float3 g0=(a+b+dd+e)*0.25, g1=(b+c+e+f)*0.25, g2=(dd+e+g+h)*0.25, g3=(e+f+h+i)*0.25, g4=(j+k+l+m)*0.25;
    r=g4*0.5*kar(g4)+g0*0.125*kar(g0)+g1*0.125*kar(g1)+g2*0.125*kar(g2)+g3*0.125*kar(g3);
    r/=(0.5*kar(g4)+0.125*(kar(g0)+kar(g1)+kar(g2)+kar(g3)));
    float lum=max(r.r,max(r.g,r.b)); r*=sr(thr,thr+0.9,lum);
  } else r=e*0.125+(a+c+g+i)*0.03125+(b+dd+f+h)*0.0625+(j+k+l+m)*0.125;
  return float4(r,1.0); }
fragment float4 up_fs(FS in [[stage_in]], texture2d<float> T [[texture(0)]], constant float4& K [[buffer(1)]]){
  float2 uv=in.tuv, d=K.xy*1.15; float3 r=T.sample(lin,uv).rgb*4.0;
  r+=T.sample(lin,uv+d*float2(-1,0)).rgb*2.0+T.sample(lin,uv+d*float2(1,0)).rgb*2.0+T.sample(lin,uv+d*float2(0,-1)).rgb*2.0+T.sample(lin,uv+d*float2(0,1)).rgb*2.0;
  r+=T.sample(lin,uv+d*float2(-1,-1)).rgb+T.sample(lin,uv+d*float2(1,-1)).rgb+T.sample(lin,uv+d*float2(-1,1)).rgb+T.sample(lin,uv+d*float2(1,1)).rgb;
  return float4(r/16.0*K.z,1.0); }
inline float h12(float2 p){ float3 p3=fract(float3(p.xyx)*0.1031); p3+=dot(p3,p3.yzx+33.33); return fract((p3.x+p3.y)*p3.z); }
inline float3 aces(float3 x){ return clamp((x*(2.51*x+0.03))/(x*(2.43*x+0.59)+0.14),0.0,1.0); }
// K0 = bloom expo grain scan, K1 = time dpr px2.x px2.y
fragment float4 comp_fs(FS in [[stage_in]], texture2d<float> sc [[texture(0)]], texture2d<float> b0 [[texture(1)]], texture2d<float> b1 [[texture(2)]], constant float4* K [[buffer(1)]]){
  float2 uv=in.tuv; float2 cc=in.uv-0.5; float r2=dot(cc,cc);
  float2 ca=cc*(0.0005+0.0022*r2); ca.y=-ca.y;
  float3 s=float3(sc.sample(lin,uv+ca).r,sc.sample(lin,uv).g,sc.sample(lin,uv-ca).b);
  float3 b=b0.sample(lin,uv).rgb;
  float3 st=float3(0.0); for(int i=-10;i<=10;i++){ float w=exp(-float(i*i)/26.0); st+=b1.sample(lin,uv+float2(float(i)*K[1].z*2.2,0.0)).rgb*w; } st*=0.09;
  float3 c=s+b*K[0].x+st*float3(0.55,0.8,1.2)*0.6;
  c*=K[0].y;
  float vig=sr(0.95,0.18,r2*1.9); c*=mix(0.42,1.0,vig);
  float3 t=aces(c);
  t=pow(max(t,float3(0.0)),float3(1.0/2.15));
  float py=in.pos.y/K[1].y;
  float scan=0.5+0.5*cos(py*6.2831853/3.0);
  t*=1.0-K[0].w*0.075*scan;
  float bar=exp(-sq((fract(in.uv.y*1.0+K[1].x*0.045)-0.5)*9.0)); t*=1.0+K[0].w*0.028*bar;
  t+=(h12(in.pos.xy+fract(K[1].x)*173.0)-0.5)*K[0].z;
  t+=float3(0.002,0.004,0.009);
  return float4(t,1.0); }
"""#
}

/// The shader source the renderer compiles, for the launch prewarm (HeroPrewarm).
public enum VitalsPrewarm { public static var librarySource: String { VitalsShaders.source } }
