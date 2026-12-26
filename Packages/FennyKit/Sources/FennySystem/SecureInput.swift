import Carbon.HIToolbox

/// Secure event input (a password field is focused somewhere): key presses reach no event tap.
enum SecureInput {
    static var isEnabled: Bool { IsSecureEventInputEnabled() }
}
