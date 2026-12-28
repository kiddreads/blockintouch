#if canImport(UIKit) && canImport(GameController)
import Foundation
import GameController

/// Hands the current game controller to Horizon, which can't see pads on iOS by itself.
@MainActor
final class HorizonPadBridge: NSObject {
    private static var shared: HorizonPadBridge?
    private let library: HorizonRuntime.Library
    private var controller: GCController?

    private init(library: HorizonRuntime.Library) {
        self.library = library
        super.init()
    }

    static func start(_ library: HorizonRuntime.Library) {
        guard shared == nil else { return }
        let bridge = HorizonPadBridge(library: library)
        shared = bridge
        NotificationCenter.default.addObserver(bridge, selector: #selector(changed),
                                               name: .GCControllerDidBecomeCurrent, object: nil)
        NotificationCenter.default.addObserver(bridge, selector: #selector(changed),
                                               name: .GCControllerDidDisconnect, object: nil)
        NotificationCenter.default.addObserver(bridge, selector: #selector(changed),
                                               name: .GCControllerDidConnect, object: nil)
        bridge.changed()
    }

    @objc private func changed() {
        let current = GCController.current ?? GCController.controllers().first { $0.extendedGamepad != nil }
        guard current !== controller else { return }
        controller?.extendedGamepad?.valueChangedHandler = nil
        controller = current
        guard let current, let pad = current.extendedGamepad else {
            library.padDisconnected?()
            return
        }
        let name = current.vendorName ?? current.productCategory
        name.withCString { library.padConnected?(Self.family(current.productCategory), $0) }
        let send = library.padState
        pad.valueChangedHandler = { gamepad, _ in Self.report(gamepad, to: send) }
        Self.report(pad, to: send)
    }

    /// Horizon's families: 0 Xbox, 1 PlayStation, 2 Nintendo, else unknown.
    private static func family(_ category: String) -> Int32 {
        if category.contains("Xbox") { return 0 }
        if category.contains("Dual") { return 1 }
        if category.contains("Switch") || category.contains("Joy-Con") { return 2 }
        return -1
    }

    private nonisolated static func report(_ pad: GCExtendedGamepad, to send: HorizonRuntime.PadState?) {
        // In Horizon's button order.
        let pressed: [Bool] = [
            pad.buttonA.isPressed, pad.buttonB.isPressed, pad.buttonX.isPressed, pad.buttonY.isPressed,
            pad.leftShoulder.isPressed, pad.rightShoulder.isPressed,
            pad.leftTrigger.isPressed, pad.rightTrigger.isPressed,
            pad.buttonOptions?.isPressed ?? false, pad.buttonMenu.isPressed,
            pad.leftThumbstickButton?.isPressed ?? false, pad.rightThumbstickButton?.isPressed ?? false,
            pad.dpad.up.isPressed, pad.dpad.down.isPressed, pad.dpad.left.isPressed, pad.dpad.right.isPressed,
        ]
        var buttons: UInt32 = 0
        for (bit, down) in pressed.enumerated() where down { buttons |= 1 << bit }
        send?(buttons,
              pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value,
              pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value,
              pad.leftTrigger.value, pad.rightTrigger.value)
    }
}
#endif
