// Studio space matches Blender: metres, +Z up, +Y toward the wall.
// Colors below are display-referred to match the encoded Cycles film.
export const vertex = `
attribute float surface;
varying vec3 point, direction, front;
flat varying int kind;
uniform mat4 original;
void main() {
  point = position;
  direction = normal;
  kind = int(surface);
  vec4 q = original * vec4(point, 1.);
  front = vec3(q.xy * .5 + .5 * q.w, q.w);
  gl_Position = projectionMatrix * viewMatrix * vec4(point, 1.);
}`;

// Cache surface type and view depth (in metres) at the original camera.
// Pack depth into two channels to avoid requiring float render targets.
export const visibility = `
varying vec3 direction, front;
flat varying int kind;
void main() {
  if (kind == 5 && (direction.y < .99 || gl_FrontFacing)) discard;
  float depth = floor(front.z * 8192. + .5);
  gl_FragColor = vec4(floor(depth / 256.), mod(depth, 256.), float(kind), 255.) / 255.;
}`;

export const fragment = `
varying vec3 point, direction, front;
flat varying int kind;
uniform sampler2D movie, bounce, visibleSurface, desktop;
uniform float timeRow, lit, progress, poster;

float hash(vec2 p) {
  vec3 q = fract(vec3(p.xyx)*.1031);
  q += dot(q,q.yzx+33.33);
  return fract((q.x+q.y)*q.z);
}
vec3 sampleLED(float index) {
  return texture2D(bounce,vec2((index+.5)/108.,timeRow)).rgb * lit;
}
vec3 movieAt(vec2 uv) {
  return texture2D(movie, vec2(uv.x, mix((uv.y + lit)*.5,uv.y,poster))).rgb;
}
// Soft wall spill from four independently sampled sides of the physical strip.
vec3 plaster() {
  vec2 p = point.xz - vec2(0.,.24);
  vec2 a = clamp((p/vec2(.584,.312) + .5),0.,1.);
  float x = 35.*a.x, y = 19.*(1.-a.y);
  vec2 corner = max(abs(p) - vec2(.292,.156),0.);
  float falloff = exp(-dot(corner,corner)*90.);
  vec3 edge = sampleLED(x)*exp(-abs(p.y-.156)*8.)
            + sampleLED(54.+35.-x)*exp(-abs(p.y+.156)*9.)
            + sampleLED(35.+y)*exp(-abs(p.x-.292)*10.)
            + sampleLED(mod(108.-y,108.))*exp(-abs(p.x+.292)*10.);
  vec3 base = vec3(.105,.114,.135) + vec3(.09,.048,.024)*smoothstep(.0,.8,p.x);
  // Let the unlit ends of the six-metre wall meet the room background.
  vec3 room = vec3(6.,11.,20.)/255.;
  return mix(base,room,smoothstep(1.1,3.,abs(p.x))) + (1.-exp(-1.32*edge*falloff));
}
vec3 timber() {
  vec2 q = point.xy;
  // The orthographic bake ends where the plaster intersects the tabletop.
  vec2 grain = vec2(q.x,min(q.y,.107));
  vec3 wood = texture2D(desktop,(grain+vec2(.21,.293))/vec2(2.3,.92)+.5).rgb;
  wood *= 1.-.38*smoothstep(.22,.48,abs(q.x));
  vec3 light = sampleLED(71.5-60.*clamp(q.x,-.29,.29));
  float spill = exp(-10.*max(abs(q.x)-.27,0.)-9.*max(.095-q.y,0.));
  return wood + light*vec3(.34,.40,.45)*spill;
}
void main() {
  // The original film contains two synchronized exposures, stacked vertically.
  // The LCD always samples the film, even at grazing angles.
  vec2 uv = front.xy/front.z;
  if (kind == 6) {
    gl_FragColor = vec4(movieAt(clamp(uv,vec2(.444,.331),vec2(.889,.831))),1.);
    return;
  }
  vec3 n = normalize(direction);
  vec3 eye = normalize(cameraPosition-point);
  vec3 r = reflect(-eye,n);
  float rim = pow(1.-abs(clamp(dot(n,eye),-1.,1.)),3.);
  float up = max(n.z,0.);
  float fill = .42+.5*up+.22*max(dot(n,normalize(vec3(.8,-.4,.4))),0.);
  float spec = pow(max(dot(r,normalize(vec3(.64,-.42,.65))),0.),14.);
  float cool = pow(max(dot(r,normalize(vec3(-.72,.46,.54))),0.),10.);
  vec3 c = vec3(0.);
  if (kind == 5) {
    // Use the back plane of the plaster slab, flush with the rear desk edge.
    // The camera turns away before crossing it. Never draw the reverse side.
    if (direction.y < .99 || gl_FrontFacing) discard;
    c = plaster();
    // Extend the front wall into regions previously hidden behind the monitor.
    vec2 gap = abs(uv-vec2(.6667,.58))-vec2(.232,.267);
    float exposed = smoothstep(.001,.048,max(gap.x,gap.y));
    exposed *= smoothstep(.30,.348,uv.y);
    exposed *= 1.-smoothstep(.93,1.,uv.y);
    exposed *= smoothstep(0.,.065,min(uv.x,1.-uv.x));
    c = mix(c, movieAt(clamp(uv,.001,.999)), exposed);
  } else if (kind == 4) {
    c = timber();
  } else if (kind == 0) {
    vec3 base = mix(vec3(.46,.456,.47),vec3(.1,.22,.235),smoothstep(.1,.75,n.y));
    c = base*(.63+.54*up) + vec3(.46,.32,.21)*spec + vec3(.26,.39,.45)*cool;
    c += vec3(.09,.048,.03)*max(n.x,0.) + .16*rim;
    c *= .72+.28*smoothstep(-.4,.4,point.x+point.z*.5);
    c += vec3(.19,.28,.31)*smoothstep(.5,.96,n.y)*exp(-9.*abs(point.z-.34)-2.*abs(point.x));
    c += vec3(.18,.21,.23)*pow(max(dot(r,normalize(vec3(.68,.33,-.57))),0.),14.);
    // Nearest point on the lower rail, running from LED 54 to 89 at 60 LEDs/m.
    // Both the emitter and the receiving face must point into the gap.
    vec3 toRail = vec3(0., .00346-point.y, .08468-point.z);
    float distanceToRail = length(toRail);
    vec3 incoming = toRail / max(distanceToRail,.0001);
    float emission = max(dot(-incoming, vec3(0.,.98480775,-.17364818)),0.);
    float incidence = max(dot(n,incoming),0.);
    float reach = (1.-smoothstep(.03,.145,distanceToRail))*(1.-smoothstep(.09,.12,abs(point.x)));
    c += .6*sampleLED(71.5-60.*point.x)*emission*incidence*reach;
    c *= .7+.3*smoothstep(0.,.02,point.z);
  } else if (kind == 1 || kind == 2 || kind == 13) {
    c = vec3(.038,.046,.054)*(kind==2 ? 2.45 : .85)+.055*spec+.068*rim;
  } else if (kind == 3 || kind == 9) {
    c = vec3(.72,.71,.70)*fill+.17*spec+.1*rim;
  } else if (kind == 7) {
    c = vec3(1.);
  } else if (kind == 8) {
    c = vec3(.135);
  } else if (kind == 10 || kind == 11) {
    c = vec3(.115,.098,.091)*fill + vec3(.38,.25,.16)*spec + vec3(.34,.45,.6)*cool + .14*rim;
    if (kind == 11) c *= vec3(.64,.36,.15);
  } else if (kind == 12) {
    c = vec3(.57,.67,.67)*(.62+.23*up+.08*rim);
  } else if (kind == 14) {
    c = vec3(.69,.39,.13)*(.65+.38*up+spec+cool);
  } else if (kind == 15) {
    c = vec3(.42,.48,.5)*(.6+up+spec+cool);
  } else {
    c = vec3(.35,.235,.12);
  }
  // Project the changing Cycles radiance onto the corresponding surfaces.
  // View-dependent highlights become less reliable at oblique angles.
  vec3 hit = floor(texture2D(visibleSurface,uv).rgb * 255. + .5);
  float depth = dot(hit.rg, vec2(256.,1.)) / 8192.;
  if (kind != 4 && kind != 5 && hit.b == float(kind) && abs(front.z - depth) < .009) {
    vec3 originalEye = normalize(vec3(0.,-2.14,.528) - point);
    float alignment = dot(originalEye,eye);
    float weight = smoothstep(.60,.99,alignment);
    // Never carry the frontal reflection around to the back of the stand.
    weight *= smoothstep(.0,.08,dot(n,originalEye));
    vec2 edge = min(uv, 1.-uv);
    weight *= smoothstep(0.,.012,min(edge.x,edge.y));
    c = mix(c, movieAt(clamp(uv,.001,.999)), weight);
  }
  // Dim distant desk accessories as the camera moves close to the housing.
  float macro = smoothstep(.66,.93,progress);
  c *= 1.-.52*macro*smoothstep(.04,.14,-point.y);
  float grain = hash(gl_FragCoord.xy)-.5;
  gl_FragColor=vec4(c+grain*.013,1.);
}`;

// Each aperture is a small disk on the panel, surrounded by a soft light halo.
// The normal faces out of the tilted rear housing. Depth testing hides the far rail.
export const ledVertex = `
attribute vec3 center;
attribute float pixel;
varying vec2 local;
varying vec3 power;
uniform sampler2D leds;
uniform float timeRow;
void main(){
  vec3 back = vec3(0.,.98480775,-.17364818);
  vec3 vertical = vec3(0.,.17364818,.98480775);
  vec3 pos = center + position.x*vec3(1,0,0) + position.y*vertical + back*.00012;
  local=position.xy/.002;
  vec3 color=texture2D(leds,vec2((pixel+.5)/108.,timeRow)).rgb;
  float peak=max(max(color.r,color.g),color.b);
  power = pow(color/max(peak,.025),vec3(2.15)) * smoothstep(.0,.28,peak)*(.45+.8*peak);
  float facing = dot(normalize(cameraPosition-center),back);
  power *= smoothstep(.0,.075,facing);
  gl_Position=projectionMatrix*viewMatrix*vec4(pos,1.);
}`;
export const ledFragment = `
varying vec2 local;
varying vec3 power;
void main(){
  float d=length(local);
  float aa=clamp(fwidth(d),.03,.8);
  float core=1.-smoothstep(.96-aa,1.+aa,d);
  float glow=.6*exp(-.39*d*d)+.18*exp(-.08*d*d)+.045*exp(-.016*d*d);
  gl_FragColor=vec4(power*(1.28*core+glow),1.);
}`;

// Keep the film visible when the panel itself faces away. Use the same decoded
// texture as the LCD, including the same loop and pause state.
export const insetVertex = `
varying vec2 coord;
uniform float narrow;
void main(){
  coord = uv;
  float width = mix(.182,.234,narrow);
  vec2 size = vec2(width,width*1.125);
  vec2 anchor = vec2(.94,.84);
  vec2 origin = anchor - size;
  gl_Position = vec4((origin + (uv * 1.18 - .09)*size)*2.-1.,0.,1.);
}`;
export const insetFragment = `
uniform sampler2D movie;
uniform float progress, poster;
varying vec2 coord;
void main() {
  vec2 v = coord*1.18-.09;
  vec2 p = (v-.5)*vec2(1.,.5625);
  vec2 q = abs(p)-vec2(.466,.24725);
  float d = length(max(q,0.))+min(max(q.x,q.y),0.)-.034;
  float pixel = fwidth(d);
  float alpha = 1.-smoothstep(-pixel,pixel,d);
  float border = 1.-smoothstep(-2.*pixel,0.,d);
  vec2 frame = mix(vec2(.444,.331),vec2(.889,.831),v);
  vec3 c = texture2D(movie,vec2(frame.x,mix(.5+.5*frame.y,frame.y,poster))).rgb;
  vec3 tone = mix(vec3(.72,.76,.8),c,border);
  gl_FragColor = vec4(tone*alpha, (alpha+(1.-alpha)*.44*exp(-max(d,0.)*36.))*smoothstep(.55,.65,progress));
}`;
