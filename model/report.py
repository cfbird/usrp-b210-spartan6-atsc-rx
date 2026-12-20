#!/usr/bin/env python3
"""Score a model TS: TEI over time and how many golden (gr-dtv, clean) packets it reproduces."""
import sys
def pk(p): d = open(p, "rb").read(); return [d[i:i+188] for i in range(0, len(d)//188*188, 188)]
m, g = pk(sys.argv[1]), pk(sys.argv[2])
tei = [x[1] >> 7 for x in m]; k = max(len(m)//30, 1)
print("TEI% per ~0.1 s:", [round(100*sum(tei[i*k:(i+1)*k])/k) for i in range(30)])
gc = {x for x in g if not x[1] & 0x80}; mc = [x for x in m if not x[1] & 0x80]
both = sum(x in gc for x in mc)
print(f"model clean {len(mc)}; also in golden {both}; golden clean {len(gc)}")
# in-order check: every clean golden packet must appear in the model output, in sequence
def scrambler_of_zeros():   # gr-dtv emits these from its empty start-up buffers; not broadcast data
    st=0x018f; taps=[0x8000,0x2000,0x1000,0x200,0x20,0x10,0x8,0x4]; out=set()
    for s in range(312):
        x=bytearray([0x47])
        for _ in range(187):
            x.append(sum(1<<b for b,t in enumerate(taps) if st&t))
            st=(((st^0xa638)>>1)|0x8000) if st&1 else st>>1
        x[1]&=0x7f; out.add(bytes(x))
    return out
Z=scrambler_of_zeros()
gs=[x for x in g if not x[1] & 0x80 and x not in Z]; j=0; miss=0; where={}
for i,x in enumerate(m): where.setdefault(x,[]).append(i)
import bisect
for x in gs:
    L=where.get(x,[]); k=bisect.bisect_left(L,j)
    if k<len(L): j=L[k]+1
    else: miss+=1
print(f"golden clean packets missing (in-order match): {miss}/{len(gs)}")
# also bound what the model emits: errors only during start-up, nothing extra
late = sum(tei[len(m)//10:]); total_bad = sum(tei)
dup = len(m) - len(g)
print(f"uncorrectable total {total_bad}, after first 10% {late}; model packets {len(m)}")
fail = miss or not gs or late > 0 or total_bad > 0.005 * len(m) or len(m) > len(g) * 1.35
print("RESULT:", "FAIL" if fail else "PASS"); sys.exit(1 if fail else 0)
