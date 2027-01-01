import CoreGraphics
import XCTest

/// Записывает всё, что маршрутизатор просит сделать на Mac.
final class RecordingInput: InputSink, MediaControl, AppControl {
    var log = [String]()
    var dockAvailable = true

    func move(dx: Int, dy: Int) { log.append("move \(dx) \(dy)") }
    func scroll(dx: Int, dy: Int) { log.append("scroll \(dx) \(dy)") }
    func button(_ button: MouseButton, down: Bool, clicks: Int) { log.append("button \(button) \(down ? "down" : "up") \(clicks)") }
    func key(_ code: UInt16, _ modifiers: Modifiers) { log.append("key \(code) \(modifiers.symbols)") }
    func text(_ string: String) { log.append("text \(string)") }
    func hold(_ modifiers: Modifiers) { log.append("hold \(modifiers.symbols)") }
    func releaseAll() { log.append("release") }
    func dock(_ notification: String) -> Bool {
        if dockAvailable { log.append("dock \(notification)") }
        return dockAvailable
    }
    func sleepDisplay() { log.append("sleep") }
    func mediaKey(_ key: MediaKey) { log.append("media \(key.rawValue)") }
    func setVolume(_ percent: Int) { log.append("volume \(percent)") }
    func selectOutput(_ id: UInt32) { log.append("output \(id)") }
    func activateSafari(then: @escaping () -> Void) {
        log.append("safari")
        then()
    }
    func music(_ command: MusicCommand) { log.append("music \(command)") }
    func speakers(_ command: SpeakerCommand) { log.append("speakers \(command)") }
    func app(_ command: AppCommand) { log.append("app \(command)") }
    func window(_ action: WindowAction) { log.append("window \(action.rawValue)") }
}

final class CommandTests: XCTestCase {
    func testPointerCommandsAreCompact() throws {
        XCTAssertEqual(try Command.move(dx: -3, dy: 258).encoded(), Data([0x01, 0xFF, 0xFD, 0x01, 0x02]))
        XCTAssertEqual(try Command.scroll(dx: 0, dy: -1).encoded().count, 5)
        XCTAssertEqual(try Command.button(.right, down: true, clicks: 2).encoded(), Data([0x03, 1, 1, 2]))
    }

    func testCommandsRoundTrip() throws {
        let commands: [Command] = [
            .move(dx: .min, dy: .max), .scroll(dx: 12, dy: -340), .button(.middle, down: false, clicks: 1),
            .modifiers([.command, .shift]), .zoom(magnify: true), .system(.missionControl),
            .key(code: 8, modifiers: .command), .text("Привет, Mac! 👋\n"),
            .media(.playPause), .volume(55), .output(97), .safari(.reopenTab), .safariOpen("apple.com"),
            .speakers(.refresh), .speakers(.select("Кухня")), .music(.refresh), .music(.airplay(name: "Гостиная", selected: true)), .music(.airplayVolume(name: "Кухня", volume: 30)),
            .app(.refresh), .app(.activate("com.apple.Safari")), .app(.hide("a.b")), .app(.quit("a.b")), .app(.icon("a.b")),
            .window(.leftHalf), .window(.close),
        ]
        for command in commands {
            XCTAssertEqual(try Command(decoding: command.encoded()), command)
            XCTAssertEqual(try Message(decoding: Message.command(command).encoded()), .command(command))
        }
        let statuses: [Message] = [
            .system(SystemStatus(accessibility: true)),
            .audio(AudioStatus(volume: 40, muted: false, outputs: [AudioOutput(id: 97, name: "Динамики", kind: .builtIn)], current: 97)),
            .audio(AudioStatus(volume: nil, muted: true, outputs: [], current: 0)),
            .speakers(SpeakerStatus(available: true, speakers: [Speaker(name: "Кухня", selected: true)])),
            .music(MusicStatus(running: true, permitted: true, playing: true, title: "Песня", artist: "Автор",
                               devices: [AirPlayDevice(name: "HomePod", kind: "HomePod", selected: true, volume: 35)])),
        ]
        let large = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0) })
        let more: [Message] = [
            .apps(AppsStatus(apps: [MacApp(id: "com.apple.Safari", name: "Safari", running: true, active: true),
                                    MacApp(id: "com.apple.mail", name: "Почта", running: false)])),
            .icon(id: "com.apple.Safari", png: large), .icon(id: "a", png: Data()),
        ]
        XCTAssertThrowsError(try Message.icon(id: "a", png: Data(count: Wire.maxIcon)).encoded(), "слишком большой значок не кодируется")
        XCTAssertThrowsError(try Message(decoding: Data([0x61, 5, 0x41])), "обрезанный идентификатор значка")
        XCTAssertNoThrow(try FrameDecoder.frame(Data(count: Wire.maxFrame)))
        for status in statuses + more {
            XCTAssertEqual(try Message(decoding: status.encoded()), status)
        }
    }

    func testMalformedCommandsAreRejected() {
        for bytes: [UInt8] in [[], [0x01, 0, 0], [0x03, 9, 1, 1], [0x03, 0, 2, 1], [0x03, 0, 1, 0], [0x7F], [0x7F, 0x7B], [0x55, 1]] {
            XCTAssertThrowsError(try Command(decoding: Data(bytes)), "\(bytes)")
        }
        XCTAssertThrowsError(try Command(decoding: Data([0x7F]) + Data(#"{"system":{"_0":"rm -rf"}}"#.utf8)))
    }

    func testRouterMapsCommandsToInput() {
        let input = RecordingInput()
        let router = CommandRouter(input: input, media: input, apps: input)
        router.perform(.move(dx: 5, dy: -2))
        router.perform(.scroll(dx: 0, dy: 30))
        router.perform(.button(.left, down: true, clicks: 2))
        router.perform(.modifiers(.option))
        router.perform(.zoom(magnify: true))
        router.perform(.zoom(magnify: false))
        router.perform(.system(.spaceRight))
        router.perform(.system(.missionControl))
        router.perform(.system(.lockScreen))
        router.perform(.system(.sleepDisplay))
        router.reset()
        XCTAssertEqual(input.log, [
            "move 5 -2", "scroll 0 30", "button left down 2", "hold ⌥", "key 24 ⌘", "key 27 ⌘", "key 124 ⌃",
            "dock com.apple.expose.awake", "key 12 ⌃⌘", "sleep", "release",
        ])
    }

    func testRouterTypesKeysAndText() {
        let input = RecordingInput()
        let router = CommandRouter(input: input, media: input, apps: input)
        router.perform(.key(code: KeyCode.letter("v"), modifiers: .command))
        router.perform(.key(code: KeyCode.function[4], modifiers: []))
        router.perform(.text("Привет"))
        router.perform(.text(String(repeating: "я", count: 1000)))
        XCTAssertEqual(input.log.prefix(3), ["key 9 ⌘", "key 96 ", "text Привет"])
        XCTAssertEqual(input.log.last?.count, 5 + Command.maxTextLength, "слишком длинный текст обрезается")
    }

    func testRouterControlsMediaAndSafari() {
        let input = RecordingInput()
        let router = CommandRouter(input: input, media: input, apps: input)
        router.perform(.media(.next))
        router.perform(.volume(250))
        router.perform(.output(42))
        router.perform(.safari(.back))
        router.perform(.safari(.previousTab))
        router.perform(.safariOpen("  apple.com\nrm  "))
        router.perform(.safariOpen("   "))
        router.perform(.music(.refresh))
        XCTAssertEqual(input.log, [
            "media next", "volume 100", "output 42", "safari", "key 33 ⌘", "safari", "key 48 ⌃⇧",
            "safari", "key 37 ⌘", "text apple.com rm", "key 36 ", "music refresh",
        ])
        for action in SafariAction.allCases {
            XCTAssertNotEqual(CommandRouter.shortcut(for: action).0, 0, "\(action)")
        }
    }

    func testRouterControlsAppsAndWindows() {
        let input = RecordingInput()
        let router = CommandRouter(input: input, media: input, apps: input)
        router.perform(.app(.activate("com.apple.Safari")))
        router.perform(.window(.rightHalf))
        router.perform(.window(.nextWindow))
        XCTAssertEqual(input.log, ["app activate(\"com.apple.Safari\")", "window rightHalf", "key 50 ⌘"])
    }

    func testWindowLayoutGeometry() {
        // Рабочая область 1440×875 под строкой меню высотой 25.
        let visible = CGRect(x: 0, y: 25, width: 1441, height: 875)
        let current = CGRect(x: 300, y: 200, width: 800, height: 600)
        let left = WindowLayout.frame(.leftHalf, visible: visible, current: current)!
        let right = WindowLayout.frame(.rightHalf, visible: visible, current: current)!
        XCTAssertEqual(left, CGRect(x: 0, y: 25, width: 720, height: 875))
        XCTAssertEqual(right, CGRect(x: 720, y: 25, width: 721, height: 875), "половины делят экран без зазора и наложения")
        XCTAssertEqual(WindowLayout.frame(.maximize, visible: visible, current: current), visible)
        XCTAssertEqual(WindowLayout.frame(.center, visible: visible, current: current), CGRect(x: 321, y: 163, width: 800, height: 600))
        let huge = CGRect(x: 0, y: 0, width: 3000, height: 2000)
        XCTAssertEqual(WindowLayout.frame(.center, visible: visible, current: huge), visible, "окно больше экрана ужимается до рабочей области")
        XCTAssertNil(WindowLayout.frame(.minimize, visible: visible, current: current))

        // Главный экран 1440×900; второй экран 1920×1080 стоит справа и выше на 180.
        XCTAssertEqual(WindowLayout.flipped(CGRect(x: 0, y: 0, width: 1440, height: 875), primaryHeight: 900), CGRect(x: 0, y: 25, width: 1440, height: 875))
        let second = WindowLayout.flipped(CGRect(x: 1440, y: 0, width: 1920, height: 1080), primaryHeight: 900)
        XCTAssertEqual(second, CGRect(x: 1440, y: -180, width: 1920, height: 1080))
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900), second]
        XCTAssertEqual(WindowLayout.screen(for: CGRect(x: 1300, y: 100, width: 800, height: 600), among: screens), second, "экран определяется по центру окна")
        XCTAssertEqual(WindowLayout.screen(for: CGRect(x: -5000, y: 0, width: 10, height: 10), among: screens), screens[0])
        XCTAssertNil(WindowLayout.screen(for: current, among: []))
    }

    func testDockItemsParsing() {
        let value: [[String: Any]] = [
            ["tile-data": ["bundle-identifier": "com.apple.Safari", "file-label": "Safari", "file-data": ["_CFURLString": "file:///Applications/Safari.app/"]]],
            ["tile-data": ["bundle-identifier": "com.apple.Safari", "file-label": "Повтор"]],
            ["tile-data": ["file-label": "Без идентификатора"]],
            ["tile-data": ["bundle-identifier": "com.apple.mail"]],
            ["прочее": 1],
        ]
        let items = WindowLayout.dockItems(value)
        XCTAssertEqual(items.map(\.id), ["com.apple.Safari", "com.apple.mail"])
        XCTAssertEqual(items[0].name, "Safari")
        XCTAssertEqual(items[0].url?.path, "/Applications/Safari.app")
        XCTAssertEqual(items[1].name, "com.apple.mail")
        XCTAssertTrue(WindowLayout.dockItems(nil).isEmpty)
        XCTAssertTrue(WindowLayout.dockItems("мусор").isEmpty)
    }

    func testMusicStatusParsingAndLiteralEscaping() {
        let output = "playing\nПесня\nАвтор\nКомпьютер\tcomputer\ttrue\t80\nГостиная\tHomePod\tfalse\t35\nмусор"
        let status = MusicController.parse(output)
        XCTAssertTrue(status.playing)
        XCTAssertEqual(status.title, "Песня")
        XCTAssertEqual(status.devices, [AirPlayDevice(name: "Компьютер", kind: "computer", selected: true, volume: 80),
                                        AirPlayDevice(name: "Гостиная", kind: "HomePod", selected: false, volume: 35)])
        XCTAssertEqual(MusicController.parse("stopped\n\n").devices, [])
        XCTAssertFalse(MusicController.parse("").playing)
        XCTAssertEqual(MusicController.literal(#"A" & (do shell script "x") & "\"#), #""A\" & (do shell script \"x\") & \"\\""#,
                       "кавычки и обратная косая черта в имени не выходят за пределы строки")
    }

    func testMusicCommandsForUnknownDevicesAreIgnored() {
        let music = MusicController()
        var called = false
        music.setSelected(#"" & (do shell script "id") & ""#, true) { called = true }
        music.setVolume("Неизвестная колонка", 50) { called = true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertFalse(called, "имя, которого не было в ответе «Музыки», в сценарий не попадает")
    }

    func testSafariVideoPauseUsesMediaKeyAndSpeakersReachMediaServices() {
        let input = RecordingInput()
        let router = CommandRouter(input: input, media: input, apps: input)
        router.perform(.safari(.videoPlayPause))
        router.perform(.speakers(.select("Кухня")))
        XCTAssertEqual(input.log, ["media playPause", "speakers select(\"Кухня\")"],
                       "пробел попал бы в адресную строку, если курсор стоит в ней")
    }

    func testRouterClampsClickCount() {
        let input = RecordingInput()
        let router = CommandRouter(input: input, media: input, apps: input)
        router.perform(.button(.left, down: true, clicks: 200))
        router.perform(.button(.left, down: false, clicks: 0))
        XCTAssertEqual(input.log.count, 2)
        XCTAssertTrue(input.log[0].contains("3") && input.log[1].contains("1"), "\(input.log)")
    }

    func testKeyCodesFollowPhysicalKeysInBothLayouts() {
        XCTAssertEqual(KeyCode.code(for: "c"), 8)
        XCTAssertEqual(KeyCode.code(for: "C"), 8)
        XCTAssertEqual(KeyCode.code(for: "с"), 8, "русская «с» находится на клавише C")
        XCTAssertEqual(KeyCode.code(for: "Я"), KeyCode.letter("z"))
        XCTAssertEqual(KeyCode.code(for: " "), KeyCode.space)
        XCTAssertNil(KeyCode.code(for: "€"))
        XCTAssertEqual(KeyCode.function.count, 12)
    }

    func testRouterFallsBackToShortcutsWithoutDock() {
        let input = RecordingInput()
        input.dockAvailable = false
        let router = CommandRouter(input: input, media: input, apps: input)
        router.perform(.system(.missionControl))
        router.perform(.system(.appExpose))
        router.perform(.system(.showDesktop))
        XCTAssertEqual(input.log, ["key 126 ⌃", "key 125 ⌃", "key 103 "])
    }
}

final class TrackpadEngineTests: XCTestCase {
    private var engine: TrackpadEngine!
    private var commands = [Command]()
    private var feedback = [TrackpadEngine.Feedback]()

    override func setUp() {
        engine = TrackpadEngine()
        commands = []
        feedback = []
        engine.emit = { [unowned self] in commands.append($0) }
        engine.feedback = { [unowned self] in feedback.append($0) }
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    private var pointerTravel: (dx: Int, dy: Int) {
        commands.reduce((0, 0)) { sum, command in
            if case .move(let dx, let dy) = command { return (sum.0 + Int(dx), sum.1 + Int(dy)) }
            return sum
        }
    }

    private var scrollTravel: (dx: Int, dy: Int) {
        commands.reduce((0, 0)) { sum, command in
            if case .scroll(let dx, let dy) = command { return (sum.0 + Int(dx), sum.1 + Int(dy)) }
            return sum
        }
    }

    /// Ведёт пальцы из начальных точек на `step` за кадр.
    private func drag(_ ids: [Int], from start: [CGPoint], step: [CGPoint], frames: Int, at time: inout TimeInterval) {
        for frame in 1...frames {
            time += 1.0 / 60
            var points = [Int: CGPoint]()
            for (index, id) in ids.enumerated() {
                points[id] = point(start[index].x + step[index].x * CGFloat(frame), start[index].y + step[index].y * CGFloat(frame))
            }
            engine.moved(points, time: time)
        }
    }

    func testOneFingerMovesPointerInFingerDirection() {
        var time = 10.0
        engine.began(1, at: point(100, 100), time: time)
        drag([1], from: [point(100, 100)], step: [point(4, -2)], frames: 30, at: &time)
        engine.ended(1, time: time)
        XCTAssertGreaterThan(pointerTravel.dx, 60)
        XCTAssertLessThan(pointerTravel.dy, -30)
        XCTAssertFalse(commands.contains { if case .button = $0 { return true } else { return false } }, "движение не щёлкает")
    }

    func testFastMovementIsAccelerated() {
        var time = 0.0
        engine.began(1, at: .zero, time: time)
        drag([1], from: [.zero], step: [point(1, 0)], frames: 100, at: &time)
        engine.ended(1, time: time)
        let slow = pointerTravel.dx
        commands = []
        time += 5
        engine.began(2, at: .zero, time: time)
        drag([2], from: [.zero], step: [point(20, 0)], frames: 5, at: &time)
        engine.ended(2, time: time)
        XCTAssertGreaterThan(pointerTravel.dx, slow * 2, "тот же путь быстрым движением уводит указатель дальше")
    }

    func testPointerSpeedSetting() {
        var time = 0.0
        engine.settings.speed = 2
        engine.began(1, at: .zero, time: time)
        drag([1], from: [.zero], step: [point(3, 0)], frames: 20, at: &time)
        engine.ended(1, time: time)
        let fast = pointerTravel.dx
        commands = []
        engine.settings.speed = 1
        time += 5
        engine.began(1, at: .zero, time: time)
        drag([1], from: [.zero], step: [point(3, 0)], frames: 20, at: &time)
        XCTAssertEqual(Double(fast), Double(pointerTravel.dx) * 2, accuracy: 4)
    }

    func testTapClicksAndDoubleTapDoubleClicks() {
        engine.began(1, at: point(50, 50), time: 1)
        engine.ended(1, time: 1.08)
        XCTAssertEqual(commands, [.button(.left, down: true, clicks: 1), .button(.left, down: false, clicks: 1)])
        engine.began(2, at: point(52, 51), time: 1.2)
        engine.ended(2, time: 1.27)
        XCTAssertEqual(commands.suffix(2), [.button(.left, down: true, clicks: 2), .button(.left, down: false, clicks: 2)])
        XCTAssertEqual(feedback, [.click, .click])
    }

    func testTapToClickCanBeDisabled() {
        engine.settings.tapToClick = false
        engine.began(1, at: point(50, 50), time: 1)
        engine.ended(1, time: 1.08)
        XCTAssertTrue(commands.isEmpty)
    }

    func testSlowTouchIsNotAClick() {
        engine.began(1, at: point(50, 50), time: 1)
        engine.ended(1, time: 1.45)
        XCTAssertTrue(commands.isEmpty)
    }

    func testTwoFingerTapIsRightClick() {
        engine.began(1, at: point(50, 50), time: 1)
        engine.began(2, at: point(120, 55), time: 1.01)
        engine.ended(1, time: 1.1)
        engine.ended(2, time: 1.12)
        XCTAssertEqual(commands, [.button(.right, down: true, clicks: 1), .button(.right, down: false, clicks: 1)])
    }

    func testThreeFingerTapIsMiddleClick() {
        for id in 1...3 { engine.began(id, at: point(CGFloat(id) * 60, 50), time: 1) }
        for id in 1...3 { engine.ended(id, time: 1.1) }
        XCTAssertEqual(commands, [.button(.middle, down: true, clicks: 1), .button(.middle, down: false, clicks: 1)])
    }

    func testTwoFingersScrollNaturally() {
        var time = 0.0
        engine.began(1, at: point(100, 100), time: time)
        engine.began(2, at: point(180, 100), time: time)
        drag([1, 2], from: [point(100, 100), point(180, 100)], step: [point(0, 5), point(0, 5)], frames: 20, at: &time)
        XCTAssertGreaterThan(scrollTravel.dy, 150, "пальцы вниз — содержимое вниз")
        XCTAssertEqual(pointerTravel.dx, 0)
        XCTAssertEqual(pointerTravel.dy, 0)

        commands = []
        engine.cancelled()
        engine.settings.naturalScroll = false
        engine.began(1, at: point(100, 100), time: time)
        engine.began(2, at: point(180, 100), time: time)
        drag([1, 2], from: [point(100, 100), point(180, 100)], step: [point(0, 5), point(0, 5)], frames: 20, at: &time)
        XCTAssertLessThan(scrollTravel.dy, -150)
    }

    func testScrollContinuesWithInertiaAndStopsOnTouch() {
        var time = 0.0
        engine.began(1, at: point(100, 100), time: time)
        engine.began(2, at: point(180, 100), time: time)
        drag([1, 2], from: [point(100, 100), point(180, 100)], step: [point(0, 8), point(0, 8)], frames: 15, at: &time)
        engine.ended(1, time: time)
        engine.ended(2, time: time)
        let before = scrollTravel.dy
        XCTAssertTrue(engine.needsTicks)
        for _ in 0..<30 {
            time += 1.0 / 60
            engine.tick(time)
        }
        XCTAssertGreaterThan(scrollTravel.dy, before + 50, "прокрутка продолжается по инерции")
        engine.began(3, at: point(10, 10), time: time)
        let stopped = scrollTravel.dy
        engine.ended(3, time: time + 1)
        for _ in 0..<10 {
            time += 1.0 / 60
            engine.tick(time)
        }
        XCTAssertEqual(scrollTravel.dy, stopped, "касание останавливает инерцию")
        for _ in 0..<600 where engine.needsTicks {
            time += 1.0 / 60
            engine.tick(time)
        }
        XCTAssertFalse(engine.needsTicks, "инерция затухает")
    }

    func testPinchZooms() {
        var time = 0.0
        engine.began(1, at: point(150, 200), time: time)
        engine.began(2, at: point(200, 200), time: time)
        drag([1, 2], from: [point(150, 200), point(200, 200)], step: [point(-4, 0), point(4, 0)], frames: 20, at: &time)
        XCTAssertGreaterThanOrEqual(commands.filter { $0 == .zoom(magnify: true) }.count, 3)
        XCTAssertFalse(commands.contains(.zoom(magnify: false)))
        XCTAssertEqual(scrollTravel.dy, 0)
        drag([1, 2], from: [point(70, 200), point(280, 200)], step: [point(4, 0), point(-4, 0)], frames: 20, at: &time)
        XCTAssertGreaterThanOrEqual(commands.filter { $0 == .zoom(magnify: false) }.count, 3)
    }

    func testThreeFingerSwipes() {
        let cases: [(CGPoint, SystemAction)] = [
            (point(0, -6), .missionControl), (point(0, 6), .appExpose), (point(-6, 0), .spaceRight), (point(6, 0), .spaceLeft),
        ]
        var time = 0.0
        for (step, action) in cases {
            commands = []
            let start = [point(100, 300), point(170, 300), point(240, 300)]
            for (index, origin) in start.enumerated() { engine.began(index, at: origin, time: time) }
            drag([0, 1, 2], from: start, step: [step, step, step], frames: 20, at: &time)
            for index in 0..<3 { engine.ended(index, time: time) }
            XCTAssertEqual(commands, [.system(action)], "жест срабатывает ровно один раз")
            time += 2
        }
    }

    func testTapThenDragHoldsButton() {
        var time = 1.0
        engine.began(1, at: point(50, 50), time: time)
        engine.ended(1, time: time + 0.08)
        time += 0.2
        engine.began(2, at: point(50, 50), time: time)
        drag([2], from: [point(50, 50)], step: [point(3, 0)], frames: 10, at: &time)
        XCTAssertEqual(commands.filter { $0 == .button(.left, down: true, clicks: 1) }.count, 2, "щелчок и нажатие для перетаскивания")
        XCTAssertGreaterThan(pointerTravel.dx, 10)
        XCTAssertNotEqual(commands.last, .button(.left, down: false, clicks: 1), "кнопка удерживается, пока палец на трекпаде")
        engine.ended(2, time: time)
        XCTAssertEqual(commands.last, .button(.left, down: false, clicks: 1))
    }

    func testLongPressStartsDrag() {
        engine.began(1, at: point(50, 50), time: 1)
        XCTAssertTrue(engine.needsTicks)
        engine.tick(1.3)
        XCTAssertTrue(commands.isEmpty)
        engine.tick(1.6)
        XCTAssertEqual(commands, [.button(.left, down: true, clicks: 1)])
        XCTAssertEqual(feedback, [.dragStart])
        var time = 1.6
        drag([1], from: [point(50, 50)], step: [point(0, 3)], frames: 10, at: &time)
        XCTAssertGreaterThan(pointerTravel.dy, 10)
        engine.ended(1, time: time)
        XCTAssertEqual(commands.last, .button(.left, down: false, clicks: 1))
    }

    func testCancelReleasesHeldButton() {
        engine.began(1, at: point(50, 50), time: 1)
        engine.tick(1.6)
        engine.cancelled()
        XCTAssertEqual(commands, [.button(.left, down: true, clicks: 1), .button(.left, down: false, clicks: 1)])
        XCTAssertFalse(engine.needsTicks)
    }

    func testFingerLeftAfterScrollDoesNotMovePointer() {
        var time = 0.0
        engine.began(1, at: point(100, 100), time: time)
        engine.began(2, at: point(180, 100), time: time)
        drag([1, 2], from: [point(100, 100), point(180, 100)], step: [point(0, 5), point(0, 5)], frames: 10, at: &time)
        engine.ended(2, time: time)
        drag([1], from: [point(100, 150)], step: [point(5, 5)], frames: 10, at: &time)
        XCTAssertEqual(pointerTravel.dx, 0)
    }
}

final class LayoutTests: XCTestCase {
    private func button(_ title: String, _ size: ButtonSize = .small) -> RemoteButton {
        RemoteButton(title: title, symbol: "star", command: .media(.playPause), size: size)
    }

    func testPackerPlacesMixedSizesWithoutOverlap() {
        let slots = GridPacker.pack([.large, .small, .small, .wide, .small, .wide, .large], columns: 4)
        XCTAssertEqual(slots, [
            GridSlot(column: 0, row: 0, width: 2, height: 2), GridSlot(column: 2, row: 0, width: 1, height: 1),
            GridSlot(column: 3, row: 0, width: 1, height: 1), GridSlot(column: 2, row: 1, width: 2, height: 1),
            GridSlot(column: 0, row: 2, width: 1, height: 1), GridSlot(column: 1, row: 2, width: 2, height: 1),
            GridSlot(column: 0, row: 3, width: 2, height: 2),
        ])
        XCTAssertEqual(GridPacker.rows(slots), 5)
        var cells = Set<[Int]>()
        for slot in slots {
            for row in slot.row..<slot.row + slot.height {
                for column in slot.column..<slot.column + slot.width {
                    XCTAssertTrue(cells.insert([row, column]).inserted, "ячейка занята дважды")
                    XCTAssertLessThan(column, 4)
                }
            }
        }
        XCTAssertEqual(GridPacker.pack([.wide, .large], columns: 1).map(\.width), [1, 1], "кнопка не шире сетки")
        XCTAssertTrue(GridPacker.pack([], columns: 4).isEmpty)
        XCTAssertEqual(GridPacker.rows([]), 0)
    }

    func testGridFramesAndNearest() {
        let slots = GridPacker.pack([.small, .wide, .large], columns: 4)
        let frames = slots.map { GridPacker.frame($0, width: 430, columns: 4, spacing: 10, rowHeight: 70) }
        XCTAssertEqual(frames[0], CGRect(x: 0, y: 0, width: 100, height: 70))
        XCTAssertEqual(frames[1], CGRect(x: 110, y: 0, width: 210, height: 70))
        XCTAssertEqual(frames[2], CGRect(x: 0, y: 80, width: 210, height: 150))
        XCTAssertEqual(GridPacker.height(rows: 3, rowHeight: 70, spacing: 10), 230)
        XCTAssertEqual(GridPacker.nearest(to: CGPoint(x: 200, y: 30), in: frames), 1)
        XCTAssertEqual(GridPacker.nearest(to: CGPoint(x: 90, y: 200), in: frames), 2)
        XCTAssertNil(GridPacker.nearest(to: .zero, in: []))
    }

    func testReorderTargetFollowsFingerWithoutOscillation() {
        // Макет «Медиа»: большая кнопка, четыре маленьких справа от неё, ниже — широкие.
        var sizes: [ButtonSize] = [.large, .small, .small, .small, .small, .wide, .wide]
        func best(_ index: Int, _ point: CGPoint) -> Int {
            GridPacker.bestPosition(for: index, sizes: sizes, columns: 4, width: 430, spacing: 10, rowHeight: 70, point: point)
        }
        func frame(_ index: Int) -> CGRect {
            GridPacker.frame(GridPacker.pack(sizes, columns: 4)[index], width: 430, columns: 4, spacing: 10, rowHeight: 70)
        }
        XCTAssertEqual(best(4, CGPoint(x: frame(4).midX + 3, y: frame(4).midY - 2)), 4, "без движения кнопка остаётся на месте")
        XCTAssertEqual(best(4, CGPoint(x: frame(1).midX, y: frame(1).midY)), 1, "маленькая кнопка встаёт на место соседней")

        // Палец над широкой кнопкой в третьем ряду. Упаковка плотная, поэтому маленькая кнопка туда не встанет
        // (освободившаяся ячейка заполняется первой), но должна подойти как можно ближе и там остаться.
        let finger = CGPoint(x: 60, y: 195)
        var index = 4
        var moves = 0
        let before = hypot(frame(4).midX - finger.x, frame(4).midY - finger.y)
        while true {
            let target = best(index, finger)
            if target == index { break }
            sizes.insert(sizes.remove(at: index), at: target)
            index = target
            moves += 1
            XCTAssertLessThan(moves, 5, "перестановка не зацикливается")
        }
        XCTAssertEqual(moves, 1)
        XCTAssertLessThan(hypot(frame(index).midX - finger.x, frame(index).midY - finger.y), before, "кнопка стала ближе к пальцу")
        XCTAssertEqual(best(index, finger), index, "повторный расчёт ничего не меняет")
        XCTAssertEqual(best(99, finger), 99)
    }

    func testLibraryEditing() {
        var library = LayoutLibrary(layouts: [RemoteLayout(name: "Первый", buttons: [button("a"), button("b"), button("c")])])
        let ids = library.current.buttons.map(\.id)
        library.move(ids[0], to: 2)
        XCTAssertEqual(library.current.buttons.map(\.title), ["b", "c", "a"])
        library.move(ids[0], to: -5)
        library.move(ids[2], to: 99)
        XCTAssertEqual(library.current.buttons.map(\.title), ["a", "b", "c"])
        library.move(UUID(), to: 0)

        var changed = library.current.buttons[1]
        changed.title = "новая"
        changed.size = .large
        library.update(changed)
        XCTAssertEqual(library.current.buttons[1], changed)
        library.remove(ids[0])
        XCTAssertEqual(library.current.buttons.map(\.title), ["новая", "c"])
        library.append(button("d"))
        XCTAssertEqual(library.current.buttons.count, 3)

        library.rename("   ")
        XCTAssertEqual(library.current.name, "Первый", "пустое название не принимается")
        library.rename("  Гостиная  ")
        XCTAssertEqual(library.current.name, "Гостиная")
        library.setColumns(99)
        XCTAssertEqual(library.current.columns, 5)
        library.setColumns(0)
        XCTAssertEqual(library.current.columns, 3)
    }

    func testLibraryLayoutsAndLimits() {
        var library = LayoutLibrary(layouts: [])
        XCTAssertEqual(library.layouts.count, 1, "библиотека не бывает пустой")
        let first = library.current.id
        library.append(button("a"))
        library.duplicateCurrent()
        XCTAssertEqual(library.layouts.map(\.name), ["Мой пульт", "Мой пульт 2"])
        XCTAssertNotEqual(library.current.id, first, "копия становится текущей")
        XCTAssertNotEqual(library.current.buttons[0].id, library.layouts[0].buttons[0].id, "у копии свои идентификаторы кнопок")
        library.select(first)
        XCTAssertEqual(library.current.id, first)
        library.select(UUID())
        XCTAssertEqual(library.current.id, first)
        library.deleteCurrent()
        XCTAssertEqual(library.layouts.map(\.name), ["Мой пульт 2"])
        library.deleteCurrent()
        XCTAssertEqual(library.layouts.count, 1)
        XCTAssertTrue(library.current.buttons.isEmpty, "последний макет очищается, а не исчезает")

        for _ in 0..<30 { library.add(RemoteLayout(name: "Ещё", buttons: [])) }
        XCTAssertEqual(library.layouts.count, LayoutLibrary.maxLayouts)
        XCTAssertEqual(Set(library.layouts.map(\.name)).count, LayoutLibrary.maxLayouts, "названия не повторяются")
        for _ in 0..<100 { library.append(button("x")) }
        XCTAssertEqual(library.current.buttons.count, LayoutLibrary.maxButtons)
    }

    func testLibraryPersistence() {
        var library = LayoutLibrary.standard
        library.select(library.layouts[2].id)
        library.append(RemoteButton(title: "Привет", symbol: "text.cursor", command: .text("Привет!"), size: .wide, tint: .purple))
        let restored = LayoutLibrary(data: library.data)
        XCTAssertEqual(restored, library)
        XCTAssertEqual(restored.current.name, "Презентация")
        XCTAssertEqual(LayoutLibrary(data: nil).layouts.map(\.name), ["Медиа", "Браузер", "Презентация", "Рабочий стол"])
        XCTAssertEqual(LayoutLibrary(data: Data("мусор".utf8)).layouts.count, 4, "нечитаемые данные заменяются стандартным набором")
    }

    func testCatalogIsConsistent() {
        var seen = Set<String>()
        for group in ActionCatalog.groups {
            XCTAssertFalse(group.items.isEmpty)
            for item in group.items {
                XCTAssertTrue(seen.insert(group.title + item.id).inserted, "повтор в каталоге: \(item.title)")
                XCTAssertEqual(ActionCatalog.describe(item.command).isEmpty, false)
                XCTAssertEqual(try Command(decoding: item.command.encoded()), item.command)
            }
        }
        XCTAssertEqual(ActionCatalog.describe(.media(.next)), "Медиа · Следующая")
        XCTAssertEqual(ActionCatalog.describe(.key(code: KeyCode.letter("k"), modifiers: [.command, .shift])), "Клавиши · ⇧⌘K")
        XCTAssertEqual(ActionCatalog.describe(.text("Привет")), "Текст · Привет")
        XCTAssertEqual(Set(ActionCatalog.keys.map(\.code)).count, ActionCatalog.keys.count, "коды клавиш не повторяются")
        for preset in ActionCatalog.presets {
            XCTAssertFalse(preset.buttons.isEmpty)
            XCTAssertEqual(Set(preset.buttons.map(\.id)).count, preset.buttons.count)
        }
    }
}

extension TrackpadEngineTests {
    func testSingleUpdatePointerAndScroll() {
        engine.began(1, at: .zero, time: 0)
        engine.moved([1: point(20, -8)], time: 0.02)
        engine.ended(1, time: 0.03)
        XCTAssertGreaterThan(pointerTravel.dx, 0)
        XCTAssertLessThan(pointerTravel.dy, 0)
        commands = []
        engine.began(1, at: .zero, time: 1)
        engine.began(2, at: point(40, 0), time: 1)
        engine.moved([1: point(-20, 10), 2: point(20, 10)], time: 1.02)
        XCTAssertEqual(commands, [.scroll(dx: -44, dy: 22)])
    }

    func testCancelledTapCannotArmNextDrag() {
        engine.began(1, at: .zero, time: 0)
        engine.ended(1, time: 0.01)
        engine.cancelled()
        commands = []
        engine.began(2, at: .zero, time: 0.1)
        engine.moved([2: point(20, 0)], time: 0.12)
        XCTAssertEqual(commands.count, 1)
        XCTAssertGreaterThan(pointerTravel.dx, 0)
    }

    func testThirdFingerCancelsOldScrollMomentum() {
        engine.began(1, at: .zero, time: 0)
        engine.began(2, at: point(40, 0), time: 0)
        engine.moved([1: point(0, 15), 2: point(40, 15)], time: 0.01)
        engine.moved([1: point(0, 30), 2: point(40, 30)], time: 0.02)
        engine.began(3, at: point(80, 30), time: 0.03)
        commands = []
        engine.ended(3, time: 0.04)
        engine.ended(2, time: 0.05)
        engine.ended(1, time: 0.06)
        engine.tick(0.08)
        XCTAssertTrue(commands.isEmpty)
        XCTAssertFalse(engine.needsTicks)
    }

    func testDesktopFlushesLastDeltaAndFractions() {
        var motion = RelativeMotion()
        XCTAssertEqual(motion.step(point(1.25, -1.25), time: 1, final: false), .move(dx: 2, dy: -2))
        XCTAssertNil(motion.step(point(1, -1), time: 1.008, final: false))
        XCTAssertEqual(motion.step(point(0.25, -0.25), time: 1.009, final: true), .move(dx: 3, dy: -3))
        XCTAssertNil(motion.step(.zero, time: 2, final: true))
    }
}

extension CommandTests {
    func testKeyboardControlCharactersAndUnicode() throws {
        for (text, code) in [("\r", KeyCode.returnKey), ("\r\n", KeyCode.returnKey), ("\n", KeyCode.returnKey),
                             ("\t", KeyCode.tab), ("\u{1b}", KeyCode.escape), ("\u{8}", KeyCode.delete),
                             ("\u{7f}", KeyCode.delete)] {
            XCTAssertEqual(KeyboardInput.key(for: text, held: .shift), code)
        }
        XCTAssertEqual(KeyboardInput.key(for: "с", held: .command), 8)
        XCTAssertEqual(KeyboardInput.key(for: "C", held: .command), 8)
        let input = RecordingInput()
        let router = CommandRouter(input: input, media: input, apps: input)
        for text in ["ё", "Привет", "Hello", "àèéìòù", "È", "👋🏽"] {
            XCTAssertNil(KeyboardInput.key(for: text, held: []))
            let sequence = KeyboardInput.sequence(.text(text), held: .option)
            XCTAssertEqual(sequence, [.modifiers([]), .text(text)])
            for item in sequence { router.perform(try Command(decoding: item.encoded())) }
            XCTAssertEqual(input.log.suffix(2), ["hold ", "text " + text])
        }
    }

    func testShortcutConsumesModifiersOnce() {
        let command = Command.key(code: KeyCode.letter("z"), modifiers: .command)
        XCTAssertEqual(KeyboardInput.sequence(command, held: .shift),
                       [.key(code: 6, modifiers: [.shift, .command]), .modifiers([])])
        XCTAssertEqual(KeyboardInput.sequence(.system(.spaceRight), held: .option),
                       [.modifiers([]), .system(.spaceRight)])
        let click = Command.button(.left, down: true, clicks: 1)
        XCTAssertEqual(KeyboardInput.sequence(click, held: .shift), [click])
    }
}
