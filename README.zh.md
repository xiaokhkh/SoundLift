# SoundLift

[English](README.md)

SoundLift 是一个轻量级的 iOS 语音扩声原型，采集麦克风并通过处理链路播放，同时提供低延迟缓冲控制。

## 功能
- AVAudioEngine 实时采集与回放
- 高通 EQ 与温和动态处理
- 反馈风险提示与可选自动降增益
- 路由变化与中断处理
- 简洁的 SwiftUI 界面

## 运行环境
- iOS 17+
- Xcode 17+

## 构建
1. 用 Xcode 打开 `SoundLift.xcodeproj`。
2. 选择签名团队。
3. 真机编译运行。

## 说明
- 需要麦克风权限。
- 低延迟参数可能需要针对设备微调。

## 许可
MIT，详见 `LICENSE`。
