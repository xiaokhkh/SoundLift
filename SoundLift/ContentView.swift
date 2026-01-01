import SwiftUI

struct ContentView: View {
  @StateObject private var broadcaster = AudioBroadcaster()

  var body: some View {
    ZStack {
      Color(UIColor.systemGroupedBackground).ignoresSafeArea()
      ScrollView {
        VStack(spacing: 20) {
          VStack(alignment: .leading, spacing: 6) {
            Text("SoundLift")
              .font(.custom("Avenir Next Demi Bold", size: 30))
            Text("Live voice lift")
              .font(.custom("Avenir Next", size: 14))
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)

          Button(action: toggleBroadcast) {
            Text(broadcaster.isRunning ? "Stop" : "Start")
              .font(.custom("Avenir Next Demi Bold", size: 18))
              .frame(width: 120, height: 120)
              .background(broadcaster.isRunning ? Color.red.opacity(0.9) : Color.black)
              .foregroundStyle(.white)
              .clipShape(Circle())
          }
          .frame(maxWidth: .infinity)

          card {
            VStack(alignment: .leading, spacing: 12) {
              HStack {
                Text("Gain")
                  .font(.custom("Avenir Next Demi Bold", size: 16))
                Spacer()
                Text(String(format: "%.2f", broadcaster.gain))
                  .monospacedDigit()
                  .font(.custom("Avenir Next", size: 14))
                  .foregroundStyle(.secondary)
              }
              Slider(
                value: Binding(
                  get: { broadcaster.gain },
                  set: { newValue in
                    broadcaster.setGain(newValue)
                  }
                ),
                in: 0.0...(broadcaster.isSafeMode ? 1.0 : 2.0)
              )
              Toggle("Safe Mode", isOn: Binding(
                get: { broadcaster.isSafeMode },
                set: { broadcaster.setSafeMode($0) }
              ))
              Toggle("Auto reduce on feedback", isOn: Binding(
                get: { broadcaster.autoReduceOnFeedback },
                set: { broadcaster.setAutoReduceOnFeedback($0) }
              ))
            }
          }

          card {
            VStack(alignment: .leading, spacing: 10) {
              Text("Level")
                .font(.custom("Avenir Next Demi Bold", size: 16))
              LevelMeterView(level: broadcaster.meterLevel)
              if let warning = broadcaster.warningText {
                Text(warning)
                  .font(.custom("Avenir Next", size: 13))
                  .foregroundStyle(.red)
              }
            }
          }

          card {
            VStack(spacing: 10) {
              HStack {
                Text("AirPlay")
                  .font(.custom("Avenir Next Demi Bold", size: 16))
                Spacer()
                AirPlayPickerView()
                  .frame(width: 44, height: 44)
              }
              Text(broadcaster.outputRouteText.isEmpty ? "No Output" : broadcaster.outputRouteText)
                .font(.custom("Avenir Next", size: 13))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
        .padding(24)
      }
    }
  }

  @ViewBuilder
  private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    content()
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(UIColor.secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private func toggleBroadcast() {
    if broadcaster.isRunning {
      broadcaster.stop()
    } else {
      broadcaster.start()
    }
  }
}

struct LevelMeterView: View {
  let level: Double

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      GeometryReader { proxy in
        ZStack(alignment: .leading) {
          Capsule()
            .fill(Color.gray.opacity(0.2))
          Rectangle()
            .fill(Color.green)
            .frame(width: proxy.size.width * CGFloat(clampedLevel))
          Text(String(format: "%.2f", level))
            .font(.custom("Avenir Next", size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .clipShape(Capsule())
      }
      .frame(height: 12)
    }
  }

  private var clampedLevel: Double {
    min(max(level, 0.0), 1.0)
  }
}

struct ContentView_Previews: PreviewProvider {
  static var previews: some View {
    ContentView()
  }
}
