#!/usr/bin/env python3
"""Structural gates for the keyboard bar and list motion modules. Not device or UIKit runtime proof."""
import pathlib,re,struct,subprocess,sys,tempfile,unittest,os
ROOT=pathlib.Path(__file__).resolve().parents[1]
MODS={'keyboard-bar':('KeyboardBar.m','MirsaKeyboardBar'),'list-motion':('ListMotion.m','MirsaListMotion')}
def build(d):
 out=pathlib.Path(tempfile.mkdtemp())/'x.dylib'
 env=dict(os.environ,OUT=str(out));subprocess.run(['bash',str(ROOT/d/'build.sh')],check=True,env=env);return out.read_bytes()
class T(unittest.TestCase):
 def test_macho_and_lang(self):
  for d,(src,name) in MODS.items():
   blob=build(d);magic,cpu,_,kind,ncmds,size,_,_=struct.unpack_from('<8I',blob)
   self.assertEqual((magic,cpu,kind),(0xfeedfacf,0x100000c,6));off=32;loads=[];cmds=[]
   for _ in range(ncmds):
    c,l=struct.unpack_from('<II',blob,off);cmds.append(c)
    if c in(0xc,0xd):s=struct.unpack_from('<I',blob,off+8)[0];loads.append(blob[off+s:off+l].split(b'\0')[0].decode())
    off+=l
   self.assertIn(0x1d,cmds);self.assertIn('@rpath/%s.dylib'%name,loads)
   self.assertTrue(any('UIKit.framework' in x for x in loads))
   s=(ROOT/d/src).read_text()
   for m in re.finditer(r'@"(\w+)":@\[((?:@"(?:[^"\\]|\\.)*",?){5})\]',s):pass
   keys=re.findall(r'@"(\w+)":@\[@"',s);self.assertGreater(len(keys),10)
   for k in keys:
    row=re.search(r'@"%s":@\[((?:@"(?:[^"\\]|\\.)*",?)+)\]'%k,s).group(1)
    self.assertEqual(len(re.findall(r'@"(?:[^"\\]|\\.)*"',row)),5,k)
   for bad in ['NSSelectorFromString','performSelector:','NSClassFromString','NSLog(','NSURLSession','UIPasteboard generalPasteboard']:self.assertNotIn(bad,s)
 def test_list_motion_contract(self):
  s=(ROOT/'list-motion/ListMotion.m').read_text()
  for x in ['UIAccessibilityIsReduceMotionEnabled','MirsaAddonsLongCaptureWillBegin','isDragging','removeAnimationForKey','fillMode=kCAFillModeBackwards','LMMaxPerTick']:self.assertIn(x,s)
 def test_keyboard_contract(self):
  s=(ROOT/'keyboard-bar/KeyboardBar.m').read_text()
  for x in ['secureTextEntry','inputAccessoryView!=nil','rangeOfComposedCharacterSequence','canPerformAction','invalidate','KBValidEmoji']:self.assertIn(x,s)
if __name__=='__main__':unittest.main(verbosity=2)
