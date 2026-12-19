import ClerkKit
import ClerkKitUI
import SwiftUI

@MainActor public struct AccountControls: View {
    @State private var presenting = false

    public init() {}

    public var body: some View {
        UserButton(signedOutContent: {
            Button("Sign in or create account") { presenting = true }
        })
        .sheet(isPresented: $presenting) {
            AuthView()
        }
        .environment(Clerk.shared)
    }

    public static func configure(key: String) {
        Clerk.configure(publishableKey: key)
    }
}
