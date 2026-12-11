//
//  GameControllerStore.swift
//
//  Created by Cristian Baluta on 25.08.2026.
//

@preconcurrency import Foundation
import Combine
import Observation
import GameController
import CoreHaptics

// This listens for game controllers added to your mac. You can subscribe to the buttons actions
// This works only when the window is active

extension Notification.Name {
    /// Posted while a finger moves on the controller touchpad. userInfo["position"] is a CGPoint
    /// normalized to 0...1 with the origin top-left, like the mouse position over a photo.
    static let controllerPan = Notification.Name("ro.imagin.raw.controllerPan")
}

@MainActor
final class GameControllerStore: ObservableObject {

    struct ButtonPress: Identifiable, Equatable {
        let id = UUID()
        let controllerID: ObjectIdentifier
        let button: Button
        /// `true` when the button went down, `false` when it came back up.
        let isPressed: Bool
        let timestamp = Date()

        enum Button: String, CaseIterable {
            case a
            case b
            case x
            case y
            case dpadUp
            case dpadDown
            case dpadLeft
            case dpadRight
            case leftShoulder
            case rightShoulder
            case leftTrigger
            case rightTrigger
            case menu
            case options
            case home
            case touchpad
        }
    }

    // MARK: - Public state

    @Published private(set) var controllers: [GCController] = []
    private(set) var lastButtonPress: ButtonPress?

    /// Every button going down *and* coming back up (`ButtonPress.isPressed`),
    /// useful for consumers that want an event stream. Releases matter to
    /// anything that acts while a button is held.
    let buttonPresses: AsyncStream<ButtonPress>

    // MARK: - Private

    private let continuation: AsyncStream<ButtonPress>.Continuation
    private var observers: [NSObjectProtocol] = []

    init() {
        var continuation: AsyncStream<ButtonPress>.Continuation!

        buttonPresses = AsyncStream { continuation = $0 }
        self.continuation = continuation

        refreshControllers()
        startListening()
    }

    deinit {
        continuation.finish()
//        stopObserving()
//        notificationTasks.forEach { $0.cancel() }
    }

    // MARK: - Controller discovery

    func refreshControllers() {
        controllers = GCController.controllers()
    }


    func stopObserving() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    private func startListening() {
        let nc = NotificationCenter.default

        observers.append(
            nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
                guard let controller = note.object as? GCController else {
                    return
                }
                nonisolated(unsafe) let c = controller
                MainActor.assumeIsolated { self?.addController(c) }
            }
        )
        observers.append(
            nc.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
                guard let controller = note.object as? GCController else {
                    return
                }
                nonisolated(unsafe) let c = controller
                MainActor.assumeIsolated { self?.removeController(c) }
            }
        )

//        let connected = NotificationCenter.default.notifications(named: .GCControllerDidConnect)
//        let disconnected = NotificationCenter.default.notifications(named: .GCControllerDidDisconnect)
//
//        notificationTasks.append(
////            Task { [weak self] in
//                for notification in connected {
//                    guard let self, let controller = notification.object as? GCController else {
//                        continue
//                    }
//                    self.addController(controller)
//                }
////            }
//        )
//
//        notificationTasks.append(
//            Task { [weak self] in
//                for await notification in disconnected {
//                    guard let self, let controller = notification.object as? GCController else {
//                        continue
//                    }
//                    self.removeController(controller)
//                }
//            }
//        )

        // Configure controllers that were already connected.
        for controller in GCController.controllers() {
            configure(controller)
        }
    }

    private func addController(_ controller: GCController) {
        print("added controller \(String(describing: controller.vendorName))")
        guard !controllers.contains(where: { $0 === controller }) else {
            return
        }

        controllers.append(controller)
        configure(controller)
    }

    private func removeController(_ controller: GCController) {
        print("removed controller \(String(describing: controller))")
        controllers.removeAll {
            $0 === controller
        }

        // A controller that disappears mid-press (unplugged, battery died,
        // out of range) never reports its buttons coming back up, and
        // whatever was acting on "held" would run on. Release everything.
        for button in ButtonPress.Button.allCases {
            emit(button, pressed: false, controller: controller)
        }
    }

    // MARK: - Input

    private func configure(_ controller: GCController) {
        print("🎮 CONFIGURING:", controller)

        guard let gamepad = controller.extendedGamepad else {
            print("❌ NO EXTENDED GAMEPAD")
            print("microGamepad:", controller.microGamepad as Any)
//            print("gamepad:", controller.gamepad as Any)
            return
        }

        print("✅ EXTENDED GAMEPAD FOUND")
        print("left:", gamepad.leftThumbstick)
        print("right:", gamepad.rightThumbstick)

        configureThumbsticks(gamepad)

        gamepad.buttonA.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.a, pressed: pressed, controller: controller)
        }

        gamepad.buttonB.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.b, pressed: pressed, controller: controller)
        }

        gamepad.buttonX.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.x, pressed: pressed, controller: controller)
        }

        gamepad.buttonY.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.y, pressed: pressed, controller: controller)
        }

        gamepad.dpad.up.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.dpadUp, pressed: pressed, controller: controller)
        }

        gamepad.dpad.down.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.dpadDown, pressed: pressed, controller: controller)
        }

        gamepad.dpad.left.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.dpadLeft, pressed: pressed, controller: controller)
        }

        gamepad.dpad.right.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.dpadRight, pressed: pressed, controller: controller)
        }

        gamepad.leftShoulder.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.leftShoulder, pressed: pressed, controller: controller)
        }

        gamepad.rightShoulder.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.rightShoulder, pressed: pressed, controller: controller)
        }

        gamepad.leftTrigger.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.leftTrigger, pressed: pressed, controller: controller)
        }

        gamepad.rightTrigger.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.rightTrigger, pressed: pressed, controller: controller)
        }

        if #available(iOS 14.0, macOS 11.0, tvOS 14.0, *) {
            gamepad.buttonMenu.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
                guard let controller else {
                    return
                }
                self?.emit(.menu, pressed: pressed, controller: controller)
            }

            gamepad.buttonOptions?.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
                guard let controller else {
                    return
                }
                self?.emit(.options, pressed: pressed, controller: controller)
            }
        }

        configureTouchpad(of: gamepad, controller: controller)
    }

    /// DualShock 4 / DualSense touchpad: click toggles the zoom, the finger position pans.
    private func configureTouchpad(of gamepad: GCExtendedGamepad, controller: GCController) {
        var button: GCControllerButtonInput?
        var primary: GCControllerDirectionPad?

        if let ds4 = gamepad as? GCDualShockGamepad {
            button = ds4.touchpadButton
            primary = ds4.touchpadPrimary
        } else if #available(iOS 14.5, macOS 11.3, tvOS 14.5, *), let ds5 = gamepad as? GCDualSenseGamepad {
            button = ds5.touchpadButton
            primary = ds5.touchpadPrimary
        }

        button?.pressedChangedHandler = { [weak self, weak controller] _, _, pressed in
            guard let controller else {
                return
            }
            self?.emit(.touchpad, pressed: pressed, controller: controller)
        }

        // The position is absolute (-1...1, y up) and reads (0, 0) when the finger is lifted,
        // so that exact value is ignored. Converted to the same 0...1, top-left origin space
        // as the mouse position used for panning.
        primary?.valueChangedHandler = { _, x, y in
            guard x != 0 || y != 0 else {
                return
            }
            let position = CGPoint(x: CGFloat((x + 1) / 2), y: CGFloat((1 - y) / 2))
            NotificationCenter.default.post(name: .controllerPan,
                                            object: nil,
                                            userInfo: ["position": position])
        }
    }

    private func configureThumbsticks(_ gamepad: GCExtendedGamepad) {
        gamepad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            guard let self else {
                return
            }
//            print("🕹️ LEFT:", x, y)
            self.leftStick = Stick(x: self.applyDeadZone(x), y: self.applyDeadZone(y))
        }

        gamepad.rightThumbstick.valueChangedHandler = { [weak self] _, x, y in
            guard let self else {
                return
            }
//            print("🕹️ RIGHT:", x, y)
            self.rightStick = Stick(x: self.applyDeadZone(x), y: self.applyDeadZone(y))
        }

        gamepad.dpad.valueChangedHandler = { _, x, y in
            print("dpad x: \(x), y: \(y)")
        }
    }

    struct Stick: Equatable {
        var x: Float
        var y: Float
    }

    private(set) var leftStick = Stick(x: 0, y: 0)
    private(set) var rightStick = Stick(x: 0, y: 0)

    private func applyDeadZone(_ value: Float) -> Float {
        let deadZone: Float = 0.15

        guard abs(value) > deadZone else {
            return 0
        }

        let sign: Float = value < 0 ? -1 : 1
        let magnitude = (abs(value) - deadZone) / (1 - deadZone)

        return sign * magnitude
    }


    private func emit(_ button: ButtonPress.Button, pressed: Bool, controller: GCController) {
        let press = ButtonPress(controllerID: ObjectIdentifier(controller), button: button, isPressed: pressed)
//        print(">>>>> joystick button pressed: \(press)")

        lastButtonPress = press
        continuation.yield(press)
    }
}

extension GameControllerStore {

    func setActive(_ isActive: Bool) {
        guard let controller = controllers.first else {
            return
        }
        isActive
        ? setLight(controller, red: 0.15, green: 0.5, blue: 0)
        : setLight(controller, red: 0.5, green: 0.5, blue: 0.5)
    }

    func setAlarm() {
        guard let controller = controllers.first else {
            return
        }
        setLight(controller, red: 1, green: 0, blue: 0) // red
    }

    func vibrate() {
        guard let controller = controllers.first else {
            return
        }
        guard let haptics = controller.haptics else {
            print("❌ Controller has no haptics API")
            return
        }

        print("Supported localities:", haptics.supportedLocalities)

        guard let engine = haptics.createEngine(withLocality: .handles) else {
            print("❌ Couldn't create haptic engine")
            return
        }

        do {
            try engine.start()

            let event = CHHapticEvent(eventType: .hapticTransient,
                                      parameters: [
                                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)
                                      ],
                                      relativeTime: 0
            )

            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: 0)

        } catch {
            print("❌ Haptic error:", error)
        }
    }

    /// Sets the controller LED to the label color, a dim white when there is no label.
    func setLabelColor(_ label: PhotoLabel) {
        guard let controller = controllers.first else {
            return
        }
        guard label != .noLabel else {
            setLight(controller, red: 0.04, green: 0.04, blue: 0.04)
            return
        }
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 1, a: CGFloat = 1
        #if os(macOS)
        (label.nsColor.usingColorSpace(.sRGB) ?? .white).getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        #else
        label.uiColor.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        #endif

        // The LED is very bright and mixes channels additively, so UI colors look
        // pastel on it. Keep only the hue at full saturation, then apply a gamma
        // curve so the weaker channels drop out and the color looks pure.
        let (r, g, b) = Self.rgb(hue: Double(h))
        let gamma = 2.2
        setLight(controller,
                 red: Float(pow(r, gamma)),
                 green: Float(pow(g, gamma)),
                 blue: Float(pow(b, gamma)))
    }

    /// Fully saturated, full brightness RGB for a hue in 0...1.
    private static func rgb(hue: Double) -> (Double, Double, Double) {
        let h6 = (hue - hue.rounded(.down)) * 6
        let x = 1 - abs(h6.truncatingRemainder(dividingBy: 2) - 1)
        switch Int(h6) {
            case 0:  return (1, x, 0)
            case 1:  return (x, 1, 0)
            case 2:  return (0, 1, x)
            case 3:  return (0, x, 1)
            case 4:  return (x, 0, 1)
            default: return (1, 0, x)
        }
    }

    private func setLight(_ controller: GCController, red: Float, green: Float, blue: Float) {
        controller.light?.color = GCColor(red: red, green: green, blue: blue)
    }
}
