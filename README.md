# DetectSound

English | [한국어](README.ko.md)

DetectSound is an app for iPhone and Apple Watch. It shows people who are deaf or hard of hearing the direction of a sound.

The two microphones of the iPhone give the angle between a sound and the long axis of the phone. They do not give the side of that axis. The Apple Watch on the wrist is a third microphone that is not on the axis, so it can give the side. The app finds the place of the watch and the difference between the two clocks from the sounds of the room. No device plays a signal, and the user does no setup.

This is research software. The method works in simulation. On the devices it is not yet exact, and no controlled experiment exists yet. The paper states the limits.

## Paper

The preprint is in [`paper/detectsound-preprint-v4.pdf`](paper/detectsound-preprint-v4.pdf). Version 3, with the earlier title and structure, is in [`paper/detectsound-preprint-v3.pdf`](paper/detectsound-preprint-v3.pdf). The LaTeX source is next to it. The references of the paper are in [`paper/references.bib`](paper/references.bib), a BibTeX file with 40 entries. Tectonic reads this file when it builds the PDF. The paper is not peer reviewed. Blue notes and cells with "TBD" mark the work that is not done.

To build the PDF, install [Tectonic](https://tectonic-typesetting.github.io) and run this command in the `paper` folder:

```bash
tectonic detectsound-preprint-v4.tex
```

## Folders

| Folder | Contents |
|---|---|
| `DetectSoundPhone` | The iPhone app |
| `DetectSoundWatch` | The Apple Watch app |
| `Shared` | Code that the two apps and the simulations use: the estimator of the place of the watch, the source tracker, the stereo angle, and the link between the devices |
| `Config` | Info.plist files and entitlements |
| `probe` | Simulation programs and tools that replay recordings, with their saved outputs |
| `recordings` | Logs and tables of the recordings on the devices. The raw audio is not in the repository. |
| `paper` | The preprint |
| `screenshots` | Screenshots of the app |

## Build the app

You need a Mac with a version of Xcode that has the iOS 26 and watchOS 26 SDKs, an iPhone with iOS 26 or later, and an Apple Watch with watchOS 26 or later. The paper used an iPhone 16 Pro and an Apple Watch Series 7.

1. Open `DetectSound.xcodeproj` in Xcode.
2. In the signing settings of each target, select your own development team.
3. Select the `DetectSound` scheme, and run it on the iPhone.
4. Select the `DetectSoundWatch` scheme, and run it on the watch.

The Simulator does not have the stereo microphones or a paired watch microphone, so use real devices.

## Run the simulations

The simulations are command-line programs in Swift. Run the commands in the root folder of the repository.

Self-calibration (the place of the watch and the clock), cases A to X and L1 to L5 of the paper:

```bash
swiftc -O Shared/SelfCalibration.swift Shared/SourceTracks.swift Shared/StereoBearing.swift Shared/PairMath.swift Shared/FrontBack.swift Shared/LowPass.swift Shared/StereoBackground.swift probe/selfcal/main.swift probe/selfcal/legs.swift probe/selfcal/usual.swift -o selfcal
```

```bash
./selfcal C
```

```bash
./selfcal legs L1
```

A turn of the phone with no watch:

```bash
swiftc -O Shared/SourceTracks.swift Shared/StereoBearing.swift Shared/PairMath.swift Shared/FrontBack.swift Shared/LowPass.swift Shared/StereoBackground.swift probe/turn/main.swift probe/turn/sim.swift -o turn
```

Environment variables change one value of a run. For example, `STEREO=50 ./selfcal C` sets the noise of the stereo time to 50 microseconds. The first line of each block in the saved output files gives the command of that block.

The saved outputs that the paper uses are in `probe/selfcal` and `probe/turn`:

- `probe/selfcal/result-2026-12-08-baseline-0.126.txt`: all base cases
- `probe/selfcal/sensitivity-result-2026-12-08-baseline-0.126.txt`: the sensitivity tables
- `probe/selfcal/spread-experiment-2026-12-08.txt`: the trials on the cause of wrong sure places
- `probe/turn/sensitivity-result-2026-12-08.txt`: the turn of the phone

## Authors

Jiho Lee and Gwangil Jeon, Department of Computer Engineering, Tech University of Korea. The work started as a project in the Computer Application Design course of the university.

Claude, an AI model of Anthropic, wrote parts of the software, the simulation programs, and drafts of the paper. The authors are responsible for the content.

## Citation

If you use this code or the paper, cite the preprint. The same data is in [`CITATION.cff`](CITATION.cff), which GitHub reads for the "Cite this repository" button. This file is for a citation of this work. It is not the same as `paper/references.bib`, which holds the works that the paper cites. The list of authors is not final.

```bibtex
@misc{lee2026detectsound,
  author       = {Lee, Jiho and Jeon, Gwangil},
  title        = {A Phone and Watch Microphone Array Calibrated by Ambient Sound: What the Method Needs and What the Stereo Microphones of a Phone Give},
  year         = {2026},
  month        = dec,
  note         = {Preprint, not peer reviewed},
  howpublished = {\url{https://github.com/DPS0340/DetectSound}}
}
```

## License

The code is under the MIT License. See [`LICENSE`](LICENSE). The paper in the `paper` folder is not under the MIT License. All rights to the paper stay with its authors.
