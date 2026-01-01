# SoundLift

[中文](README.zh.md)

SoundLift is a lightweight iOS voice lift / PA prototype that captures the microphone and plays it back through a processed audio chain with low-latency buffering controls.

## Features
- Live mic capture with AVAudioEngine
- High-pass EQ and gentle dynamics processing
- Feedback safety tools (warning + optional auto-reduce)
- Route change and interruption handling
- Simple SwiftUI interface

## Requirements
- iOS 17+
- Xcode 17+

## Build
1. Open `SoundLift.xcodeproj` in Xcode.
2. Select a signing team.
3. Build and run on device.

## Notes
- Microphone permission is required.
- Low-latency settings may need tuning per device.

## License
MIT. See `LICENSE`.
