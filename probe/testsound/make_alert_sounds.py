# Makes two test sounds for the test of the time from a sound to its alert
# (launch argument -costTest YES of the app). The files are not in git.
# siren-8s.wav: a tone that goes up and down between 650 and 1500 Hz.
# burst-2s.wav: white noise.
# Both start at full level in the first sample, so the start is clear.
# 48 kHz, 16 bit, 2 channels with the same sound, largest value 0.5.
# Use: python3 make_alert_sounds.py [folder]   (default: the folder of this file)
import array, math, os, random, sys, wave

RATE, PEAK = 48000, 0.5
folder = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__))


def save(name, values):
    samples = array.array("h")
    for value in values:
        number = int(value * PEAK * 32767)
        samples.append(number)
        samples.append(number)
    with wave.open(os.path.join(folder, name), "wb") as out:
        out.setnchannels(2)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(samples.tobytes())


def siren(seconds):
    # One cycle of the pitch is 4 s. Two more tones at 2 and 3 times the
    # pitch make the sound less pure, like a real siren.
    phase = 0.0
    for index in range(int(RATE * seconds)):
        time = index / RATE
        pitch = 1075 + 425 * math.sin(2 * math.pi * time / 4 - math.pi / 2)
        phase += 2 * math.pi * pitch / RATE
        yield (math.sin(phase) + 0.4 * math.sin(2 * phase) + 0.2 * math.sin(3 * phase)) / 1.6


save("siren-8s.wav", siren(8))
save("burst-2s.wav", (random.uniform(-1, 1) for _ in range(RATE * 2)))
