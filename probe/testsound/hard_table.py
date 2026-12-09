# Plays the noise of one test run on the hard table and writes the time of
# each part. One run is eight directions of the iPhone, 45 degrees apart.
# In each pause the user turns the iPhone to the next direction.
# Use: python3 hard_table.py <left|right> <label> [first pause s] [pause s] [directions]
# The noise files come from make_noise.py.
# The marks go to recordings/2026-12-09-hard-table/marks-<label>.txt:
# "direction <degrees> start <seconds since 1970> end <seconds since 1970>".
import os, subprocess, sys, time

side, label = sys.argv[1], sys.argv[2]
first = float(sys.argv[3]) if len(sys.argv) > 3 else 20
pause = float(sys.argv[4]) if len(sys.argv) > 4 else 12
count = int(sys.argv[5]) if len(sys.argv) > 5 else 8
here = os.path.dirname(os.path.abspath(__file__))
sound = os.path.join(here, "noise-%s-12s.wav" % side)
folder = os.path.join(here, "..", "..", "recordings", "2026-12-09-hard-table")
os.makedirs(folder, exist_ok=True)
with open(os.path.join(folder, "marks-%s.txt" % label), "w") as marks:
    marks.write("# speaker %s, started %s\n" % (side, time.strftime("%Y-%m-%d %H:%M:%S")))
    for index in range(count):
        time.sleep(first if index == 0 else pause)
        start = time.time()
        subprocess.run(["afplay", sound], check=True)
        marks.write("direction %d start %.3f end %.3f\n" % (index * 360 // count, start, time.time()))
        marks.flush()
