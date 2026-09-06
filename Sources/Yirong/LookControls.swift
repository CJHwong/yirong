import SwiftUI

struct LookButtonStyle: ViewModifier {
    var prominent = false

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { content.buttonStyle(.glassProminent) }
            else { content.buttonStyle(.glass) }
        } else {
            if prominent { content.buttonStyle(.borderedProminent) }
            else { content.buttonStyle(.bordered) }
        }
    }
}

struct LookSegmentedPicker<Selection: Hashable>: NSViewRepresentable {
    let choices: [Selection]
    let title: (Selection) -> String
    let label: String
    @Binding var selection: Selection

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: choices.map(title), trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.select(_:)))
        control.segmentStyle = .capsule
        control.segmentDistribution = .fillEqually
        control.controlSize = .large
        control.setAccessibilityLabel(label)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.picker = self
        control.selectedSegment = choices.firstIndex(of: selection) ?? -1
        for (index, choice) in choices.enumerated() { control.setLabel(title(choice), forSegment: index) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var picker: LookSegmentedPicker
        init(_ picker: LookSegmentedPicker) { self.picker = picker }

        @objc func select(_ sender: NSSegmentedControl) {
            guard picker.choices.indices.contains(sender.selectedSegment) else { return }
            picker.selection = picker.choices[sender.selectedSegment]
        }
    }
}
