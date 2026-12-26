import SwiftUI

struct AboutSettingsView: View {
    @Bindable var model: AppViewModel
    @Bindable var updater: AppUpdater
    /// Snapshot hook: render with the acknowledgements open.
    var showsAcknowledgements = false
    /// Snapshot hook: render «Что именно отправляется» open.
    var showsUsageDetails = false
    @State private var confirmDelete = false
    @State private var acknowledgementsOpen = false
    @State private var confirmUninstall = false

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            PageHeader(title: String(localized: "Приватность и о программе"))

            HStack(alignment: .center, spacing: 16) {
                // The real app icon (Icon Composer AppIcon.icon), same as the Dock, minus the drop shadow
                // macOS renders around it: the icon body is 824 of the 1024 canvas, so the image is drawn
                // larger and clipped to the body's squircle.
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 72 * 1024 / 824, height: 72 * 1024 / 824)
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 72 * 185.4 / 824, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fenny")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color.fennyText)
                    Text("Голосовая диктовка, которая работает только на вашем Mac")
                        .font(.fennyBody)
                        .foregroundStyle(Color.fennyTextSecondary)
                    HStack(spacing: 6) {
                        if let url = AppLinks.developerWebsite {
                            InkLink(String(localized: "Разработчик — Дмитрий Бабичев"), destination: url)
                        } else {
                            Text("Разработчик — Дмитрий Бабичев")
                        }
                        if let url = AppLinks.productWebsite {
                            Text("·")
                            InkLink(String(localized: "Сайт Fenny"), destination: url)
                        }
                        if let url = AppLinks.sourceCode {
                            Text("·")
                            InkLink(String(localized: "Исходный код"), destination: url)
                        }
                    }
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextTertiary)
                    .padding(.top, 2)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Распознавание речи"))
                VStack(spacing: 0) {
                    SpeechModelRow(model: model)
                }
                .fennyCard()
            }

            updates

            SupportSection(model: model)

            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(title: String(localized: "Приватность"))
                VStack(alignment: .leading, spacing: 14) {
                    privacyLine("lock.fill", "Звук и текст не покидают ваш Mac.",
                                "Распознавание и очистка текста выполняются на этом компьютере. Никакого облака.")
                    if TelemetryService.isAvailable {
                        privacyLine("antenna.radiowaves.left.and.right.slash", "Статистику можно выключить.",
                                    "Fenny выходит в интернет, чтобы скачать модель и проверить обновления. Если включено «Помогать улучшать Fenny», раз в день отправляются обезличенные счётчики и отчёты о сбоях. Отчёт о проблеме вы отправляете сами.")
                    } else {
                        privacyLine("antenna.radiowaves.left.and.right.slash", "Статистика не отправляется.",
                                    "Отчёт о проблеме вы отправляете сами.")
                    }
                    privacyLine("clock.arrow.circlepath", "История удаляется сама.",
                                "Хранится только на этом Mac и стирается через выбранный срок. Можно не хранить вовсе.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fennyCard(padding: 18)

                if TelemetryService.isAvailable {
                    UsageStatisticsCard(model: model, showsDetails: showsUsageDetails)
                }

                SettingRow(
                    title: String(localized: "Удалить историю и кэш"),
                    subtitle: String(localized: "Стирает историю диктовок и временные файлы. Словарь, настройки и модель остаются.")
                ) {
                    Button(String(localized: "Удалить…")) { confirmDelete = true }
                        .buttonStyle(SoftButtonStyle(compact: true, tint: .fennyDanger))
                }
                .fennyCard()
            }

            acknowledgements

            uninstallRow
        }
        .sheet(isPresented: $confirmUninstall) {
            UninstallConfirmSheet(onConfirm: {
                confirmUninstall = false
                model.uninstallFenny()
            }, onCancel: { confirmUninstall = false })
        }
        .confirmationDialog(String(localized: "Удалить историю и кэш?"), isPresented: $confirmDelete) {
            Button(String(localized: "Удалить"), role: .destructive) { model.deleteHistoryAndCaches() }
            Button(String(localized: "Отмена"), role: .cancel) {}
        } message: {
            Text("Удалятся все записи истории и временные файлы Fenny. Словарь, настройки и модель останутся. Это нельзя отменить.")
        }
    }

    // MARK: Uninstall

    /// The very last thing on the page: quiet, but clearly destructive.
    private var uninstallRow: some View {
        SettingRow(
            title: String(localized: "Удалить Fenny"),
            subtitle: String(localized: "Приложение, модель, история, словарь и настройки — всё, что Fenny сохранил на этом Mac.")
        ) {
            Button(String(localized: "Удалить Fenny…")) { confirmUninstall = true }
                .buttonStyle(SoftButtonStyle(compact: true, tint: .fennyDanger))
        }
        .fennyCard()
    }

    // MARK: Updates

    private var updates: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: String(localized: "Обновления"))
            VStack(spacing: 0) {
                SettingRow(
                    title: String(localized: "Версия \(model.appVersion)"),
                    subtitle: !AppUpdater.hasFeed
                        ? String(localized: "Эта сборка сделана из исходного кода и не проверяет обновления.")
                        : updater.hasPendingUpdate
                        ? String(localized: "Доступна новая версия.")
                        : String(localized: "Fenny сам узнаёт на \(AppLinks.updateHost), вышла ли новая версия. Отправляется только номер версии — ни звука, ни текста.")
                ) {
                    if AppUpdater.hasFeed {
                        Button(String(localized: "Проверить обновления…")) { updater.checkForUpdates() }
                            .buttonStyle(SoftButtonStyle(compact: true))
                            .disabled(!updater.canCheckForUpdates)
                            .opacity(updater.canCheckForUpdates ? 1 : 0.5)
                    }
                }
            }
            .fennyCard()
        }
    }

    /// The pre-redesign green privacy icons (SF Symbols on a soft green tile).
    private func privacyLine(_ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(appIcon: .symbol(symbol), tint: .fennySuccess, background: .fennySuccessSoft, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.fennyBodyMedium).foregroundStyle(Color.fennyText)
                Text(detail)
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Acknowledgements

    private var isAcknowledgementsOpen: Bool { acknowledgementsOpen || showsAcknowledgements }

    private var acknowledgements: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(Theme.quickSpring) { acknowledgementsOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    FennyIcon(.chevronRight, size: 13)
                        .rotationEffect(.degrees(isAcknowledgementsOpen ? 90 : 0))
                    Text("Благодарности и лицензии")
                        .font(.fennyBody)
                }
                .foregroundStyle(Color.fennyTextSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)

            if isAcknowledgementsOpen {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Fenny построен на открытых проектах. Спасибо их авторам.")
                        .font(.fennyCaption)
                        .foregroundStyle(Color.fennyTextSecondary)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Acknowledgement.all) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(item.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color.fennyText)
                                Text(item.copyright)
                                    .font(.fennyCaption)
                                    .foregroundStyle(Color.fennyTextSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Text(item.license)
                                    .font(.fennyCaption)
                                    .foregroundStyle(Color.fennyTextTertiary)
                            }
                        }
                    }
                    Text(Acknowledgement.mitNotice)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.fennyTextTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    ForEach([Acknowledgement.apacheNotice, Acknowledgement.bsdNotice, Acknowledgement.bsd3Notice,
                             Acknowledgement.zlibNotice],
                            id: \.self) { notice in
                        Text(notice)
                            .font(.system(size: 10))
                            .foregroundStyle(Color.fennyTextTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .fennyCard(padding: 16)
                .transition(.opacity)
            }
        }
    }
}

/// Third-party code and data shipped in (or downloaded by) Fenny. Legal texts stay in English.
struct Acknowledgement: Identifiable {
    var name: String
    var copyright: String
    var license: String
    var id: String { name }

    static let all: [Acknowledgement] = [
        Acknowledgement(name: "Whisper", copyright: "© 2022 OpenAI", license: "MIT"),
        Acknowledgement(name: "MLX", copyright: "© 2023 Apple Inc.", license: "MIT"),
        Acknowledgement(name: "MLX Swift", copyright: "© 2023 ml-explore", license: "MIT"),
        Acknowledgement(name: "MLX C", copyright: "© 2023 ml-explore", license: "MIT"),
        Acknowledgement(name: "{fmt}", copyright: "© 2012–present Victor Zverovich and {fmt} contributors", license: "MIT"),
        Acknowledgement(name: "JSON for Modern C++", copyright: "© 2013–2022 Niels Lohmann", license: "MIT"),
        Acknowledgement(name: "metal-cpp", copyright: "© 2020–2024 Apple Inc.", license: "Apache 2.0"),
        Acknowledgement(name: "PocketFFT", copyright: "© 2010–2018 Max-Planck-Society", license: "BSD 3-Clause"),
        Acknowledgement(name: "Swift Numerics", copyright: "© Apple Inc. and the Swift project authors", license: "Apache 2.0"),
        Acknowledgement(name: "Sparkle", copyright: "© 2006–2013 Andy Matuschak, © 2009–2013 Elgato Systems GmbH, © 2011–2014 Kornel Lesiński, © 2015–2017 Mayur Pawashe, © 2014 C.W. Betts, © 2014 Petroules Corporation, © 2014 Big Nerd Ranch", license: "MIT"),
        Acknowledgement(name: "sais-lite", copyright: "© 2008–2010 Yuta Mori", license: "MIT"),
        Acknowledgement(name: "bsdiff", copyright: "© 2003–2005 Colin Percival", license: "BSD 2-Clause"),
        Acknowledgement(name: "SUSignatureVerifier", copyright: "© 2011 Mark Hamlin", license: "BSD 2-Clause"),
        Acknowledgement(name: "Ed25519", copyright: "© 2015 Orson Peters", license: "zlib"),
    ]

    static let mitNotice = """
    MIT License. Permission is hereby granted, free of charge, to any person obtaining a copy of this \
    software and associated documentation files (the "Software"), to deal in the Software without \
    restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, \
    sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished \
    to do so, subject to the following conditions: The above copyright notice and this permission notice \
    shall be included in all copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED \
    "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES \
    OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS \
    OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF \
    CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR \
    OTHER DEALINGS IN THE SOFTWARE.
    """

    static let bsdNotice = """
    BSD 2-Clause License (bsdiff, SUSignatureVerifier): Redistribution and use in source and binary forms, \
    with or without modification, are permitted providing that the following conditions are met: \
    1. Redistributions of source code must retain the above copyright notice, this list of conditions and \
    the following disclaimer. 2. Redistributions in binary form must reproduce the above copyright notice, \
    this list of conditions and the following disclaimer in the documentation and/or other materials \
    provided with the distribution. THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR \
    IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND \
    FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY DIRECT, \
    INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, \
    PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) \
    HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT \
    (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF \
    ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
    """

    static let bsd3Notice = """
    BSD 3-Clause License (PocketFFT): Redistribution and use in source and binary forms, with or without \
    modification, are permitted provided that the following conditions are met: 1. Redistributions of \
    source code must retain the above copyright notice, this list of conditions and the following \
    disclaimer. 2. Redistributions in binary form must reproduce the above copyright notice, this list of \
    conditions and the following disclaimer in the documentation and/or other materials provided with the \
    distribution. 3. Neither the name of the copyright holder nor the names of its contributors may be used \
    to endorse or promote products derived from this software without specific prior written permission. \
    THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED \
    WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A \
    PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR \
    ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT \
    LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS \
    INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR \
    TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF \
    ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
    """

    static let zlibNotice = """
    zlib License (Ed25519): This software is provided 'as-is', without any express or implied warranty. \
    In no event will the authors be held liable for any damages arising from the use of this software. \
    Permission is granted to anyone to use this software for any purpose, including commercial \
    applications, and to alter it and redistribute it freely, subject to the following restrictions: \
    1. The origin of this software must not be misrepresented. 2. Altered source versions must be plainly \
    marked as such. 3. This notice may not be removed or altered from any source distribution.
    """

    static let apacheNotice = """
    Apache License 2.0: Licensed under the Apache License, Version 2.0 (the "License"); you may not use \
    these files except in compliance with the License. You may obtain a copy of the License at \
    https://www.apache.org/licenses/LICENSE-2.0. Unless required by applicable law or agreed to in \
    writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT \
    WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
    """
}

/// The one speech model: name, size and state, with the action that matters right now.
struct SpeechModelRow: View {
    var model: AppViewModel
    @State private var confirmDelete = false

    private var row: ModelRow? { model.speechModel }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            // Icon at the top of the text block, like the Privacy rows below (privacyLine); the
            // control on the right stays centred on the row.
            HStack(alignment: .top, spacing: 12) {
                IconTile(icon: .waveform, size: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row?.title ?? "Whisper Turbo")
                        .font(.fennyBodyMedium)
                        .foregroundStyle(Color.fennyText)
                    status
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .animation(Theme.quickSpring, value: row?.status)
        .animation(Theme.quickSpring, value: model.asrReadiness)
        .confirmationDialog(String(localized: "Удалить модель?"), isPresented: $confirmDelete) {
            Button(String(localized: "Удалить"), role: .destructive) {
                if let row { model.deleteModel(id: row.id) }
            }
            Button(String(localized: "Отмена"), role: .cancel) {}
        } message: {
            Text("Освободится \(row?.sizeText ?? ""). Диктовка не будет работать, пока вы не скачаете модель снова.")
        }
    }

    @ViewBuilder
    private var status: some View {
        if let row {
            switch row.status {
            case .notInstalled:
                if let failure = row.downloadFailure {
                    VStack(alignment: .leading, spacing: 6) {
                        statusLine(String(localized: "Не скачана · \(row.sizeText)"), color: .fennyTextTertiary)
                        ErrorMessageLine(text: UserFacingText.message(for: failure))
                        ProblemActions(retryTitle: String(localized: "Повторить"),
                                       retry: { model.downloadModel(id: row.id) },
                                       report: { model.reportProblem(from: .downloadError) })
                    }
                } else {
                    statusLine(String(localized: "Не скачана · \(row.sizeText)"), color: .fennyTextTertiary)
                }
            case .downloading(let progress):
                let done = ByteCountFormatter.string(fromByteCount: Int64(Double(row.sizeBytes) * progress), countStyle: .file)
                statusLine(String(localized: "Скачивается: \(done) из \(row.sizeText) · \(Int(progress * 100))%"), color: .fennyTextSecondary)
                    .contentTransition(.numericText())
            case .installed:
                installedStatus(row)
            }
        }
    }

    @ViewBuilder
    private func installedStatus(_ row: ModelRow) -> some View {
        switch model.asrReadiness {
        case .preparing(let firstTime):
            HStack(spacing: 8) {
                ThinkingDots(tint: .fennyTextSecondary)
                Text(firstTime ? String(localized: "Готовлю к первому запуску…") : String(localized: "Загружаю в память…"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.fennyTextSecondary)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                ErrorMessageLine(text: message)
                ProblemActions(retryTitle: String(localized: "Попробовать снова"),
                               retry: { model.retryModelPreparation() },
                               report: { model.reportProblem(from: .modelError) })
            }
        default:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.fennySuccess)
                Text("Готова · \(row.sizeText)")
                    .font(.fennyCaption)
                    .foregroundStyle(Color.fennyTextSecondary)
            }
        }
    }

    private func statusLine(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.fennyCaption)
            .foregroundStyle(color)
    }

    @ViewBuilder
    private var control: some View {
        if let row {
            switch row.status {
            case .notInstalled where row.downloadFailure != nil:
                EmptyView() // «Повторить» sits under the error message
            case .notInstalled:
                Button {
                    model.downloadModel(id: row.id)
                } label: {
                    HStack(spacing: 6) {
                        FennyIcon(.download, size: 13)
                        Text("Скачать")
                    }
                }
                .buttonStyle(AccentButtonStyle(compact: true))
            case .downloading(let progress):
                HStack(spacing: 10) {
                    ProgressRing(progress: progress)
                    Button {
                        model.cancelDownload(id: row.id)
                    } label: {
                        FennyIcon(.xmark, size: 14)
                    }
                    .buttonStyle(IconButtonStyle())
                    .help(String(localized: "Отменить загрузку"))
                    .accessibilityLabel(String(localized: "Отменить загрузку"))
                }
            case .installed:
                Button(String(localized: "Удалить модель…")) { confirmDelete = true }
                    .buttonStyle(SoftButtonStyle(compact: true))
            }
        }
    }
}

/// Red one-liner (or a few lines) with a warning sign: what went wrong.
struct ErrorMessageLine: View {
    var text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            FennyIcon(.alertCircle, size: 14)
                .foregroundStyle(Color.fennyDanger)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.fennyDanger)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
    }
}

/// «Повторить» + «Сообщить о проблеме» under an error.
struct ProblemActions: View {
    var retryTitle: String
    var retry: () -> Void
    var report: () -> Void
    var compact = true
    /// Narrow places (the menu) use the short «Сообщить…».
    var shortReportTitle = false

    var body: some View {
        HStack(spacing: 8) {
            Button(retryTitle, action: retry)
                .buttonStyle(AccentButtonStyle(compact: compact))
            Button(shortReportTitle ? String(localized: "Сообщить…") : String(localized: "Сообщить о проблеме…"), action: report)
                .buttonStyle(SoftButtonStyle(compact: compact))
        }
    }
}

/// «Удалить Fenny?»: what goes away, in plain words, and how much space the model frees.
struct UninstallConfirmSheet: View {
    var onConfirm: () -> Void
    var onCancel: () -> Void
    /// Snapshots pass a fixed size; otherwise it is measured when the sheet opens.
    var modelsSize: Int64? = nil
    @State private var measuredSize: Int64?

    private var size: Int64? { modelsSize ?? measuredSize }

    private var modelDetail: String {
        guard let size else { return String(localized: "Считаю размер…") }
        if size == 0 { return String(localized: "Не скачана.") }
        let text = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        return String(localized: "Освободится \(text).")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Удалить Fenny?")
                    .font(.fennyHeadline)
                    .foregroundStyle(Color.fennyText)
                Text("Fenny удалится с этого Mac вместе со всем, что сохранил. Это нельзя отменить.")
                    .font(.fennyBody)
                    .foregroundStyle(Color.fennyTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                item(.trash, String(localized: "Приложение Fenny"), String(localized: "Переместится в Корзину."))
                item(.waveform, String(localized: "Модель распознавания речи"), modelDetail)
                item(.history, String(localized: "История диктовок, словарь и статистика"), nil)
                item(.gear, String(localized: "Настройки и журналы"), nil)
                item(.shield, String(localized: "Разрешения"),
                     String(localized: "Доступ к микрофону, универсальный доступ и мониторинг ввода будут сброшены."))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fennyCard(padding: 16)

            HStack {
                Spacer()
                Button(String(localized: "Отмена"), action: onCancel)
                    .buttonStyle(GhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "Удалить"), action: onConfirm)
                    .buttonStyle(SoftButtonStyle(tint: .fennyDanger))
            }
        }
        .padding(24)
        .frame(width: 440)
        .background(Color.fennyBackground)
        .task {
            guard modelsSize == nil else { return }
            measuredSize = await Uninstaller.modelsSize()
        }
    }

    private func item(_ icon: FennyIconName, _ title: String, _ detail: String?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(icon: icon, tint: .fennyTextSecondary, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.fennyBodyMedium).foregroundStyle(Color.fennyText)
                if let detail {
                    Text(detail)
                        .font(.fennyCaption)
                        .foregroundStyle(Color.fennyTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, detail == nil ? 5 : 0)
        }
    }
}
