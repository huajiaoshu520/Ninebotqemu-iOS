#!/usr/bin/env python3
import shlex,subprocess,sys,json,os,shutil,re
from pathlib import Path
root=Path(__file__).resolve().parent
os.chdir(root/'host')
def run(*args):return subprocess.check_output(args,text=True).strip()
mode=sys.argv[1]
sim=mode=='sim'
platform='iphonesimulator' if sim else 'iphoneos'
target='arm64-apple-ios17.0'+('-simulator' if sim else '')
sdk=run('xcrun','--sdk',platform,'--show-sdk-path')
cc=run('xcrun','--sdk',platform,'--find','clang')
dst=root/'Build'/mode
dst.mkdir(parents=True,exist_ok=True)
dep=root/'deps'/mode
overlay=root/'Native/overlay'
(overlay/'qemu').mkdir(parents=True,exist_ok=True)
def update(f,body):
 if not f.exists() or f.read_text()!=body:f.write_text(body)
osdep=(root/'QEMU-src/include/qemu/osdep.h').read_text().replace('#ifdef __APPLE__\nstatic inline void qemu_thread_jit_execute','#if defined(__APPLE__) && !defined(CONFIG_TCG_INTERPRETER)\nstatic inline void qemu_thread_jit_execute')
update(overlay/'qemu/osdep.h',osdep)
link=shlex.split(run('ninja','-t','commands','qemu-system-arm-unsigned').splitlines()[-1])
objects=[t for t in link if t.endswith('.o')]
archives={lib:shlex.split(run('ninja','-t','commands',lib).splitlines()[-1]) for lib in link if lib.endswith('.a')}
for lib in archives:archives[lib]=[t for t in archives[lib] if t.endswith('.o')]
db={e['output']:e for e in json.load(open('compile_commands.json'))}
lines=['rule cc','  command = $flags -MD -MF $out.d -c $in -o $out','  depfile = $out.d','  deps = gcc','  description = CC $in','rule ar','  command = rm -f $out && /usr/bin/ar rcs $out $in','  description = AR $out']
common=[cc,'-ffile-prefix-map='+str(root)+'=.','-target',target,'-isysroot',sdk,'-w','-O2','-fvisibility=hidden','-fno-common','-fPIC','-fno-strict-aliasing','-fwrapv','-ffunction-sections','-fdata-sections','-I'+str(overlay),'-iquote',str(overlay),'-I'+str(dep/'include'),'-I'+str(dep/'include/glib-2.0'),'-I'+str(dep/'lib/glib-2.0/include'),'-I'+str(dep/'include/pixman-1')]
def build(k):
 e=db[k];cmd=shlex.split(e['command'])
 flags=common[:]
 if not 'libfdt' in k:flags+=['-include',str(overlay/'ios.h')]
 for t in cmd[1:cmd.index('-MD')]:
  if t.startswith(('-I/opt/','-I/Library/','-W','-O','-f','-g','-march')):continue
  flags.append(t)
 src=e['file']
 replacement=root/'Native'/Path(src).name
 if replacement.exists():
  flags+=['-I' if src.endswith('tcg/translate.c') else '-iquote',str(Path(src).parent.resolve()),'-iquote',str(root/'Native')]
  src=str(replacement)
 lines.append(f'build {dst/k}: cc {src}')
 lines.append('  flags = '+shlex.join(flags).replace('$','$$'))
for k in objects+[v for ls in archives.values() for v in ls]:build(k)
for name,ls in list(archives.items())+[('libTFT.a',objects)]:
 lines.append(f'build {dst/name}: ar '+' '.join(str(dst/k) for k in ls))
lines+=['default '+str(dst/'libTFT.a')+' '+' '.join(str(dst/k) for k in archives)]
print('target',target,'objs',len(objects),{k:len(v) for k,v in archives.items()},flush=True)
update(dst/'build.ninja','builddir = '+str(dst)+'\n'+'\n'.join(lines)+'\n')
subprocess.run(['ninja','-k','32','-j','8','-f',dst/'build.ninja'],check=True)
