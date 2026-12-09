# Makes the two noise files of the hard table test. The files are not in
# git, because each is 2.3 MB of random numbers.
# noise-left-12s.wav has sound in the left channel only, noise-right-12s.wav
# in the right channel only: 48 kHz, 16 bit, 12 s of white noise, largest
# value 0.25 of full scale, a fade of 50 ms at the start and at the end.
# Use: python3 make_noise.py [folder]   (default: the folder of this file)
import array, os, random, sys, wave

RATE, SECONDS, PEAK, FADE = 48000, 12, 0.25, 0.05
folder = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__))
count, fade = RATE * SECONDS, int(RATE * FADE)
for side in ("left", "right"):
    samples = array.array("h", [0]) * (2 * count)
    for index in range(count):
        gain = min(1.0, index / fade, (count - 1 - index) / fade)
        samples[2 * index + (0 if side == "left" else 1)] = int(random.uniform(-1, 1) * PEAK * gain * 32767)
    with wave.open(os.path.join(folder, "noise-%s-12s.wav" % side), "wb") as out:
        out.setnchannels(2)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(samples.tobytes())
