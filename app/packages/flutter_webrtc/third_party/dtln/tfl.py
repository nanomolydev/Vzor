# minimal reader of a .tflite file (a flatbuffer): tensors and the list of steps
import struct,numpy as np
class F:
    def __init__(s,p): s.b=open(p,'rb').read(); s.root=s.u32(0)
    def u32(s,o): return struct.unpack_from('<I',s.b,o)[0]
    def i32(s,o): return struct.unpack_from('<i',s.b,o)[0]
    def f(s,t,k):
        v=t-s.i32(t); n=struct.unpack_from('<H',s.b,v)[0]; e=4+2*k
        o=struct.unpack_from('<H',s.b,v+e)[0] if e<n else 0; return t+o if o else 0
    def ref(s,o): return o+s.u32(o)
    def vec(s,t,k):
        o=s.f(t,k)
        if not o: return []
        v=s.ref(o); return [s.ref(v+4+4*i) for i in range(s.u32(v))]
    def ints(s,t,k):
        o=s.f(t,k)
        if not o: return []
        v=s.ref(o); return list(struct.unpack_from('<%di'%s.u32(v),s.b,v+4))
    def st(s,t,k):
        o=s.f(t,k); v=s.ref(o); return s.b[v+4:v+4+s.u32(v)].decode()
def load(p):
    F_=F(p); m=F_.root; codes=[]
    for c in F_.vec(m,1):
        a=F_.f(c,0); b=F_.f(c,3); codes.append(max(F_.b[a] if a else 0,F_.i32(b) if b else 0))
    bufs=F_.vec(m,4); g=F_.vec(m,2)[0]; T=[]
    for t in F_.vec(g,0):
        o=F_.f(t,1); ty=F_.b[o] if o else 0; bi=F_.f(t,2); bi=F_.u32(bi) if bi else 0; d=F_.f(bufs[bi],0); a=None; sh=F_.ints(t,0)
        if d:
            v=F_.ref(d); n=F_.u32(v); raw=F_.b[v+4:v+4+n]; dt={0:'<f4',1:'<f2',2:'<i4',4:'<i8',9:'i1',3:'u1'}.get(ty)
            if dt and n: a=np.frombuffer(raw,dt).reshape(sh)
        T.append((F_.st(t,3),sh,ty,a))
    O=[(codes[F_.u32(F_.f(o,0)) if F_.f(o,0) else 0],F_.ints(o,1),F_.ints(o,2)) for o in F_.vec(g,3)]
    return T,O,F_.ints(g,1),F_.ints(g,2)
if __name__=='__main__':
    import sys
    N={0:'ADD',2:'CONCAT',3:'CONV2D',9:'FC',14:'LOGISTIC',18:'MUL',22:'RESHAPE',28:'TANH',39:'TRANSPOSE',40:'MEAN',41:'SUB',42:'DIV',43:'SQUEEZE',45:'STRIDED',49:'SPLIT',70:'EXPAND',73:'LOG',75:'SQRT',76:'RSQRT',77:'SHAPE',83:'PACK',88:'UNPACK',92:'SQUARE',99:'SQDIFF',102:'SPLIT_V',114:'QUANT',6:'DEQUANT'}
    T,O,i,o=load(sys.argv[1]); print('in',[(k,T[k][0],T[k][1]) for k in i],'out',[(k,T[k][0],T[k][1]) for k in o])
    for c,a,b in O: print(N.get(c,c),' '.join('%d%s%s'%(k,T[k][1],('='+(str(T[k][3].ravel()[:4]) if T[k][3].size<9 else 'W')) if T[k][3] is not None else '') for k in a if k>=0),'->',b)
