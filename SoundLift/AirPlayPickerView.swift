import AVKit
import SwiftUI

struct AirPlayPickerView: UIViewRepresentable {
  func makeUIView(context: Context) -> AVRoutePickerView {
    let view = AVRoutePickerView(frame: .zero)
    view.activeTintColor = UIColor.label
    view.tintColor = UIColor.label
    return view
  }

  func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
  }
}

struct AirPlayPickerView_Previews: PreviewProvider {
  static var previews: some View {
    AirPlayPickerView()
      .frame(width: 44, height: 44)
  }
}
