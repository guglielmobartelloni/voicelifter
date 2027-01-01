<div align="center">
  <img src="App/Resources/VoiceLifter.png" width="144" height="144" alt="VoiceLifter app icon">
  <h1>VoiceLifter</h1>
  <p>A microphone mixer for macOS with real-time vocal processing.</p>
  <p><strong>macOS 13+</strong> · <strong>Apple Silicon</strong> · <strong>Audio Unit</strong></p>
  <p><a href="#build-and-install">Build and install</a> · <a href="#using-voicelifter">Using VoiceLifter</a> · <a href="#audio-path">Audio path</a></p>
</div>

VoiceLifter takes your physical microphone through a vocal compressor and an optional Audio Unit, then presents the processed signal as a microphone you can choose in Google Meet, Slack, and other apps.

## Using VoiceLifter

1. Open **VoiceLifter**, select your physical microphone, and grant microphone access when prompted.
2. Click **Start**. Adjust **Gate**, **Comp**, and **Gain** while watching the input, output, and gain reduction meters.
3. In your call or recording app, select **VoiceLifter** as the microphone.

Click the microphone icon in the macOS menu bar to monitor levels, adjust dynamics and Master, mute, bypass processing, or reopen the full mixer. Both views control the same audio route.

| Control | What it does |
| --- | --- |
| **Gate** | Attenuates quiet input below the threshold. Fully counterclockwise switches it off. |
| **Comp** | Increases compression as you turn it down from 0 to −36 dB. |
| **Gain** | Attenuates the dynamics output and lowers the peak ceiling. |
| **Link Comp / Gain** | Adjusts Comp and Gain together within their ranges. |
| **Audio Unit** | Loads one additional effect after the built-in dynamics. Select it before starting the route. |
| **Auto Level** | Boosts quiet speech toward −20 dBFS RMS, with up to 24 dB of gain and a −1 dBFS sample peak ceiling. Toggle it in the mixer or menu bar. |
| **Master / Mute** | Controls the level sent to the virtual microphone. |

## Build and install

You need an Apple Silicon Mac running macOS 13 or later and the Xcode Command Line Tools. The build uses system frameworks and has no package dependencies.

```sh
git clone https://github.com/guglielmobartelloni/voicelifter.git
cd voicelifter
make driver app
```

The build produces `build/VoiceLifter.app` and `build/VoiceLifter.driver` with ad hoc signatures. Close audio apps before installing. Restarting Core Audio briefly interrupts system audio.

**Upgrading from Processed Microphone?** Quit the old app and move `/Library/Audio/Plug-Ins/HAL/ProcessedMicrophone.driver` out of the HAL plug-in folder first. Both versions use the same device UID, so install only one copy. You can also move the old app out of Applications.

```sh
sudo ditto build/VoiceLifter.driver /Library/Audio/Plug-Ins/HAL/VoiceLifter.driver
sudo chown -R root:wheel /Library/Audio/Plug-Ins/HAL/VoiceLifter.driver
sudo killall coreaudiod
open build/VoiceLifter.app
```

You can copy `VoiceLifter.app` into Applications. To uninstall, stop the route, quit VoiceLifter, remove the driver bundle, and restart Core Audio.

```sh
sudo rm -rf /Library/Audio/Plug-Ins/HAL/VoiceLifter.driver
sudo killall coreaudiod
```

## Audio path

```text
Physical mic → Vocal dynamics → Optional Audio Unit → Auto Level → Master → VoiceLifter
```

The SwiftUI app runs an AVAudioEngine graph on a private Core Audio aggregate device. It aligns the virtual device to the physical microphone's sample rate when supported. With a USB interface, its hardware clock drives the aggregate and Core Audio compensates for drift on the virtual device. For other inputs, the virtual device supplies the clock. VoiceLifter requests a smaller buffer only when both devices are idle and the input isn't USB, preserving the buffer a DAW has already set.

The native HAL plug-in exposes stereo Float32 input and output at 44.1 or 48 kHz. VoiceLifter leaves the system's default audio devices and the physical microphone's sample rate alone.

The built-in dynamics use a stereo-linked detector, a soft knee, automatic makeup, and a lookahead limiter. The implementation was informed by the public [Waves Renaissance Vox guide](https://assets.wavescdn.com/pdf/plugins/renaissance-vox.pdf) and was developed independently.

| Stage | Fixed delay | At 48 kHz |
| --- | ---: | ---: |
| Vocal dynamics | 64 frames | 1.33 ms |
| Virtual loopback | 256 frames | 5.33 ms |

These figures cover individual stages. End-to-end latency also depends on device buffers, scheduling, and the optional Audio Unit. Long-session stability and third-party Audio Unit compatibility are still being evaluated.

## Development checks

```sh
make test test-vocal-offline test-driver test-bundle
```

The tests cover the loopback, built-in dynamics, offline Audio Unit rendering, direct HAL driver behavior, and the plug-in factory. With the driver installed and the mixer stopped, `make probe` measures the virtual device's loopback in isolation. On the test Mac at 44.1 kHz and 512-frame HAL callbacks, 22 of 22 markers were matched at a 256-frame offset.

The HAL plug-in adapts Apple's [Audio Server Driver Plug-in sample](https://docs-assets.developer.apple.com/published/430ad6501f6f/CreatingAnAudioServerDriverPlugIn.zip). Its license is included in [Driver/APPLE-LICENSE.txt](Driver/APPLE-LICENSE.txt) and in the built driver bundle.
