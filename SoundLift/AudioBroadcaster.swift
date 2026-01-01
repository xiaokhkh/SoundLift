import AVFoundation
import AVFAudio
import AudioToolbox
@MainActor
final class AudioBroadcaster: ObservableObject {
  @Published private(set) var isRunning = false
  @Published private(set) var gain: Double = 0.6
  @Published private(set) var level: Double = 0.0
  @Published private(set) var meterLevel: Double = 0.0
  @Published private(set) var queuedMs: Double = 0.0
  @Published private(set) var outputRouteText: String = ""
  @Published private(set) var isAirPlayActive = false
  @Published private(set) var isSafeMode = false
  @Published private(set) var autoReduceOnFeedback = false
  @Published private(set) var warningText: String? = nil
  @Published private(set) var lastError: String? = nil
  private var engine: AVAudioEngine?
  private var playerNode: AVAudioPlayerNode?
  private var eqNode: AVAudioUnitEQ?
  private var dynamicsNode: AVAudioUnitEffect?
  private var converter: AVAudioConverter?
  private var playbackFormat: AVAudioFormat?
  private let bufferQueue = BufferQueue(maxCount: 8)
  private let targetMs: Double = 240
  private let minMs: Double = 160
  private let maxMs: Double = 480
  private let meterInterval: TimeInterval = 0.1
  private var shouldSchedule = false
  private var routeObserver: NSObjectProtocol?
  private var interruptionObserver: NSObjectProtocol?
  private var restartTask: Task<Void, Never>?
  private var healthTimer: Timer?
  private var lastScheduleTime: Date = .distantPast
  private var lastMeterUpdate: TimeInterval = 0
  private var highPeakStart: TimeInterval?
  private var lastAutoReduceTime: TimeInterval = 0
  func start() {
    guard !isRunning else { return }
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord,
                              mode: .default,
                              options: [.defaultToSpeaker, .allowBluetoothHFP, .allowAirPlay])
      try session.setPreferredIOBufferDuration(0.01)
      try session.setActive(true, options: [])
      routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                             object: session,
                                                             queue: .main) { [weak self] _ in
        Task { @MainActor in self?.handleRouteChange() }
      }
      interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                                                    object: session,
                                                                    queue: .main) { [weak self] note in
        Task { @MainActor in self?.handleInterruptionNotification(note) }
      }
      let engine = AVAudioEngine()
      let playerNode = AVAudioPlayerNode()
      let eqNode = AVAudioUnitEQ(numberOfBands: 1)
      let dynamicsDesc = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                                   componentSubType: kAudioUnitSubType_DynamicsProcessor,
                                                   componentManufacturer: kAudioUnitManufacturer_Apple,
                                                   componentFlags: 0,
                                                   componentFlagsMask: 0)
      let dynamicsNode = AVAudioUnitEffect(audioComponentDescription: dynamicsDesc)
      if let band = eqNode.bands.first {
        band.filterType = .highPass
        band.frequency = 100
        band.bandwidth = 0.707
        band.bypass = false
      }
      if let params = dynamicsNode.auAudioUnit.parameterTree?.allParameters {
        for param in params {
          switch param.identifier {
          case "threshold": param.value = -18
          case "headRoom": param.value = 5
          case "expansionRatio": param.value = 1
          case "attackTime": param.value = 0.01
          case "releaseTime": param.value = 0.12
          case "masterGain": param.value = 0
          default: break
          }
        }
      }
      engine.attach(playerNode)
      engine.attach(eqNode)
      engine.attach(dynamicsNode)
      let inputNode = engine.inputNode
      let inputFormat = inputNode.inputFormat(forBus: 0)
      guard let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
            let converter = AVAudioConverter(from: inputFormat, to: playbackFormat) else {
        throw NSError(domain: "AudioBroadcaster", code: -1, userInfo: [
          NSLocalizedDescriptionKey: "Failed to create playback format or converter."
        ])
      }
      self.playbackFormat = playbackFormat
      self.converter = converter
      self.eqNode = eqNode
      self.dynamicsNode = dynamicsNode
      engine.connect(playerNode, to: eqNode, format: playbackFormat)
      engine.connect(eqNode, to: dynamicsNode, format: playbackFormat)
      engine.connect(dynamicsNode, to: engine.mainMixerNode, format: playbackFormat)
      engine.mainMixerNode.outputVolume = Float(gain)
      let tapFrames = AVAudioFrameCount(inputFormat.sampleRate / 50)
      inputNode.installTap(onBus: 0, bufferSize: tapFrames, format: inputFormat) { [weak self] buffer, _ in
        guard let self, let converter = self.converter, let playbackFormat = self.playbackFormat else { return }
        let ratio = playbackFormat.sampleRate / inputFormat.sampleRate
        let outCapacity = AVAudioFrameCount(max(1, Int(Double(buffer.frameLength) * ratio + 1)))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: outCapacity) else { return }
        var error: NSError?
        let inputState = ConverterInputState()
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
          if !inputState.didProvideInput {
            inputState.didProvideInput = true
            outStatus.pointee = .haveData
            return buffer
          }
          outStatus.pointee = .noDataNow
          return nil
        }
        converter.convert(to: outBuffer, error: &error, withInputFrom: inputBlock)
        if let error {
          Task { @MainActor in self.lastError = error.localizedDescription }
          return
        }
        if outBuffer.frameLength > 0 {
          self.bufferQueue.push(outBuffer)
          let queuedFrames = self.bufferQueue.currentFrames()
          if let channel = outBuffer.floatChannelData?.pointee {
            var peak: Float = 0
            var sumSquares: Float = 0
            for i in 0..<Int(outBuffer.frameLength) {
              let sample = channel[i]
              sumSquares += sample * sample
              peak = max(peak, Swift.abs(sample))
            }
            let rms = sqrt(sumSquares / Float(outBuffer.frameLength))
            let level = Double(peak)
            let meter = Double(rms)
            let now = CFAbsoluteTimeGetCurrent()
            Task { @MainActor in
              self.updateQueuedMs(frames: queuedFrames)
              self.trimQueueIfNeeded(queuedFrames: queuedFrames)
              self.handleMetering(peak: level, rms: meter, now: now)
              if self.isSafeMode, peak >= 0.98 {
                let reduced = max(0.2, self.gain * 0.85)
                if reduced < self.gain { self.setGain(reduced) }
              }
            }
          } else {
            Task { @MainActor in
              self.updateQueuedMs(frames: queuedFrames)
              self.trimQueueIfNeeded(queuedFrames: queuedFrames)
            }
          }
        }
      }
      try engine.start()
      playerNode.play()
      shouldSchedule = true
      lastScheduleTime = Date()
      scheduleNextBuffer()
      startHealthMonitoring()
      updateRouteInfo()
      self.engine = engine
      self.playerNode = playerNode
      lastError = nil
      isRunning = true
    } catch {
      lastError = error.localizedDescription
      isRunning = false
    }
  }
  func stop() {
    guard isRunning else { return }
    shouldSchedule = false
    bufferQueue.clear()
    queuedMs = 0
    engine?.inputNode.removeTap(onBus: 0)
    playerNode?.stop()
    engine?.stop()
    stopHealthMonitoring()
    if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
    self.routeObserver = nil
    self.interruptionObserver = nil
    do {
      try AVAudioSession.sharedInstance().setActive(false, options: [])
    } catch {
      lastError = error.localizedDescription
    }
    isRunning = false
  }
  func setGain(_ value: Double) {
    let maxGain = isSafeMode ? 1.0 : 2.0
    let clamped = min(max(value, 0.0), maxGain)
    if gain != clamped {
      gain = clamped
      engine?.mainMixerNode.outputVolume = Float(clamped)
    }
  }
  func setSafeMode(_ value: Bool) {
    if isSafeMode != value {
      isSafeMode = value
      setGain(gain)
    }
  }
  func setAutoReduceOnFeedback(_ value: Bool) {
    if autoReduceOnFeedback != value { autoReduceOnFeedback = value }
  }
  private func scheduleNextBuffer() {
    guard shouldSchedule, let playerNode else { return }
    let currentFrames = bufferQueue.currentFrames()
    if queuedMsForFrames(currentFrames) < minMs { enqueueSilenceBuffer() }
    if let buffer = bufferQueue.pop() {
      lastScheduleTime = Date()
      updateQueuedMs(frames: bufferQueue.currentFrames())
      playerNode.scheduleBuffer(buffer) { [weak self] in
        Task { @MainActor in self?.scheduleNextBuffer() }
      }
    } else {
      updateQueuedMs(frames: bufferQueue.currentFrames())
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 10_000_000)
        self.scheduleNextBuffer()
      }
    }
  }
  private func handleInterruption(_ note: Notification) {
    guard let info = note.userInfo,
          let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
    switch type {
    case .began:
      shouldSchedule = false
      playerNode?.pause()
      engine?.pause()
    case .ended:
      let optionsValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
      let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
      guard options.contains(.shouldResume) else { return }
      do {
        try AVAudioSession.sharedInstance().setActive(true, options: [])
        try engine?.start()
      } catch {
        lastError = error.localizedDescription
      }
      playerNode?.play()
      shouldSchedule = true
      scheduleNextBuffer()
    @unknown default:
      break
    }
  }
  private func restartAudioPipeline(reason: String) {
    restartTask?.cancel()
    restartTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 400_000_000)
      guard !Task.isCancelled else { return }
      stop()
      start()
    }
  }
  private func updateRouteInfo() {
    let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
    outputRouteText = outputs.isEmpty ? "No Output" : outputs.map { $0.portName }.joined(separator: ", ")
    isAirPlayActive = outputs.contains { $0.portType == .airPlay }
  }

  private func startHealthMonitoring() {
    healthTimer?.invalidate()
    healthTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.handleHealthTick() }
    }
  }

  private func stopHealthMonitoring() {
    healthTimer?.invalidate()
    healthTimer = nil
  }

  private func handleRouteChange() {
    updateRouteInfo()
    if isRunning, shouldSchedule,
       (engine?.isRunning == false || playerNode?.isPlaying == false) {
      restartAudioPipeline(reason: "route change")
    }
  }

  private func handleInterruptionNotification(_ note: Notification) {
    handleInterruption(note)
    updateRouteInfo()
  }

  private func handleHealthTick() {
    let engineRunning = engine?.isRunning == true
    print("Audio health: queuedMs=\(Int(queuedMs)) airPlay=\(isAirPlayActive) engine=\(engineRunning)")
    if isRunning, shouldSchedule,
       Date().timeIntervalSince(lastScheduleTime) > 2 {
      restartAudioPipeline(reason: "schedule stalled")
    }
  }

  private func updateQueuedMs(frames: AVAudioFramePosition) {
    queuedMs = queuedMsForFrames(frames)
  }

  private func queuedMsForFrames(_ frames: AVAudioFramePosition) -> Double {
    guard let rate = playbackFormat?.sampleRate, rate > 0 else { return 0 }
    return (Double(frames) / rate) * 1000
  }

  private func trimQueueIfNeeded(queuedFrames: AVAudioFramePosition) {
    guard let rate = playbackFormat?.sampleRate, rate > 0 else { return }
    let clampedTargetMs = min(max(targetMs, minMs), maxMs)
    let maxFrames = AVAudioFramePosition(rate * maxMs / 1000)
    guard queuedFrames > maxFrames else { return }
    let targetFrames = AVAudioFramePosition(rate * clampedTargetMs / 1000)
    let frames = bufferQueue.dropOldest(untilAtMost: targetFrames)
    updateQueuedMs(frames: frames)
  }

  private func handleMetering(peak: Double, rms: Double, now: TimeInterval) {
    if now - lastMeterUpdate >= meterInterval {
      lastMeterUpdate = now
      level = min(max(peak, 0.0), 1.0)
      meterLevel = min(max(rms, 0.0), 1.0)
    }
    if peak > 0.95 {
      if highPeakStart == nil { highPeakStart = now }
      if let start = highPeakStart, now - start > 1.0 {
        warningText = "High level detected. Lower gain or increase distance."
        if autoReduceOnFeedback, now - lastAutoReduceTime >= 5.0 {
          lastAutoReduceTime = now
          setGain(gain * 0.5)
        }
      }
    } else {
      highPeakStart = nil
      warningText = nil
    }
  }

  private func enqueueSilenceBuffer() {
    guard let format = playbackFormat else { return }
    let frames = AVAudioFrameCount(format.sampleRate * 0.01)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
          let channelData = buffer.floatChannelData else { return }
    buffer.frameLength = frames
    channelData[0].initialize(repeating: 0, count: Int(frames))
    bufferQueue.push(buffer)
  }
}
private final class ConverterInputState: @unchecked Sendable { var didProvideInput = false }
private final class BufferQueue {
  private var buffers: [AVAudioPCMBuffer] = []
  private let maxCount: Int
  private let lock = NSLock()
  private var totalFrames: AVAudioFramePosition = 0
  init(maxCount: Int) { self.maxCount = maxCount }

  func push(_ buffer: AVAudioPCMBuffer) {
    lock.lock()
    if buffers.count == maxCount {
      let removed = buffers.removeFirst()
      totalFrames -= AVAudioFramePosition(removed.frameLength)
    }
    buffers.append(buffer)
    totalFrames += AVAudioFramePosition(buffer.frameLength)
    lock.unlock()
  }
  func pop() -> AVAudioPCMBuffer? {
    lock.lock()
    let buffer = buffers.isEmpty ? nil : buffers.removeFirst()
    if let buffer { totalFrames -= AVAudioFramePosition(buffer.frameLength) }
    lock.unlock()
    return buffer
  }
  func clear() {
    lock.lock()
    buffers.removeAll()
    totalFrames = 0
    lock.unlock()
  }
  func currentFrames() -> AVAudioFramePosition {
    lock.lock()
    let frames = totalFrames
    lock.unlock()
    return frames
  }
  func dropOldest(untilAtMost maxFrames: AVAudioFramePosition) -> AVAudioFramePosition {
    lock.lock()
    while totalFrames > maxFrames, !buffers.isEmpty {
      let removed = buffers.removeFirst()
      totalFrames -= AVAudioFramePosition(removed.frameLength)
    }
    let frames = totalFrames
    lock.unlock()
    return frames
  }
}
