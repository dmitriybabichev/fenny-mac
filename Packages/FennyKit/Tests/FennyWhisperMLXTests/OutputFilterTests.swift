import Testing
@testable import FennyWhisperMLX

@Suite struct OutputFilterTests {
    @Test func dropsStraySubtitlesWord() {
        #expect(WhisperOutputFilter.clean("и прочие вещи Субтитры,") == "и прочие вещи")
        #expect(WhisperOutputFilter.clean("Субтитры.") == "")
        #expect(WhisperOutputFilter.clean("Субтитры сделал DimaTorzok") == "")
    }

    /// The credit can come glued to the last sentence, no period before it.
    @Test func dropsCreditGluedToSpeech() {
        let text = "давай завтра проверим эту сборку ещё раз Субтитры создавал DimaTorzok."
        #expect(WhisperOutputFilter.clean(text) == "давай завтра проверим эту сборку ещё раз")
        #expect(WhisperOutputFilter.cleanDetailed(text).rules == ["filter.gluedCredit"])
        #expect(WhisperOutputFilter.clean("Отправь отчёт Редактор субтитров А.Синецкая Корректор А.Егорова")
                == "Отправь отчёт")
        #expect(WhisperOutputFilter.clean("Merge the branch Subtitles by the Amara.org community") == "Merge the branch")
        #expect(WhisperOutputFilter.clean("и всё, субтитры сделал dimatorzok") == "и всё")
        #expect(WhisperOutputFilter.clean("запусти тесты Продолжение следует...") == "запусти тесты")
        #expect(WhisperOutputFilter.clean("ship it Thanks for watching!") == "ship it")
        #expect(WhisperOutputFilter.clean("напиши спасибо за просмотр") == "напиши спасибо за просмотр")
    }

    @Test func keepsSpokenCreditsWords() {
        // Lowercase, not at the end in a credit form: spoken on purpose.
        #expect(WhisperOutputFilter.clean("Кто субтитры сделал к этому видео?") == "Кто субтитры сделал к этому видео?")
        #expect(WhisperOutputFilter.clean("Напиши, что субтитры от Димы готовы") == "Напиши, что субтитры от Димы готовы")
    }

    @Test func keepsSpokenSubtitles() {
        #expect(WhisperOutputFilter.clean("Включи субтитры.") == "Включи субтитры.")
        #expect(WhisperOutputFilter.clean("Добавь в плеер субтитры") == "Добавь в плеер субтитры")
    }

    @Test func reportsWhichRuleFired() {
        // Ordinary stock phrases are dropped as the whole output only when the audio has no voice
        // (on text alone a spoken «Спасибо.» would be lost).
        #expect(WhisperOutputFilter.cleanDetailed("Продолжение следует...", hasVoice: { false }).rules == ["filter.all.prefix.noVoice"])
        #expect(WhisperOutputFilter.cleanDetailed("Спасибо.", hasVoice: { false }).rules == ["filter.all.exact.noVoice"])
        #expect(WhisperOutputFilter.cleanDetailed("Спасибо.", hasVoice: { true }).rules == ["filter.keptVoiced"])
        #expect(WhisperOutputFilter.cleanDetailed("Субтитры сделал DimaTorzok", hasVoice: { true }).rules == ["filter.all.prefix"])
        #expect(WhisperOutputFilter.cleanDetailed("...").rules == ["filter.all.noLetters"])
        let tail = WhisperOutputFilter.cleanDetailed("Сделай ревью кода. Спасибо за просмотр!")
        #expect(tail.text == "Сделай ревью кода.")
        #expect(tail.rules == ["filter.trailingSentence.prefix"])
        #expect(WhisperOutputFilter.cleanDetailed("и прочие вещи Субтитры,").rules == ["filter.trailingWord"])
        #expect(WhisperOutputFilter.cleanDetailed("да да да да").rules == ["filter.loop"])
        #expect(WhisperOutputFilter.cleanDetailed("Обычный текст без проблем.").rules.isEmpty)
    }

    /// A long dictation is never dropped as a whole by a prefix rule (only short fragments are).
    @Test func longTextStartingLikeAStockPhraseIsKept() {
        let long = "Спасибо за внимание к этому багу, давай теперь разберём, почему диктовка иногда теряется и что с этим делать дальше"
        #expect(WhisperOutputFilter.clean(long) == long)
    }

    // MARK: Stock phrases the user really says

    /// Whole dictations that are also stock phrases Whisper invents on silence. Said aloud they must
    /// survive; with no voice in the audio they are dropped; unknown audio keeps them.
    static let spokenStockPhrases = [
        "Спасибо.", "Спасибо!", "Пока.", "Пока-пока!", "Конец.", "Thank you.", "Thanks!", "Bye.",
        "Спасибо за внимание.", "До новых встреч!", "Всем пока!", "Продолжение следует.",
        "Спасибо за просмотр!", "Подписывайтесь на канал.", "Музыка.", "Тишина.", "Смех.",
        "Озвучка готова, отправляю.", "Переведено.", "Озвучено.", "Корректор.",
        "Корректор, а что скажешь?", "Субтитры по умолчанию выключены.", "Субтитры от Димы готовы.",
        "www.example.com", "Translated by me, reviewed by Anna.", "Transcribed by hand.",
        "See you next time.",
    ]

    @Test(arguments: spokenStockPhrases)
    func keepsStockPhraseSaidAloud(_ text: String) {
        #expect(WhisperOutputFilter.clean(text, hasVoice: { true }) == text)
        #expect(WhisperOutputFilter.clean(text) == text, "no audio evidence: keep the words")
    }

    @Test func dropsStockPhraseOnAudioWithoutVoice() {
        for text in ["Спасибо.", "Пока.", "Конец.", "Thank you.", "Продолжение следует...", "Спасибо за внимание.",
                     "Музыка", "Хм.", "you", "www.zvukisubtitrov.ru",
                     "Субтитры Zanis,"] { // real output on 30 s of brown noise
            #expect(WhisperOutputFilter.clean(text, hasVoice: { false }) == "", "\(text)")
        }
    }

    /// Credits nobody dictates go on text alone, voice or not (Whisper writes them over music/speech too).
    @Test func dropsCreditsWhateverTheAudio() {
        for text in ["Субтитры сделал DimaTorzok", "Субтитры создавал DimaTorzok.", "Редактор субтитров А.Семкин Корректор А.Егорова",
                     "Субтитры.", "Subtitles by the Amara.org community", "...", "Субтитры подготовил Иванов"] {
            #expect(WhisperOutputFilter.clean(text, hasVoice: { true }) == "", "\(text)")
            #expect(WhisperOutputFilter.clean(text) == "", "\(text)")
        }
    }

    /// An ordinary closing sentence after real speech is the user's, not an invented outro.
    @Test func keepsOrdinaryClosingSentence() {
        for text in ["Отправь отчёт до пятницы. Спасибо.", "Созвонимся завтра. Пока!", "Вот и всё. Конец.",
                     "Please review the PR. Thank you.", "Доклад окончен. Спасибо за внимание."] {
            #expect(WhisperOutputFilter.clean(text) == text, "\(text)")
            #expect(WhisperOutputFilter.clean(text, hasVoice: { true }) == text, "\(text)")
        }
    }

    /// The voicing check runs only when a whole-output stock phrase needs it.
    @Test func asksForVoiceOnlyWhenNeeded() {
        var asked = 0
        _ = WhisperOutputFilter.clean("Обычный текст без проблем.", hasVoice: { asked += 1; return true })
        _ = WhisperOutputFilter.clean("Субтитры сделал DimaTorzok", hasVoice: { asked += 1; return true })
        #expect(asked == 0)
        _ = WhisperOutputFilter.clean("Спасибо.", hasVoice: { asked += 1; return true })
        #expect(asked == 1)
    }
}

/// Whisper's stock phrases in the languages added with «Мои языки».
@Suite struct MultilingualOutputFilterTests {
    @Test func dropsCredits() {
        #expect(WhisperOutputFilter.clean("Subtítulos realizados por la comunidad de Amara.org") == "")
        #expect(WhisperOutputFilter.clean("Untertitel im Auftrag des ZDF, 2021") == "")
        // The glued "Amara.org" is cut first; the leftover "Untertitel der" goes on audio without a voice.
        #expect(WhisperOutputFilter.clean("Untertitel der Amara.org-Community", hasVoice: { false }) == "")
        #expect(WhisperOutputFilter.clean("Sous-titres réalisés par la communauté d'Amara.org") == "")
        #expect(WhisperOutputFilter.clean("Legendas pela comunidade Amara.org") == "")
    }

    @Test func dropsTrailingOutroAfterSpeech() {
        #expect(WhisperOutputFilter.clean("Envía el informe mañana. ¡Gracias por ver!") == "Envía el informe mañana.")
        #expect(WhisperOutputFilter.clean("Schick den Bericht morgen. Danke fürs Zuschauen!") == "Schick den Bericht morgen.")
        #expect(WhisperOutputFilter.clean("Envoie le rapport demain. Merci d'avoir regardé !") == "Envoie le rapport demain.")
        #expect(WhisperOutputFilter.clean("Mande o relatório amanhã. Obrigado por assistir!") == "Mande o relatório amanhã.")
    }

    @Test func ordinaryWordsNeedSilence() {
        // «Gracias» said aloud stays; on audio without a voice it goes.
        #expect(WhisperOutputFilter.clean("Gracias.", hasVoice: { true }) == "Gracias.")
        #expect(WhisperOutputFilter.clean("Gracias.", hasVoice: { false }) == "")
        #expect(WhisperOutputFilter.clean("Muchas gracias por la ayuda.") == "Muchas gracias por la ayuda.")
    }
}

/// Ordinary speech that looks like a stock phrase must survive.
@Suite struct MultilingualFalsePositiveTests {
    @Test(arguments: [
        "Bitte aktiviere die Untertitel.",
        "Wir sehen uns am Montag. Bis zum nächsten Mal!",
        "Te mando los datos. Gracias por verificarlo.",
        "Suscríbete al boletín.",
        "Abonnez-vous à notre newsletter.",
        "Untertitel von Netflix sind oft falsch.",
        "Legendas por favor.",
    ])
    func survives(_ text: String) {
        #expect(WhisperOutputFilter.clean(text) == text)
        #expect(WhisperOutputFilter.clean(text, hasVoice: { true }) == text)
    }

    @Test func realHallucinationsStillGo() {
        #expect(WhisperOutputFilter.clean("Te mando los datos. ¡Gracias por ver!") == "Te mando los datos.")
        #expect(WhisperOutputFilter.clean("Untertitel im Auftrag des ZDF, 2021") == "")
        #expect(WhisperOutputFilter.clean("Suscríbete.", hasVoice: { false }) == "")
        #expect(WhisperOutputFilter.clean("Bis zum nächsten Mal!", hasVoice: { false }) == "")
    }
}

/// Which language the vocabulary prompt is framed in.
@Suite struct PromptFramingTests {
    @Test func framing() {
        // Forced language: its own framing.
        #expect(WhisperPrompt.framingLanguage(requested: "de", candidates: ["de"]) == "de")
        // Detected window: its own language, except English while Russian is in play.
        #expect(WhisperPrompt.framingLanguage(decoding: "es", candidates: ["en", "es", "ru"]) == "es")
        #expect(WhisperPrompt.framingLanguage(decoding: "en", candidates: ["en", "es", "ru"]) == "ru")
        #expect(WhisperPrompt.framingLanguage(decoding: "en", candidates: ["en", "es"]) == "en")
        #expect(WhisperPrompt.framingLanguage(decoding: "ru", candidates: ["en", "ru"]) == "ru")
        #expect(WhisperPrompt.sentence(terms: ["useEffect"], language: "es") == " Términos: useEffect.")
        #expect(WhisperPrompt.sentence(terms: ["useEffect"], language: "ru") == " Разработчик диктует задачи. Термины: useEffect.")
    }
}

/// Real hallucinations that must go, and the speech next to them that must stay.
@Suite struct MultilingualRecheckTests {
    @Test func hallucinationsGo() {
        #expect(WhisperOutputFilter.clean("Ставьте лайки и подписывайтесь на канал.", hasVoice: { false }) == "")
        #expect(WhisperOutputFilter.clean("Отправь отчёт. Ставьте лайки и подписывайтесь на канал.") == "Отправь отчёт.")
        #expect(WhisperOutputFilter.clean("Спасибо за просмотры!", hasVoice: { false }) == "")
        #expect(WhisperOutputFilter.clean("Untertitelung des ZDF, 2020") == "")
        #expect(WhisperOutputFilter.clean("Sous-titres réalisés para la communauté d'Amara.org") == "")
        #expect(WhisperOutputFilter.clean("Envoie le rapport demain. Sous-titrage ST' 501") == "Envoie le rapport demain.")
        #expect(WhisperOutputFilter.clean("Subtítulos por la comunidad de Amara.org") == "")
        #expect(WhisperOutputFilter.clean("Untertitel der Amara.org-Community") == "")
        #expect(WhisperOutputFilter.clean("¡Gracias por ver!", hasVoice: { false }) == "")
        #expect(WhisperOutputFilter.clean("Te mando los datos. ¡Gracias por ver!") == "Te mando los datos.")
        #expect(WhisperOutputFilter.clean("Envoie le rapport. Merci d'avoir regardé !") == "Envoie le rapport.")
    }

    @Test(arguments: [
        "Gracias por ver el informe.",
        "Merci d'avoir regardé le dossier.",
        "Te mando los datos. Gracias por ver el informe.",
        "Envoie le rapport. Merci d'avoir regardé le dossier.",
        "Bitte aktiviere die Untertitel.",
        "Wir sehen uns am Montag. Bis zum nächsten Mal!",
        "Te mando los datos. Gracias por verificarlo.",
        "Suscríbete al boletín.",
        "Abonnez-vous à notre newsletter.",
        "Untertitel von Netflix sind oft falsch.",
        "Legendas por favor.",
    ])
    func speechStays(_ text: String) {
        #expect(WhisperOutputFilter.clean(text) == text)
        #expect(WhisperOutputFilter.clean(text, hasVoice: { true }) == text)
    }
}

/// «Субтитры создавал DimaTorzok» in the middle of long dictations: a credit at
/// the end of a window other than the last lands mid-text after joining, where the end-of-text rules miss it.
@Suite struct WindowJoinFilterTests {
    @Test func creditEndingAMiddleWindowGoes() {
        let joined = WhisperOutputFilter.joinWindows([
            "Первое окно, тут я говорю про отчёт Субтитры создавал DimaTorzok.",
            "Субтитры сделал DimaTorzok",
            "А это второе окно. Продолжение следует.",
            "Третье окно, и всё.",
        ])
        #expect(joined.text == "Первое окно, тут я говорю про отчёт А это второе окно. Третье окно, и всё.")
        #expect(joined.rules == ["filter.window1.gluedCredit", "filter.window2.all.prefix",
                                 "filter.window3.trailingSentence.prefix"])
    }

    @Test func speechInWindowsStays() {
        let texts = ["Включи субтитры.", "Спасибо.", "Кто субтитры сделал к этому видео?", "Пока"]
        let joined = WhisperOutputFilter.joinWindows(texts)
        #expect(joined.text == texts.joined(separator: " "))
        #expect(joined.rules.isEmpty)
    }

    /// The last window is left to the whole-output filter (it knows whether the audio has a voice).
    @Test func lastWindowUntouched() {
        let joined = WhisperOutputFilter.joinWindows(["Текст.", "Субтитры сделал DimaTorzok"])
        #expect(joined.text == "Текст. Субтитры сделал DimaTorzok")
        #expect(WhisperOutputFilter.clean(joined.text) == "Текст.")
    }
}

/// «ДИНАМИЧНАЯ МУЗЫКА» pasted into dictations, mostly over pauses. Whisper writes sound
/// captions in capitals (Russian subtitle style), and dictated speech never comes out all caps.
@Suite struct SoundCaptionTests {
    @Test func dropsCapsCaptionAsWholeOutput() {
        for text in ["ДИНАМИЧНАЯ МУЗЫКА", "ДИНАМИЧНАЯ МУЗЫКА.", "СПОКОЙНАЯ МУЗЫКА", "МУЗЫКА", "СМЕХ",
                     "АПЛОДИСМЕНТЫ", "[музыка]", "(Смех)", "[MUSIC]", "МРАЧНАЯ МУЗЫКА ТРЕВОЖНАЯ МУЗЫКА"] {
            #expect(WhisperOutputFilter.clean(text, hasVoice: { true }) == "", "\(text)")
        }
        #expect(WhisperOutputFilter.cleanDetailed("ДИНАМИЧНАЯ МУЗЫКА").rules == ["filter.soundCaption"])
    }

    @Test func dropsCapsCaptionInsideSpeech() {
        #expect(WhisperOutputFilter.clean("Отправь отчёт до пятницы ДИНАМИЧНАЯ МУЗЫКА") == "Отправь отчёт до пятницы")
        #expect(WhisperOutputFilter.clean("Отправь отчёт ДИНАМИЧНАЯ МУЗЫКА.") == "Отправь отчёт.")
        #expect(WhisperOutputFilter.clean("Первое. ДИНАМИЧНАЯ МУЗЫКА. Второе.") == "Первое. Второе.")
        #expect(WhisperOutputFilter.clean("ДИНАМИЧНАЯ МУЗЫКА Привет, как дела?") == "Привет, как дела?")
        #expect(WhisperOutputFilter.clean("Ну вот [музыка] и всё") == "Ну вот и всё")
        let windows = WhisperOutputFilter.joinWindows(["Первое окно. ДИНАМИЧНАЯ МУЗЫКА", "второе окно"])
        #expect(windows.text == "Первое окно. второе окно")
    }

    @Test func keepsSpeechAboutMusicAndAcronyms() {
        for text in ["Включи динамичную музыку.", "Музыка.", "Запусти API и NASA тоже", "Отправь в ООО Ромашка",
                     "Я люблю музыку", "Смех продлевает жизнь", "Нажми OK и смех", "Открой ШУМОМЕР"] {
            #expect(WhisperOutputFilter.clean(text, hasVoice: { true }) == text, "\(text)")
        }
    }
}
