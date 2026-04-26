//
//  ProcessingSpinner.swift
//  ClaudeIsland
//
//  Animated symbol spinner for processing state
//

import SwiftUI

struct ProcessingSpinner: View {
    @State private var phase: Int = 0

    private let symbols = ["·", "✢", "✳", "∗", "✻", "✽"]
    private let color = Color(red: 0.85, green: 0.47, blue: 0.34) // Claude orange
    private let frameInterval: Duration = .milliseconds(150)

    var body: some View {
        Text(symbols[phase % symbols.count])
            .font(.system(size: 12, weight: .bold))
            .foregroundColor(color)
            .frame(width: 12, alignment: .center)
            .task {
                // Driven by Task.sleep so the animation cancels with the view's
                // lifecycle. Avoids the leaky Timer.publish(...).autoconnect()
                // pattern where the publisher could outlive subscribers.
                while !Task.isCancelled {
                    try? await Task.sleep(for: frameInterval)
                    if Task.isCancelled { break }
                    phase = (phase &+ 1) % symbols.count
                }
            }
    }
}

#Preview {
    ProcessingSpinner()
        .frame(width: 30, height: 30)
        .background(.black)
}
