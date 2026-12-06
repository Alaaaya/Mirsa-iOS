#include <assert.h>
#include <stdio.h>
#include "AppLockCore.h"
#include "LongShotCore.h"
#define S AL_NS_PER_SEC
int main(void){
  ALState s;
  // fresh launch locked, prompts
  al_init(&s,true,60); assert(s.locked); assert(al_did_become_active(&s,1*S));
  al_auth_started(&s); assert(!al_did_become_active(&s,2*S)); // no loop while sheet up
  al_will_resign(&s); al_auth_finished(&s,true); assert(!s.locked && al_cover_wanted(&s)); // resigned from sheet
  assert(!al_did_become_active(&s,3*S)); assert(!al_cover_wanted(&s)); // no relock after sheet
  // grace 60: 30s ok, 61s locks
  al_did_background(&s,100*S); assert(!al_did_become_active(&s,130*S));
  al_did_background(&s,200*S); assert(al_did_become_active(&s,261*S)); assert(s.locked);
  // cancel keeps lock, no auto loop, manual retry allowed
  al_auth_started(&s); al_auth_finished(&s,false); assert(s.locked && s.autoPromptSuppressed);
  assert(!al_did_become_active(&s,262*S)); assert(al_manual_retry(&s)); assert(al_cover_wanted(&s));
  // background clears suppression
  al_did_background(&s,300*S); assert(al_did_become_active(&s,301*S));
  // background interval while locked keeps first timestamp
  al_init(&s,true,300); al_auth_finished(&s,true); al_did_background(&s,10*S); assert(!al_did_become_active(&s,309*S));
  al_did_background(&s,400*S); assert(al_did_become_active(&s,700*S));
  // grace 0 and invalid grace
  al_init(&s,true,0); al_auth_finished(&s,true); al_did_background(&s,5*S); assert(al_did_become_active(&s,5*S+1));
  al_init(&s,true,7); assert(s.graceNs==0);
  // clock going backwards fails closed
  al_init(&s,true,300); al_auth_finished(&s,true); al_did_background(&s,50*S); assert(al_did_become_active(&s,40*S));
  // no passcode / unavailable fails open, no lock, no prompt
  al_init(&s,true,60); al_policy_result(&s,AL_POLICY_NO_PASSCODE); assert(!s.enabled&&!s.locked&&s.disabledReason==AL_POLICY_NO_PASSCODE);
  assert(!al_did_become_active(&s,1)); assert(!al_cover_wanted(&s));
  // config off
  al_init(&s,false,60); assert(!s.locked && !al_did_become_active(&s,1));
  // late-connecting scene sees cover wanted while locked
  al_init(&s,true,60); assert(al_cover_wanted(&s));
  // longshot plan: 2000pt content, 800 visible
  LSInput in={390,800,0,2000,0,0,1200,3}; LSPlan p=ls_plan(in);
  assert(p.valid&&p.frames==3&&p.offsets[0]==0&&p.offsets[1]==800&&p.offsets[2]==1200&&!p.truncated&&p.pixelW==1170&&p.pixelH==6000);
  // final frame overlaps earlier: canvas y of last frame = 1200 (not 1600)
  assert(ls_canvas_y(1200,0,0)==1200);
  // inset: adjTop 100, start at content 0 => first offset -100 (min)
  LSInput i2={390,700,0,1500,100,-100,900,2}; p=ls_plan(i2); assert(p.offsets[0]==-100&&p.offsets[1]==600&&p.offsets[2]==900&&p.frames==3);
  assert(ls_canvas_y(-100,100,0)==0);
  // current to end
  LSInput i3={390,800,1000,2000,0,0,1200,3}; p=ls_plan(i3); assert(p.offsets[0]==1000&&p.offsets[1]==1200&&p.frames==2);
  // height cap
  LSInput i4={390,800,0,100000,0,0,99200,1}; p=ls_plan(i4); assert(p.truncated&&p.heightPt<=LS_MAX_HEIGHT_PT&&p.frames<=LS_MAX_FRAMES);
  // pixel cap lowers scale first
  LSInput i5={430,900,0,20000,0,0,19100,3}; p=ls_plan(i5); assert(p.valid&&p.scale<3&&(uint64_t)p.pixelW*p.pixelH<=LS_MAX_PIXELS);
  // frame cap
  LSInput i6={100,10,0,5000,0,0,4990,1}; p=ls_plan(i6); assert(p.truncated&&p.frames==LS_MAX_FRAMES);
  // invalid inputs
  LSInput i7={390,800,5,5,0,0,10,3}; assert(!ls_plan(i7).valid);
  LSInput i8={390,800,0,NAN,0,0,10,3}; assert(!ls_plan(i8).valid);
  assert(ls_time_ok(1)&&!ls_time_ok(46)&&!ls_time_ok(-1));
  puts("core tests passed"); return 0; }
