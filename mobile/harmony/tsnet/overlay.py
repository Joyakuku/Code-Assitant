import pathlib as p,json,subprocess
r=p.Path(subprocess.check_output(['go','env','GOROOT'],text=True).strip())/'src/runtime'
o={}
for f in ['asm_arm64.s','tls_arm64.s','cgo/gcc_arm64.S','cgo/gcc_unix.c']:
 s=(r/f).read_text()
 if f=='asm_arm64.s':s=s.replace('#ifdef GOOS_android','#ifdef GOOS_linux')
 if f=='tls_arm64.s':
  for op in ['MOVD\t(R0)(R27), g','MOVD\tg, (R0)(R27)']:
   a=s.index('\tMRS_TPIDR_R0');b=s.index(op,a)+len(op)
   s=s[:a]+'''\tMOVD runtime·tls_g(SB), R0
 CBZ R0, nocgo
 MOVD.W R30, -16(RSP)
 CALL (R0)
 MOVD.P 16(RSP), R30
 '''+op.replace('(R0)(R27)','(R0)')+s[b:]
  s=s.replace('#ifdef TLSG_IS_VARIABLE','#ifdef GOOS_linux')
 if f.endswith('.S'):s+='''
.section .tbss,"awT",%nobits
.balign 8
slot:
.zero 8
.text
.globl bridgeSlot
.hidden bridgeSlot
bridgeSlot:
 stp x1,x30,[sp,#-16]!
 adrp x0,:tlsdesc:slot
 ldr x1,[x0,:tlsdesc_lo12:slot]
 add x0,x0,:tlsdesc_lo12:slot
 .tlsdesccall slot
 blr x1
 mrs x1,tpidr_el0
 add x0,x1,x0
 ldp x1,x30,[sp],#16
 ret
'''
 if f.endswith('.c'):s=s.replace('setg_gcc = setg;', 'extern void bridgeSlot(void); *tlsg = (void*)bridgeSlot; setg_gcc = setg;')
 d=p.Path(f.split('/')[-1]).resolve();d.write_text(s);o[str(r/f)]=str(d)
p.Path('overlay.json').write_text(json.dumps({'Replace':o}))
a=p.Path("asm_arm64.s")
a.write_text(a.read_text().replace('MOVD\tR0, _rt0_arm64_lib_argc', 'MOVD $1, R0\n MOVD $bridgeArgs<>(SB), R1\n MOVD\tR0, _rt0_arm64_lib_argc')+'''
DATA bridgeName<>+0(SB)/8, $"bridge"
GLOBL bridgeName<>(SB),RODATA,$8
DATA bridgeArgs<>+0(SB)/8, $bridgeName<>(SB)
GLOBL bridgeArgs<>(SB),NOPTR,$48
''')
