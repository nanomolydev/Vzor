"""GTCRN's streaming ONNX graph -> plain C (one step = one 16 ms frame).

Index-only ops (Transpose, Slice, Gather with constant indices, Concat, Pad, ScatterND) become
precomputed index maps: the op is run in numpy on the element numbers of its inputs. Reshape,
Squeeze and Unsqueeze share their input's buffer. The rest are small C kernels (gtcrn_kernels.h).
"""
import sys

import numpy as np
import onnx
from onnx import numpy_helper, shape_inference

src, out_path = sys.argv[1], sys.argv[2]
m = shape_inference.infer_shapes(onnx.load(src))
g = m.graph
init = {i.name: numpy_helper.to_array(i) for i in g.initializer}
shape = {}
for v in list(g.value_info) + list(g.input) + list(g.output):
    shape[v.name] = tuple(d.dim_value for d in v.type.tensor_type.shape.dim)
for k, v in init.items():
    shape[k] = tuple(v.shape)

def size(name):
    return int(np.prod(shape[name])) if shape[name] else 1

def attr(n, k, d=None):
    for a in n.attribute:
        if a.name == k:
            v = onnx.helper.get_attribute_value(a)
            return v.decode() if isinstance(v, bytes) else v
    return d

buf = {}        # tensor -> C expression of its buffer
decl = []       # C declarations
code = []       # C statements of the step
consts = []     # weights
nconst = [0]
alias = {}

def cname(prefix):
    nconst[0] += 1
    return '%s%d' % (prefix, nconst[0])

def weight(name):
    if name in buf:
        return buf[name]
    a = init[name].astype(np.float32).ravel()
    c = cname('w')
    consts.append('static const float %s[%d] = {%s};' % (c, max(1, a.size), ','.join('%.9g' % x for x in a) or '0'))
    buf[name] = c
    return c

def intarr(a):
    a = np.asarray(a, dtype=np.int64).ravel()
    c = cname('ix')
    t = 'int32_t' if a.max(initial=0) < 2 ** 31 else 'int64_t'
    consts.append('static const %s %s[%d] = {%s};' % (t, c, max(1, a.size), ','.join(str(int(x)) for x in a) or '0'))
    return c

def tensor(name):
    if name in alias:
        return tensor(alias[name])
    if name in init:
        return weight(name)
    if name not in buf:
        c = cname('t')
        decl.append('static float %s[%d];' % (c, max(1, size(name))))
        buf[name] = c
    return buf[name]

inputs = [i.name for i in g.input if i.name not in init]
outputs = [o.name for o in g.output]
for i in inputs:
    buf[i] = 'in_' + i.replace('-', '_')

def numbers(name, offset=0):
    return (np.arange(size(name), dtype=np.float64) + offset).reshape(shape[name])

def index_op(n, fn):
    """fn(list of numbered inputs) -> numbered output; numbers of input j are offset by base[j]."""
    srcs = [x for x in n.input if x and x not in init or (x in init and init[x].dtype == np.float32)]
    data_inputs = [x for x in n.input if x and (x not in init or init[x].dtype == np.float32)]
    base, off = {}, 0
    for x in data_inputs:
        base[x] = off
        off += size(x)
    res = fn({x: numbers(x, base[x]) for x in data_inputs}).ravel()
    o = tensor(n.output[0])
    res = np.where(np.isnan(res), -1, res).astype(np.int64)
    if len(data_inputs) == 1:
        x = data_inputs[0]
        if (res < 0).any():
            code.append('for (int i = 0; i < %d; i++) { int32_t s = %s[i]; %s[i] = s < 0 ? 0.f : %s[s]; }' % (res.size, intarr(res), o, tensor(x)))
        else:
            code.append('for (int i = 0; i < %d; i++) %s[i] = %s[%s[i]];' % (res.size, o, tensor(x), intarr(res)))
        return
    if (res < 0).any():
        code.append('memset(%s, 0, sizeof(float) * %d);' % (o, res.size))
    for x in data_inputs:
        sel = np.where((res >= base[x]) & (res < base[x] + size(x)))[0]
        if sel.size == 0:
            continue
        rel = res[sel] - base[x]
        # contiguous runs become memcpy
        if sel.size == size(x) and (np.diff(sel) == 1).all() and (np.diff(rel) == 1).all():
            code.append('memcpy(%s + %d, %s + %d, sizeof(float) * %d);' % (o, sel[0], tensor(x), rel[0], sel.size))
        else:
            code.append('for (int i = 0; i < %d; i++) %s[%s[i]] = %s[%s[i]];' % (sel.size, o, intarr(sel), tensor(x), intarr(rel)))

def strides(shp, out_nd):
    shp = (1,) * (out_nd - len(shp)) + tuple(shp)
    st, acc = [], 1
    for d in reversed(shp):
        st.append(0 if d == 1 else acc)
        acc *= d
    return list(reversed(st)), shp

OPS = {'Add': 0, 'Sub': 1, 'Mul': 2, 'Div': 3, 'PRelu': 4}

for n in g.node:
    op = n.op_type
    if op in ('Reshape', 'Squeeze', 'Unsqueeze'):
        alias[n.output[0]] = n.input[0]
        continue
    if op == 'Transpose':
        perm = attr(n, 'perm')
        index_op(n, lambda d, perm=perm: np.transpose(d[n.input[0]], perm))
    elif op == 'Slice':
        st, en = init[n.input[1]], init[n.input[2]]
        ax = init[n.input[3]] if len(n.input) > 3 else np.arange(len(st))
        sp = init[n.input[4]] if len(n.input) > 4 else np.ones(len(st), np.int64)
        def f(d, st=st, en=en, ax=ax, sp=sp, x=n.input[0]):
            a = d[x]
            sl = [slice(None)] * a.ndim
            for s, e, k, p in zip(st, en, ax, sp):
                sl[int(k)] = slice(int(s), int(min(e, 2 ** 31)) if e < 2 ** 62 else None, int(p))
            return a[tuple(sl)]
        index_op(n, f)
    elif op == 'Gather':
        idx = init[n.input[1]]
        index_op(n, lambda d, idx=idx, ax=attr(n, 'axis', 0), x=n.input[0]: np.take(d[x], idx, axis=ax))
    elif op == 'Concat':
        index_op(n, lambda d, ax=attr(n, 'axis'), xs=list(n.input): np.concatenate([d[x] for x in xs], axis=ax))
    elif op == 'Pad':
        pads = init[n.input[1]]
        k = len(pads) // 2
        def f(d, pads=pads, k=k, x=n.input[0]):
            return np.pad(d[x], [(int(pads[i]), int(pads[i + k])) for i in range(k)], constant_values=np.nan)
        assert attr(n, 'mode', 'constant') == 'constant'
        index_op(n, f)
    elif op == 'ScatterND':
        idx = init[n.input[1]]
        def f(d, idx=idx, x=n.input[0], u=n.input[2]):
            out = d[x].copy()
            ii = idx.reshape(-1, idx.shape[-1])
            uu = d[u].reshape(-1, *d[x].shape[idx.shape[-1]:])
            for r, ix in enumerate(ii):
                out[tuple(ix)] = uu[r]
            return out
        index_op(n, f)
    elif op in OPS:
        a, b = n.input
        o = n.output[0]
        nd = len(shape[o])
        sa, _ = strides(shape[a], nd)
        sb, _ = strides(shape[b], nd)
        code.append('k_binary(%d, %s, %s, %s, %s, %s, %s, %d);' % (OPS[op], tensor(a), intarr(sa), tensor(b), intarr(sb), tensor(o), intarr(shape[o]), nd))
    elif op in ('Sqrt', 'Sigmoid', 'Tanh'):
        code.append('k_unary(%d, %s, %s, %d);' % ({'Sqrt': 0, 'Sigmoid': 1, 'Tanh': 2}[op], tensor(n.input[0]), tensor(n.output[0]), size(n.output[0])))
    elif op == 'Pow':
        assert float(init[n.input[1]]) == 2.0
        code.append('k_unary(3, %s, %s, %d);' % (tensor(n.input[0]), tensor(n.output[0]), size(n.output[0])))
    elif op == 'ReduceMean':
        axes = [a % len(shape[n.input[0]]) for a in attr(n, 'axes')]
        r = len(axes)
        assert axes == list(range(len(shape[n.input[0]]) - r, len(shape[n.input[0]])))
        inner = int(np.prod(shape[n.input[0]][-r:]))
        code.append('k_mean(%s, %s, %d, %d);' % (tensor(n.input[0]), tensor(n.output[0]), size(n.output[0]), inner))
    elif op == 'MatMul':
        a, b = n.input
        assert b in init and init[b].ndim == 2, 'MatMul with a non-constant right side'
        K, N = init[b].shape
        rows = size(a) // K
        code.append('k_matmul(%s, %s, %s, %d, %d, %d);' % (tensor(a), weight(b), tensor(n.output[0]), rows, K, N))
    elif op == 'BatchNormalization':
        x, sc, bi, mu, var = n.input
        eps = attr(n, 'epsilon', 1e-5)
        s = init[sc] / np.sqrt(init[var] + eps)
        t = init[bi] - init[mu] * s
        C = shape[x][1]
        inner = size(x) // C
        cs, ct = cname('bn'), cname('bn')
        consts.append('static const float %s[%d] = {%s};' % (cs, C, ','.join('%.9g' % v for v in s)))
        consts.append('static const float %s[%d] = {%s};' % (ct, C, ','.join('%.9g' % v for v in t)))
        code.append('k_affine(%s, %s, %s, %s, %d, %d);' % (tensor(x), cs, ct, tensor(n.output[0]), C, inner))
    elif op in ('Conv', 'ConvTranspose'):
        x, w = n.input[0], n.input[1]
        b = n.input[2] if len(n.input) > 2 else None
        N_, C, H, W = shape[x]
        assert N_ == 1
        O, OH, OW = shape[n.output[0]][1:]
        kh, kw = attr(n, 'kernel_shape')
        dh, dw = attr(n, 'dilations', [1, 1])
        sh, sw = attr(n, 'strides', [1, 1])
        pt, pl, pb, pr = attr(n, 'pads', [0, 0, 0, 0])
        grp = attr(n, 'group', 1)
        assert not attr(n, 'output_padding') or not any(attr(n, 'output_padding'))
        fn = 'k_conv' if op == 'Conv' else 'k_convt'
        args = [tensor(x), C, H, W, weight(w), weight(b) if b else 'NULL', tensor(n.output[0]), O, OH, OW,
                kh, kw, dh, dw, sh, sw, pt, pl, grp]
        code.append('%s(%s);' % (fn, ', '.join(str(v) for v in args)))
    elif op == 'GRU':
        x, Wn, Rn, Bn = n.input[:4]
        h0 = n.input[5] if len(n.input) > 5 and n.input[5] else None
        assert attr(n, 'linear_before_reset') == 1
        H = attr(n, 'hidden_size')
        dirs = 2 if attr(n, 'direction', 'forward') == 'bidirectional' else 1
        T, Bt, I = shape[x]
        y = n.output[0] if n.output[0] else None
        yh = n.output[1] if len(n.output) > 1 and n.output[1] else None
        code.append('k_gru(%s, %d, %d, %d, %s, %s, %s, %s, %d, %d, %s, %s);' % (
            tensor(x), T, Bt, I, weight(Wn), weight(Rn), weight(Bn), tensor(h0) if h0 else 'NULL', H, dirs,
            tensor(y) if y else 'NULL', tensor(yh) if yh else 'NULL'))
    else:
        raise SystemExit('op not handled: ' + op)

sig = []
for i in inputs:
    sig.append('const float* in_%s' % i.replace('-', '_'))
for o in outputs:
    sig.append('float* out_%s' % o.replace('-', '_'))
copy_out = ['memcpy(out_%s, %s, sizeof(float) * %d);' % (o.replace('-', '_'), tensor(o), size(o)) for o in outputs]

with open(out_path, 'w') as f:
    f.write('// Generated by gen.py from GTCRN\'s streaming ONNX model (MIT, github.com/Xiaobin-Rong/gtcrn).\n')
    f.write('// Do not edit: run gen.py again.\n')
    f.write('#include <stdint.h>\n#include <string.h>\n#include "gtcrn_kernels.h"\n\n')
    f.write('\n'.join(consts) + '\n\n')
    f.write('\n'.join(decl) + '\n\n')
    f.write('/* Inputs: %s. Outputs: %s. */\n' % (', '.join('%s %s' % (i, list(shape[i])) for i in inputs), ', '.join('%s %s' % (o, list(shape[o])) for o in outputs)))
    f.write('void gtcrn_step(%s) {\n' % ', '.join(sig))
    for c in code:
        f.write('  ' + c + '\n')
    for c in copy_out:
        f.write('  ' + c + '\n')
    f.write('}\n')
print('nodes', len(g.node), 'statements', len(code), 'buffers', len(decl), 'consts', len(consts))
print('inputs', [(i, shape[i]) for i in inputs])
print('outputs', [(o, shape[o]) for o in outputs])
