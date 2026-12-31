/// The pages of the welcome window, in order.
enum WelcomeStep: Int, CaseIterable {
    case claude, ears, words, permissions, tryOut

    /// Everything after the questions. Also for someone who only misses a permission.
    static let setUp: [WelcomeStep] = [.permissions, .tryOut]
}
