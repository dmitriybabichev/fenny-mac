import SwiftUI

/// Raw values are persisted (resume after the Input Monitoring relaunch): append, don't reorder.
enum OnboardingStep: Int, CaseIterable {
    case welcome, permissions, fnKey, models, practice, improve, done
}

extension AppViewModel {
    /// Every recommended model is already on disk: the download step has nothing to do.
    var recommendedModelsInstalled: Bool {
        let recommended = models.filter(\.recommended)
        return !recommended.isEmpty && recommended.allSatisfy { $0.status.isInstalled }
    }

    /// Steps that would only say "already done" are skipped.
    func onboardingSkips(_ step: OnboardingStep) -> Bool {
        switch step {
        case .models: recommendedModelsInstalled
        // The key step always shows: even with fn free, the user may prefer another key.
        case .welcome, .permissions, .fnKey, .practice, .done: false
        case .improve: !TelemetryService.isAvailable
        }
    }
}

/// First-launch flow, styled like fenny.app (see OnboardingStyle). Each screen: an animated illustration, one title,
/// one line, the step's own action. Progress dots and Назад/Далее in the footer.
struct OnboardingView: View {
    static let windowSize = CGSize(width: 720, height: 600)
    /// Height of the illustration band (title bar included).
    static let stageHeight: CGFloat = 320

    var model: AppViewModel
    var onFinish: () -> Void
    @State private var step: OnboardingStep
    @State private var forward = true
    @Environment(\.snapshotMode) private var snapshotMode

    init(model: AppViewModel, initialStep: OnboardingStep = .welcome, onFinish: @escaping () -> Void) {
        self.model = model
        self.onFinish = onFinish
        _step = State(initialValue: initialStep)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Group {
                    switch step {
                    case .welcome: WelcomeStep(model: model)
                    case .permissions: PermissionsStep(model: model) { advance(from: .permissions) }
                    case .fnKey: FnKeyStep(model: model) { advance(from: .fnKey) }
                    case .models: ModelsStep(model: model)
                    case .practice: PracticeStep(model: model)
                    case .improve: ImproveStep(model: model)
                    case .done: DoneStep()
                    }
                }
                .id(step)
                .transition(.asymmetric(
                    insertion: .offset(x: forward ? 40 : -40).combined(with: .opacity),
                    removal: .offset(x: forward ? -40 : 40).combined(with: .opacity)
                ))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()

            footer
                .padding(.horizontal, 28)
                .padding(.bottom, 22)
                .padding(.top, 10)
        }
        .background(Site.canvas)
        // The canvas is always dark: shared controls (ProblemActions, StatusDot…) resolve their dark tokens.
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .onAppear {
            guard !snapshotMode else { return }
            // Resuming after a relaunch can land on a step that is already done.
            model.refreshFnKeyState()
            if model.onboardingSkips(step), let next = nextStep(after: step) { step = next }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if let previous = previousStep(before: step) {
                Button("Назад") { go(to: previous, forward: false) }
                    .buttonStyle(SiteGhostButtonStyle())
            }
            Spacer()
            if let next = nextStep(after: step), step == .permissions, !model.permissions.allGranted {
                // The step's own "Разрешить" is the primary action here; skipping stays quiet.
                Button(nextTitle) { go(to: next, forward: true) }
                    .buttonStyle(SiteGhostButtonStyle())
            } else if let next = nextStep(after: step) {
                Button(nextTitle) { go(to: next, forward: true) }
                    .buttonStyle(SitePrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            } else {
                // Launch at login is on by default and registered when onboarding completes
                // (`AppViewModel.completeOnboarding`); it is changed in Settings › General only.
                Button("Готово") { onFinish() }
                    .buttonStyle(SitePrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .overlay { progressDots }
    }

    private var progressDots: some View {
        HStack(spacing: 6) {
            ForEach(visibleSteps, id: \.rawValue) { s in
                Capsule()
                    .fill(s == step ? Site.fg : Site.lineStrong)
                    .frame(width: s == step ? 20 : 6, height: 6)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: step)
        .accessibilityHidden(true)
    }

    private var nextTitle: String {
        switch step {
        case .welcome: String(localized: "Начать")
        case .permissions: model.permissions.allGranted ? String(localized: "Далее") : String(localized: "Позже")
        case .models: model.hasInstalledASRModel || model.isDownloadingAnyModel ? String(localized: "Далее") : String(localized: "Пропустить")
        default: String(localized: "Далее")
        }
    }

    // MARK: Navigation

    /// Steps shown in the progress dots; the current one always counts.
    private var visibleSteps: [OnboardingStep] {
        OnboardingStep.allCases.filter { $0 == step || !model.onboardingSkips($0) }
    }

    private func nextStep(after current: OnboardingStep) -> OnboardingStep? {
        OnboardingStep.allCases.first { $0.rawValue > current.rawValue && !model.onboardingSkips($0) }
    }

    private func previousStep(before current: OnboardingStep) -> OnboardingStep? {
        OnboardingStep.allCases.last { $0.rawValue < current.rawValue && !model.onboardingSkips($0) }
    }

    /// Moves on from `from` if the user is still there (async callers may arrive late).
    private func advance(from: OnboardingStep) {
        guard step == from else { return }
        model.refreshFnKeyState()
        if let next = nextStep(after: from) { go(to: next, forward: true) }
    }

    private func go(to target: OnboardingStep, forward: Bool) {
        self.forward = forward
        withAnimation(.easeInOut(duration: 0.35)) { step = target }
    }
}

// MARK: - Shared layout

/// One onboarding screen: illustration on the band, title, one line, then the step's action.
struct StepLayout<Art: View, Content: View>: View {
    var title: Text
    var subtitle: Text?
    /// Height of the illustration band below the title bar; steps with more text below shrink it.
    var artHeight: CGFloat
    var art: () -> Art
    var content: () -> Content

    init(title: String, subtitle: String?, artHeight: CGFloat = OnboardingView.stageHeight - 28,
         @ViewBuilder art: @escaping () -> Art, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle.map { Text($0) }, artHeight: artHeight, art: art, content: content)
    }

    /// `subtitle` as Text, for lines with SF Symbols interpolated.
    init(title: String, subtitle: Text?, artHeight: CGFloat = OnboardingView.stageHeight - 28,
         @ViewBuilder art: @escaping () -> Art, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: Text(title), subtitle: subtitle, artHeight: artHeight, art: art, content: content)
    }

    /// `title` as Text, for a title with an inline image (the fennec mark).
    init(title: Text, subtitle: String?, artHeight: CGFloat = OnboardingView.stageHeight - 28,
         @ViewBuilder art: @escaping () -> Art, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle.map { Text($0) }, artHeight: artHeight, art: art, content: content)
    }

    init(title: Text, subtitle: Text?, artHeight: CGFloat = OnboardingView.stageHeight - 28,
         @ViewBuilder art: @escaping () -> Art, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.artHeight = artHeight
        self.art = art
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            art()
                .frame(maxWidth: .infinity)
                .frame(height: artHeight)
                .padding(.top, 28) // title bar
            VStack(spacing: 0) {
                title
                    .font(Site.title(30))
                    .foregroundStyle(Site.fg)
                    .padding(.bottom, subtitle == nil ? 18 : 10)
                if let subtitle {
                    subtitle
                        .font(.system(size: 14))
                        .foregroundStyle(Site.muted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 580)
                        .padding(.bottom, 22)
                }
                content()
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 56)
            .padding(.top, 6)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Small status line with an animated lead (dots) or icon — used under step actions.
struct StepNote: View {
    enum Lead { case thinking(Color), icon(FennyIconName, Color) }
    var lead: Lead
    var text: String
    var emphasized = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            switch lead {
            case .thinking(let tint):
                ThinkingDots(tint: tint).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            case .icon(let icon, let tint):
                FennyIcon(icon, size: 16)
                    .foregroundStyle(tint)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            }
            Text(text)
                .foregroundStyle(emphasized ? Site.fg : Site.muted)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .font(emphasized ? .fennyBodyMedium : .system(size: 12.5))
        .frame(maxWidth: 520)
    }
}
