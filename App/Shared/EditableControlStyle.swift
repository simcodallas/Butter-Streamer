import SwiftUI

/// Marks editable controls with Butter's golden brand tint so they stand out
/// from read-only values. Static styling only; it observes no model.
struct EditableControlStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    private let brand = Color(red: 0.93, green: 0.68, blue: 0.18)

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(brand.opacity(colorScheme == .dark ? 0.22 : 0.16))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(brand.opacity(colorScheme == .dark ? 0.70 : 0.80), lineWidth: 1)
                    .allowsHitTesting(false)
            )
    }
}

extension View {
    func editableControl() -> some View {
        modifier(EditableControlStyle())
    }
}
