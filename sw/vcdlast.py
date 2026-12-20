#!/usr/bin/env python3
"""Print selected signals at the last timesteps of a SymbiYosys VCD counterexample. usage: vcdlast.py file.vcd sig,sig,... [n]"""
import sys
f=open(sys.argv[1]).read().split('\n'); want=sys.argv[2].split(','); n=int(sys.argv[3]) if len(sys.argv)>3 else 2
ids={};scope=[]
for l in f:
    if l.startswith('$scope'): scope.append(l.split()[2])
    elif l.startswith('$upscope'): scope.pop()
    elif l.startswith('$var'):
        p=l.split(); ids.setdefault(p[3],[]).append('.'.join(scope)+'.'+p[4])
vals={};times=[];t=None
for l in f:
    if l.startswith('#'):
        if t is not None: times.append((t,dict(vals)))
        t=int(l[1:])
    elif l and l[0] in '01xz' and len(l)>1: vals[l[1:]]=l[0]
    elif l.startswith('b'):
        v,i=l[1:].split(); vals[i]=v
times.append((t,dict(vals)))
def get(s,name):
    for i,lst in ids.items():
        for x in lst:
            if x.endswith('.'+name) and i in s: return s[i]
    return '?'
for t,s in times[-n:]: print(t,{w:get(s,w) for w in want})
