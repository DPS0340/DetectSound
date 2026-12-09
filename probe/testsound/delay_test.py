# Plays the test sounds for the time from a sound to its alert, with a quiet
# time before each sound, and writes the time of each sound.
# The app runs with -costTest YES and writes one "alert" line per alert.
# The sounds come from make_alert_sounds.py.
# Use: python3 delay_test.py <marks file> [rounds] [quiet s]
import os, subprocess, sys, time

folder = os.path.dirname(os.path.abspath(__file__))
marks = sys.argv[1]
rounds = int(sys.argv[2]) if len(sys.argv) > 2 else 5
quiet = float(sys.argv[3]) if len(sys.argv) > 3 else 14
with open(marks, "a") as out:
    for number in range(rounds):
        for name in ("burst-2s.wav", "siren-8s.wav"):
            time.sleep(quiet)
            start = time.time()
            subprocess.run(["afplay", os.path.join(folder, name)], check=True)
            out.write("round %d %s start %.3f end %.3f\n" % (number + 1, name, start, time.time()))
            out.flush()
