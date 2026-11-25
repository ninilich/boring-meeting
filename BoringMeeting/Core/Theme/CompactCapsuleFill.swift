nonisolated enum CompactCapsuleFill: Equatable {
    case materialTint(BMToken)          // .tint or .readySoftTint, drawn over the material
    case opaqueToken(BMToken)           // .readySoftOpaque (Reduce Transparency, idle)
    case opaqueSystem(BMSystemColor)    // .windowBackground (Reduce Transparency, other states)

    /// Idle is faintly green; every other state keeps the neutral tint.
    /// Increase Contrast does not change the case (only the token's alpha and the border).
    static func resolve(state: CompactRecorderState, reduceTransparency: Bool,
                        increaseContrast: Bool) -> CompactCapsuleFill {
        let isIdle = state == .idle
        if reduceTransparency {
            return isIdle ? .opaqueToken(.readySoftOpaque) : .opaqueSystem(.windowBackground)
        }
        return .materialTint(isIdle ? .readySoftTint : .tint)
    }
}
