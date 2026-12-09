# DetectSound

[English](README.md) | 한국어

DetectSound는 iPhone과 Apple Watch에서 동작하는 앱입니다. 청각장애인과 난청인에게 소리가 온 방향을 보여 줍니다.

iPhone의 마이크 두 개는 소리와 폰의 긴 축 사이의 각도를 알려 줍니다. 그러나 소리가 축의 어느 쪽에서 왔는지는 알려 주지 못합니다. 손목의 Apple Watch는 축 위에 있지 않은 세 번째 마이크이므로, 어느 쪽인지 알려 줄 수 있습니다. 앱은 방 안의 소리만으로 시계의 위치와 두 기기의 시계 차이를 찾습니다. 어떤 기기도 신호를 재생하지 않고, 사용자가 할 설정도 없습니다.

이것은 연구용 소프트웨어입니다. 이 방법은 모의실험에서 동작합니다. 실제 기기에서는 아직 정확하지 않고, 통제된 실험은 아직 없습니다. 한계는 논문에 적혀 있습니다.

## 논문

프리프린트는 [`paper/detectsound-preprint-v4.pdf`](paper/detectsound-preprint-v4.pdf)에 있습니다. 이전 제목과 구성의 3판은 [`paper/detectsound-preprint-v3.pdf`](paper/detectsound-preprint-v3.pdf)에 있습니다. LaTeX 소스는 같은 폴더에 있습니다. 논문의 참고문헌은 [`paper/references.bib`](paper/references.bib)에 있습니다. 40개 항목이 들어 있는 BibTeX 파일입니다. Tectonic은 PDF를 만들 때 이 파일을 읽습니다. 이 논문은 동료 심사를 받지 않았습니다. 파란 메모와 "TBD" 칸은 아직 하지 않은 작업을 표시합니다.

PDF를 만들려면 [Tectonic](https://tectonic-typesetting.github.io)을 설치하고, `paper` 폴더에서 다음 명령을 실행합니다.

```bash
tectonic detectsound-preprint-v4.tex
```

## 폴더

| 폴더 | 내용 |
|---|---|
| `DetectSoundPhone` | iPhone 앱 |
| `DetectSoundWatch` | Apple Watch 앱 |
| `Shared` | 두 앱과 모의실험이 함께 쓰는 코드: 시계 위치 추정기, 음원 추적기, 스테레오 각도, 기기 사이의 연결 |
| `Config` | Info.plist 파일과 entitlements |
| `probe` | 모의실험 프로그램, 녹음을 다시 재생하는 도구, 저장된 출력 |
| `recordings` | 기기 녹음의 로그와 표. 원본 소리 파일은 저장소에 없습니다. |
| `paper` | 프리프린트 |
| `screenshots` | 앱의 화면 사진 |

## 앱 빌드

iOS 26과 watchOS 26의 SDK가 있는 Xcode를 설치한 Mac, iOS 26 이상의 iPhone, watchOS 26 이상의 Apple Watch가 필요합니다. 논문에서는 iPhone 16 Pro와 Apple Watch Series 7을 사용했습니다.

1. Xcode에서 `DetectSound.xcodeproj`를 엽니다.
2. 각 타깃의 서명 설정에서 자신의 개발 팀을 선택합니다.
3. `DetectSound` scheme을 선택하고 iPhone에서 실행합니다.
4. `DetectSoundWatch` scheme을 선택하고 시계에서 실행합니다.

시뮬레이터에는 스테레오 마이크와 짝이 되는 시계의 마이크가 없으므로, 실제 기기를 사용합니다.

## 모의실험 실행

모의실험은 Swift로 쓴 명령줄 프로그램입니다. 저장소의 맨 위 폴더에서 명령을 실행합니다.

자기 보정(시계의 위치와 시계 차이), 논문의 경우 A ~ X와 L1 ~ L5:

```bash
swiftc -O Shared/SelfCalibration.swift Shared/SourceTracks.swift Shared/StereoBearing.swift Shared/PairMath.swift Shared/FrontBack.swift Shared/LowPass.swift Shared/StereoBackground.swift probe/selfcal/main.swift probe/selfcal/legs.swift probe/selfcal/usual.swift -o selfcal
```

```bash
./selfcal C
```

```bash
./selfcal legs L1
```

시계 없이 폰을 돌리는 경우:

```bash
swiftc -O Shared/SourceTracks.swift Shared/StereoBearing.swift Shared/PairMath.swift Shared/FrontBack.swift Shared/LowPass.swift Shared/StereoBackground.swift probe/turn/main.swift probe/turn/sim.swift -o turn
```

환경 변수로 실행의 값 하나를 바꿉니다. 예를 들어 `STEREO=50 ./selfcal C`는 스테레오 시간의 잡음을 50마이크로초로 정합니다. 저장된 출력 파일에서 각 블록의 첫 줄이 그 블록의 명령입니다.

논문이 사용한 출력은 `probe/selfcal`과 `probe/turn`에 있습니다.

- `probe/selfcal/result-2026-12-08-baseline-0.126.txt`: 모든 기본 경우
- `probe/selfcal/sensitivity-result-2026-12-08-baseline-0.126.txt`: 민감도 표
- `probe/selfcal/spread-experiment-2026-12-08.txt`: 틀린 확신의 원인에 대한 시험
- `probe/turn/sensitivity-result-2026-12-08.txt`: 폰의 회전

## 저자

이지호(Jiho Lee), 전광일(Gwangil Jeon). 한국공학대학교(Tech University of Korea) 컴퓨터공학부. 이 연구는 학교의 Computer Application Design 수업의 프로젝트로 시작했습니다.

Anthropic의 AI 모델 Claude가 소프트웨어의 일부, 모의실험 프로그램, 논문의 초안을 작성했습니다. 내용에 대한 책임은 저자에게 있습니다.

## 인용

이 코드나 논문을 사용하면 프리프린트를 인용해 주십시오. 같은 정보가 [`CITATION.cff`](CITATION.cff)에도 있습니다. GitHub의 "Cite this repository" 버튼이 이 파일을 읽습니다. 이 파일은 이 연구를 인용할 때 쓰는 것입니다. 논문이 인용한 문헌을 담은 `paper/references.bib`와는 다른 파일입니다. 저자 목록은 아직 확정되지 않았습니다.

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

## 라이선스

코드는 MIT 라이선스를 따릅니다. [`LICENSE`](LICENSE)를 보십시오. `paper` 폴더의 논문은 MIT 라이선스의 대상이 아닙니다. 논문에 대한 모든 권리는 저자에게 있습니다.
