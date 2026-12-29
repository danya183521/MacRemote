import Foundation

/// Виртуальные коды клавиш macOS (физическое расположение ANSI).
enum KeyCode {
    static let returnKey: UInt16 = 36, tab: UInt16 = 48, space: UInt16 = 49, delete: UInt16 = 51, escape: UInt16 = 53
    static let forwardDelete: UInt16 = 117, home: UInt16 = 115, end: UInt16 = 119, pageUp: UInt16 = 116, pageDown: UInt16 = 121
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    static let equal: UInt16 = 24, minus: UInt16 = 27, grave: UInt16 = 50
    static let leftBracket: UInt16 = 33, rightBracket: UInt16 = 30
    /// F1…F12 по порядку.
    static let function: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]

    private static let ansi: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
        "n": 45, "m": 46, ".": 47, "`": 50, " ": 49,
    ]
    /// Русская раскладка ЙЦУКЕН на тех же физических клавишах: ⌘+«с» должно сработать как ⌘C.
    private static let cyrillic = Dictionary(uniqueKeysWithValues: zip("йцукенгшщзхъфывапролджэячсмитьбю", "qwertyuiop[]asdfghjkl;'zxcvbnm,."))

    /// Клавиша, на которой находится символ, — чтобы сочетания с модификаторами не зависели от раскладки iPhone.
    static func code(for character: Character) -> UInt16? {
        guard let lower = character.lowercased().first else { return nil }
        return ansi[lower] ?? cyrillic[lower].flatMap { ansi[$0] }
    }

    /// Клавиша с латинской буквой или цифрой — для записи сочетаний в коде: `KeyCode.letter("c")`.
    static func letter(_ character: Character) -> UInt16 {
        ansi[character] ?? 0
    }
}

/// Управляющие символы из UIKeyInput должны пройти тем же путём, что и кнопки.
enum KeyboardInput {
    static func key(for text: String, held: Modifiers) -> UInt16? {
        switch text {
        case "\n", "\r", "\r\n": return KeyCode.returnKey
        case "\t": return KeyCode.tab
        case "\u{8}", "\u{7f}": return KeyCode.delete
        case "\u{1b}": return KeyCode.escape
        default:
            guard !held.isEmpty, text.count == 1, let character = text.first else { return nil }
            return KeyCode.code(for: character)
        }
    }

    /// Модификаторы действуют на одну клавишу. Готовые системные действия
    /// и буквальный текст не должны наследовать их на стороне Mac.
    static func sequence(_ command: Command, held: Modifiers) -> [Command] {
        guard !held.isEmpty else { return [command] }
        switch command {
        case .key(let code, let extra):
            return [.key(code: code, modifiers: held.union(extra)), .modifiers([])]
        case .text, .system, .safari, .safariOpen, .window:
            return [.modifiers([]), command]
        default: return [command]
        }
    }
}
