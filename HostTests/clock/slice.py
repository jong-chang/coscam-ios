"""Slice the exact A2ClockProjection struct text (file start .. line before '// These copies never grant capture authority') for host compile."""
import sys
s=open(sys.argv[1]).read();m='// These copies never grant capture authority.';assert s.count(m)==1
open(sys.argv[2],'x').write(s[:s.index(m)])
