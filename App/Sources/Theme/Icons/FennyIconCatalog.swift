import CoreGraphics

/// Every icon the app draws. Paths marked «site» are copied verbatim from
/// the fenny.app icon set (24×24); the rest are drawn on the same grid in
/// the same hand: single line, round ends, generous negative space.
enum FennyIconName: String, CaseIterable, Sendable {
    // Dictation (the site's Hold fn / Speak / Release)
    case fnKey, mic, waveform, keyboard
    // Navigation & settings
    case gear, sliders, chart, book, history, clock, shield, lock, info
    // Actions
    case paste, refresh, report, copy, check, trash, pencil, xmark, search, download
    case arrowDown, chevronRight, chevronUpDown
    // Marks
    case laptop, sparkle
    // Status
    case checkCircle, circle, warning, alertCircle
    // Misc
    case accessibility, lang, globe, chip, speed, textLines, eyeOff, mail, send

    var elements: [IconElement] {
        switch self {
        // site: Icon.key — the fn key cap («Hold fn»)
        case .fnKey: [.rect(x: 4, y: 4, w: 16, h: 16, r: 4),
                      .path("M9 15v-4.5q0-1.5 1.5-1.5M8 12h2.5M13 15v-3.5m0 .8q1.6-1.6 3.2 0V15")]
        // site: Icon.mic («Speak»)
        case .mic: [.rect(x: 9, y: 3.5, w: 6, h: 11, r: 3),
                    .path("M5.5 11.5a6.5 6.5 0 0 0 13 0M12 18v2.5")]
        case .waveform: [.path("M4 11v2M7.5 8.5v7M11 5v14M14.5 8v8M18 10v4M20.5 11.5v1")]
        case .keyboard: [.rect(x: 3, y: 6, w: 18, h: 12, r: 2.5),
                         .path("M6.5 9.6h.01M9.25 9.6h.01M12 9.6h.01M14.75 9.6h.01M17.5 9.6h.01M6.5 12.4h.01M9.25 12.4h.01M12 12.4h.01M14.75 12.4h.01M17.5 12.4h.01M8.5 15.2h7")]

        case .gear: [.path("M12.96 5.77L13.99 3.94L16.29 4.89L15.73 6.92L17.08 8.27L19.11 7.71L20.06 10.01L18.23 11.04L18.23 12.96L20.06 13.99L19.11 16.29L17.08 15.73L15.73 17.08L16.29 19.11L13.99 20.06L12.96 18.23L11.04 18.23L10.01 20.06L7.71 19.11L8.27 17.08L6.92 15.73L4.89 16.29L3.94 13.99L5.77 12.96L5.77 11.04L3.94 10.01L4.89 7.71L6.92 8.27L8.27 6.92L7.71 4.89L10.01 3.94L11.04 5.77Z"),
                     .circle(cx: 12, cy: 12, r: 2.6)]
        case .sliders: [.path("M4 7h5M13 7h7M4 12h10M18 12h2M4 17h3M11 17h9"),
                        .circle(cx: 11, cy: 7, r: 2), .circle(cx: 16, cy: 12, r: 2), .circle(cx: 9, cy: 17, r: 2)]
        case .chart: [.path("M4 20h16M7.5 16.5v-4M12 16.5v-9M16.5 16.5v-6.5")]
        // site: Icon.book
        case .book: [.path("M5 5.5A1.5 1.5 0 0 1 6.5 4H19v13H6.5A1.5 1.5 0 0 0 5 18.5zm0 13A1.5 1.5 0 0 0 6.5 20H19"),
                     .path("M9 8h6M9 11h4")]
        case .history: [.path("M4.5 12a7.5 7.5 0 1 0 2.2-5.3L4.5 8.9"), .path("M4.5 5v3.9h3.9"),
                        .path("M12 8.5V12l2.5 1.7")]
        // site: Icon.clock
        case .clock: [.circle(cx: 12, cy: 12, r: 8), .path("M12 8v4l3 2")]
        // site: Icon.shield
        case .shield: [.path("M12 3.5 19 6v5.5q0 6-7 9-7-3-7-9V6z"), .path("m9 12 2 2 4-4")]
        case .lock: [.rect(x: 5, y: 10.5, w: 14, h: 10, r: 2.5), .path("M8 10.5V8a4 4 0 0 1 8 0v2.5"),
                     .path("M12 14.5v2")]
        case .info: [.circle(cx: 12, cy: 12, r: 8), .path("M12 11v5"), .fillCircle(cx: 12, cy: 8, r: 0.9)]

        case .paste: [.path("M9 14 4.5 9.5 9 5"), .path("M4.5 9.5H14a5.5 5.5 0 0 1 0 11h-3")]
        // The site's «cycle» doodle, redrawn on the 24 grid.
        case .refresh: [.path("M18.5 9.5A7 7 0 0 0 6.3 7.5"), .path("M6 4v3.8h3.8"),
                        .path("M5.5 14.5a7 7 0 0 0 12.2 2"), .path("M18 20v-3.8h-3.8")]
        // site: Icon.chat with a «!»
        case .report: [.path("M5 5h14a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1h-8l-4 3.5V16H5a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1Z"),
                       .path("M12 8v3.5"), .fillCircle(cx: 12, cy: 13.6, r: 0.9)]
        case .copy: [.rect(x: 8.5, y: 8.5, w: 11, h: 11, r: 2),
                     .path("M15.5 8.5V6A1.5 1.5 0 0 0 14 4.5H6A1.5 1.5 0 0 0 4.5 6v8A1.5 1.5 0 0 0 6 15.5h2.5")]
        // site: Icon.check / trash / note
        case .check: [.path("m5 12.5 4.5 4.5L19 7.5")]
        case .trash: [.path("M5 7h14M10 7V5h4v2M7 7l1 12h8l1-12")]
        case .pencil: [.path("M15.5 4.5 19 8l-9.5 9.5H6V14z")]
        case .xmark: [.path("M6.5 6.5l11 11M17.5 6.5l-11 11")]
        case .search: [.circle(cx: 11, cy: 11, r: 6), .path("m15.5 15.5 4 4")]
        // The site's «download» doodle on the 24 grid.
        case .download: [.path("M12 4v11M7.5 10.5 12 15l4.5-4.5"),
                         .path("M5 16.5v2A1.5 1.5 0 0 0 6.5 20h11a1.5 1.5 0 0 0 1.5-1.5v-2")]
        case .arrowDown: [.path("M12 5v14m-6-6 6 6 6-6")]
        case .chevronRight: [.path("m10 7 5 5-5 5")]
        case .chevronUpDown: [.path("m8.5 9.5 3.5-3.5 3.5 3.5M8.5 14.5l3.5 3.5 3.5-3.5")]

        case .laptop: [.rect(x: 5, y: 5.5, w: 14, h: 10, r: 1.5), .path("M3 18.5h18")]
        // site: Icon.sparkle
        case .sparkle: [.path("M12 4q.8 5.2 6 6-5.2.8-6 6-.8-5.2-6-6 5.2-.8 6-6Z"),
                        .path("M18.5 15.5q.3 2 2.5 2.5-2.2.4-2.5 2.5-.3-2.1-2.5-2.5 2.2-.5 2.5-2.5Z")]

        case .checkCircle: [.circle(cx: 12, cy: 12, r: 8), .path("m8.6 12.3 2.4 2.4 4.4-4.8")]
        case .circle: [.circle(cx: 12, cy: 12, r: 8)]
        case .warning: [.path("M10.7 5.2a1.5 1.5 0 0 1 2.6 0l7 12.3a1.5 1.5 0 0 1-1.3 2.2H5a1.5 1.5 0 0 1-1.3-2.2Z"),
                        .path("M12 10v3.5"), .fillCircle(cx: 12, cy: 16.4, r: 0.9)]
        case .alertCircle: [.circle(cx: 12, cy: 12, r: 8), .path("M12 7.8v4.7"), .fillCircle(cx: 12, cy: 15.8, r: 0.9)]

        case .accessibility: [.circle(cx: 12, cy: 12, r: 8.5), .fillCircle(cx: 12, cy: 7.6, r: 1.1),
                              .path("M8 10.2 12 11l4-.8M12 11v3M12 14l-2 3.3M12 14l2 3.3")]
        // site: Icon.lang
        case .lang: [.path("M4 6h8M8 4v2m-3 0q1 5 6 7m-1-7q-1 5-6 8"), .path("m12 20 4-9 4 9m-6.6-3h5.2")]
        case .globe: [.circle(cx: 12, cy: 12, r: 8), .path("M4 12h16"),
                      .path("M12 4c-2.4 2.2-3.5 5-3.5 8s1.1 5.8 3.5 8c2.4-2.2 3.5-5 3.5-8s-1.1-5.8-3.5-8Z")]
        // site: Icon.chip
        case .chip: [.rect(x: 6, y: 6, w: 12, h: 12, r: 2), .rect(x: 9.5, y: 9.5, w: 5, h: 5, r: 1),
                     .path("M9 3v3m6-3v3M9 18v3m6-3v3M3 9h3m-3 6h3m12-6h3m-3 6h3")]
        case .speed: [.path("M4.5 16.5a7.5 7.5 0 1 1 15 0"), .path("M12 16.5l3.2-4.2"),
                      .path("M7.2 11.2l.9.7M12 8.5v1.2M16.8 11.2l-.9.7")]
        case .textLines: [.path("M4 6.5h16M4 10.5h11M4 14.5h16M4 18.5h9")]
        // site: Icon.eyeOff / mail
        case .eyeOff: [.path("M3 12s3.5-6 9-6 9 6 9 6-3.5 6-9 6-9-6-9-6Z"), .circle(cx: 12, cy: 12, r: 2.5),
                       .path("M4 4l16 16")]
        case .mail: [.rect(x: 3.5, y: 5.5, w: 17, h: 13, r: 2), .path("m4 7 8 6 8-6")]
        case .send: [.path("M20 4 3.5 10.5l6.8 3.2L13.5 20.5Z"), .path("M10.3 13.7 20 4")]
        }
    }
}
