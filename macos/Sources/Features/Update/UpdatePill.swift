import SwiftUI

/// A pill-shaped button that displays update status and provides access to update actions.
struct UpdatePill: View {
    /// The update view model that provides the current state and information
    @ObservedObject var model: UpdateViewModel

    /// Whether the update popover is currently visible
    @State private var showPopover = false

    /// Task for auto-dismissing the "No Updates" state
    @State private var resetTask: Task<Void, Never>?

    /// Bumped to pulse the pill when a new update or build is offered.
    @State private var pulse = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The font used for the pill text (and to measure it).
    private let textFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    var body: some View {
        if !model.isHidden {
            pillButton
                .popover(isPresented: $showPopover, arrowEdge: .bottom) {
                    UpdatePopoverView(model: model)
                }
                .modifier(UpdatePillPulse(trigger: pulse))
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                .onAppear { pulseIfOffered() }
                .onChange(of: model.offerIdentity) { _ in pulseIfOffered() }
                .onChange(of: showPopover) { open in
                    model.isPopoverOpen = open
                }
                .onChange(of: model.sparkleState) { newState in
                    resetTask?.cancel()
                    if case .notFound(let notFound) = newState {
                        resetTask = Task {
                            try? await Task.sleep(for: .seconds(5))
                            guard !Task.isCancelled, case .notFound = model.sparkleState else { return }
                            model.sparkleState = .idle
                            notFound.acknowledgement()
                        }
                    } else {
                        resetTask = nil
                    }
                }
        }
    }

    /// The pill-shaped button view that displays the update badge and text
    @ViewBuilder
    private var pillButton: some View {
        Button(action: {
            if case .notFound(let notFound) = model.sparkleState {
                model.sparkleState = .idle
                notFound.acknowledgement()
            } else {
                showPopover.toggle()
            }
        }, label: {
            HStack(spacing: 6) {
                UpdateBadge(model: model)
                    .frame(width: 14, height: 14)
                    .foregroundStyle(model.iconColor)

                Text(model.text)
                    .font(Font(textFont))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: textWidth)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(model.backgroundColor)
            )
            .foregroundColor(model.foregroundColor)
            .contentShape(Capsule())
        })
        .buttonStyle(.plain)
        .help(model.text)
        .accessibilityLabel(model.text)
    }

    private func pulseIfOffered() {
        guard !reduceMotion, model.offerIdentity != nil else { return }
        pulse += 1
    }

    /// Calculated width for the text to prevent resizing during progress updates
    private var textWidth: CGFloat? {
        let attributes: [NSAttributedString.Key: Any] = [.font: textFont]
        let size = (model.maxWidthText as NSString).size(withAttributes: attributes)
        return size.width
    }
}

/// Two quick brightness beats (SpeechLab's update chip) each time `trigger` changes.
private struct UpdatePillPulse: ViewModifier {
    let trigger: Int

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.phaseAnimator([false, true, false, true, false], trigger: trigger) { view, lit in
                view.brightness(lit ? 0.22 : 0)
            } animation: { _ in .easeInOut(duration: 0.22) }
        } else {
            content
        }
    }
}
