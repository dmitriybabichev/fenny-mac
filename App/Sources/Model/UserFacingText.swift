import Foundation
import FennyAudio
import FennySystem
import FennyWhisperMLX

/// Localized UI text for things the packages describe in Russian only (their errors and the model
/// catalog). The packages stay language-neutral data/logic; the app owns what the user reads.
/// Russian keys match the package strings, so the Russian UI is unchanged.
enum UserFacingText {
    /// Message for an error that may reach the HUD, the menu or Settings.
    static func message(for error: any Error) -> String {
        switch error {
        case let e as AudioRecorder.RecorderError:
            switch e {
            case .alreadyRecording: String(localized: "Запись уже идёт.")
            case .noInputDevice: String(localized: "Микрофон не найден.")
            case .engineStartFailed(let why): String(localized: "Не удалось запустить захват звука: \(why)")
            case .deviceSelectionFailed(let why): String(localized: "Не удалось выбрать микрофон: \(why)")
            case .unsupportedInputFormat:
                String(localized: "Этот микрофон не поддерживается. Выберите другой в настройках.")
            }
        case let e as TextInserter.InsertError:
            switch e {
            case .emptyText: String(localized: "Нечего вставлять.")
            case .accessibilityNotGranted: String(localized: "Нет доступа «Универсальный доступ» — вставка невозможна.")
            }
        case let e as KeyEventPostingError:
            switch e {
            case .eventSourceUnavailable: String(localized: "Не удалось создать источник событий клавиатуры.")
            case .eventCreationFailed: String(localized: "Не удалось создать событие клавиатуры.")
            }
        case let e as MLXWhisperModelError:
            switch e {
            case .notInstalled: String(localized: "Модель распознавания не скачана.")
            case .modelNotFound: String(localized: "Модель не найдена на сервере загрузки. Попробуйте позже.")
            case .httpStatus(let code, _): String(localized: "Сервер загрузки ответил ошибкой (\(code)). Попробуйте позже.")
            case .invalidResponse: String(localized: "Сервер загрузки ответил некорректно. Попробуйте позже.")
            case .cancelled: String(localized: "Загрузка отменена.")
            case .integrityCheckFailed: String(localized: "Скачанный файл повреждён. Попробуйте скачать ещё раз.")
            case .notEnoughSpace(let bytes):
                String(localized: "Недостаточно места на диске: нужно \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).")
            case .unsafePath: String(localized: "Файлы модели повреждены. Удалите модель и скачайте заново.")
            }
        case let e as MLXWhisperError:
            switch e {
            case .notPrepared: String(localized: "Модель распознавания не загружена.")
            case .unloaded: String(localized: "Модель выгружена.")
            }
        case let e as WhisperModelError:
            switch e {
            case .missingFile: String(localized: "Файлы модели неполные. Удалите модель и скачайте заново.")
            case .badConfig: String(localized: "Файлы модели повреждены. Удалите модель и скачайте заново.")
            case .unsupportedQuantization: String(localized: "Эта версия модели не поддерживается. Удалите модель и скачайте заново.")
            }
        case let e as WhisperTokenizerError:
            switch e {
            case .missingResource: String(localized: "Приложение повреждено — переустановите Fenny.")
            case .malformedVocabulary: String(localized: "Приложение повреждено — переустановите Fenny.")
            }
        case let e as WhisperAudio.AudioError:
            switch e {
            case .missingResource: String(localized: "Приложение повреждено — переустановите Fenny.")
            case .unsupportedMels: String(localized: "Эта версия модели не поддерживается. Удалите модель и скачайте заново.")
            }
        default:
            // System errors (URLError, POSIX, …) arrive already localized by macOS.
            error.localizedDescription
        }
    }

    /// What went wrong with a model download and what to do about it.
    static func message(for failure: ModelDownloadFailure) -> String {
        switch failure {
        case .noNetwork:
            String(localized: "Нет подключения к интернету. Проверьте сеть и повторите.")
        case .serverUnreachable:
            String(localized: "Не удаётся связаться с сервером загрузки (huggingface.co). Возможно, он недоступен из вашей сети — попробуйте позже или через другую сеть.")
        case .serverError(let code) where code > 0:
            String(localized: "Сервер загрузки ответил ошибкой (\(code)). Попробуйте позже.")
        case .serverError:
            String(localized: "Сервер загрузки ответил некорректно. Попробуйте позже.")
        case .checksumMismatch:
            String(localized: "Скачанный файл повреждён — контрольная сумма не совпала. Повторите загрузку.")
        case .diskFull(let bytes) where bytes > 0:
            String(localized: "Не хватает места на диске: нужно \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)). Освободите место и повторите.")
        case .diskFull:
            String(localized: "Не хватает места на диске. Освободите место и повторите.")
        case .other:
            String(localized: "Не удалось скачать модель. Повторите или сообщите о проблеме.")
        }
    }

    /// Name of the speech model as the user sees it.
    static func modelTitle(_ info: MLXWhisperModelInfo) -> String {
        switch info.id {
        case "mlx-community/whisper-large-v3-turbo-8bit": "Whisper Turbo"
        case "mlx-community/whisper-large-v3-turbo": "Whisper Turbo (fp16)"
        default: info.title
        }
    }
}
