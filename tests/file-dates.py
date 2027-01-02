"""Set nanoseconds exactly. JavaScript utimes uses floating-point seconds."""

import os
import random
import sys
from pathlib import Path

directory = Path(sys.argv[1])
seconds = [-2147483000, -12345, -2, -1, 0, 1, 2, 12345, 1735116390, 2147483647, 4123456789]
fractions = [0, 500000, 1000000, 33000000, 499500000, 915000000, 1000000000]
# At modern epoch times one binary64 step is about 244 ns. Probe either
# side of half a step to catch carries into the next millisecond.
offsets = [-500, -256, -129, -128, -127, -123, -122, -121, -1,
           0, 1, 121, 122, 123, 127, 128, 129, 256, 500]
samples = {s * 10**9 + f + d for s in seconds for f in fractions for d in offsets}
rng = random.Random(522245)
samples.update(rng.randrange(-2147480000 * 10**9, 4133980800 * 10**9) for _ in range(512))

for index, ns in enumerate(sorted(samples)):
    path = directory / str(index)
    path.touch()
    os.utime(path, ns=(ns, ns))
    if path.stat().st_mtime_ns != ns:
        raise RuntimeError(f"Temporary filesystem could not preserve timestamp {ns}")

print(len(samples))
