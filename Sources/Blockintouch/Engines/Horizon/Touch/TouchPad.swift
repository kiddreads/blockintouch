// The virtual controller: what the fingers hold, turned into one `horizon_ios_pad_state` a frame.

import Foundation

struct TouchPadFrame: Equatable {
    var buttons: UInt32 = 0
    var lx: Float = 0, ly: Float = 0, rx: Float = 0, ry: Float = 0, lt: Float = 0, rt: Float = 0
}

struct TouchPad {
    /// Long enough for the game to see a press and a release as two things.
    private static let minimumDown = 0.07, minimumUp = 0.05

    private struct Channel {
        var holders = 0
        var queued = 0
        var down = false
        var changed = 0.0
    }

    private var channels: [Int: Channel] = [:]
    private var sequence: [Int] = []
    private var stepping: Int?
    /// Left stick, right and up positive.
    var move = SIMD2<Float>(0, 0)
    /// The right stick held directly (the radial wheel), instead of look drags.
    var aim: SIMD2<Float>?
    /// Degrees of turn still to make: yaw right positive, pitch down positive.
    private var turn = SIMD2<Float>(0, 0)
    private var nudgeUntil = 0.0

    mutating func press(_ bit: Int) {
        var channel = channels[bit] ?? Channel()
        channel.holders += 1
        channel.queued = min(channel.queued + 1, 3)
        channels[bit] = channel
    }

    mutating func release(_ bit: Int) {
        guard var channel = channels[bit] else { return }
        channel.holders = max(channel.holders - 1, 0)
        channels[bit] = channel
    }

    mutating func pulse(_ bit: Int) {
        var channel = channels[bit] ?? Channel()
        channel.queued = min(channel.queued + 1, 4)
        channels[bit] = channel
    }

    /// Presses one after another (hotbar stepping).
    mutating func play(_ bits: [Int]) {
        sequence = bits
        stepping = nil
    }

    mutating func addTurn(yaw: Float, pitch: Float) {
        // Capped so a fast swipe doesn't keep turning long after the finger stops.
        turn.x = min(max(turn.x + yaw, -60), 60)
        turn.y = min(max(turn.y + pitch, -45), 45)
    }

    /// A tilt too small to see that tells Horizon the pad is playing, which puts its own touch
    /// buttons away.
    mutating func nudge(at now: Double) { nudgeUntil = now + 0.1 }

    /// Lets go of everything held; taps already asked for still play.
    mutating func letGo() {
        for bit in channels.keys { channels[bit]?.holders = 0 }
        move = .zero
        aim = nil
        turn = .zero
    }

    mutating func reset() { self = TouchPad() }

    var isIdle: Bool {
        sequence.isEmpty && stepping == nil && move == .zero && aim == nil && turn == .zero && nudgeUntil == 0
            && channels.values.allSatisfy { !$0.down && $0.queued == 0 && $0.holders == 0 }
    }

    mutating func frame(now: Double, elapsed: Double, bindings: TouchBindings) -> TouchPadFrame {
        if let bit = stepping {
            let channel = channels[bit] ?? Channel()
            if !channel.down && channel.queued == 0 && now - channel.changed >= Self.minimumUp { stepping = nil }
        }
        if stepping == nil, !sequence.isEmpty {
            stepping = sequence.removeFirst()
            pulse(stepping!)
        }

        var out = TouchPadFrame()
        for (bit, value) in channels {
            var channel = value
            if !channel.down && channel.queued > 0 && now - channel.changed >= Self.minimumUp {
                channel.down = true
                channel.queued -= 1
                channel.changed = now
            } else if channel.down && now - channel.changed >= Self.minimumDown && (channel.holders == 0 || channel.queued > 0) {
                channel.down = false
                channel.changed = now
            }
            channels[bit] = channel
            guard channel.down else { continue }
            out.buttons |= 1 << UInt32(bit)
            if bit == 6 { out.lt = 1 }
            if bit == 7 { out.rt = 1 }
        }
        out.lx = move.x
        out.ly = move.y

        if let aim {
            out.rx = aim.x
            out.ry = aim.y
        } else if let tilt = tilt(elapsed: Float(elapsed), bindings: bindings) {
            out.rx = tilt.x
            out.ry = tilt.y
        } else if now < nudgeUntil {
            out.rx = bindings.lookDeadzone + 0.012
        }
        if now >= nudgeUntil { nudgeUntil = 0 }
        return out
    }

    /// The right stick is a rate: Horizon turns `radial(stick)` squared in length × 200°/s of yaw
    /// and 140°/s of pitch (`gamepad::look_delta`). This inverts that curve, so the turn made
    /// adds up to the drag, and what a fast drag can't fit in one frame follows just after.
    private mutating func tilt(elapsed: Float, bindings: TouchBindings) -> SIMD2<Float>? {
        guard (turn.x * turn.x + turn.y * turn.y).squareRoot() > 0.05 else {
            turn = .zero
            return nil
        }
        let top = SIMD2<Float>(200, 140) * bindings.lookSpeed
        var share = turn / 0.05 / top
        var length = (share.x * share.x + share.y * share.y).squareRoot()
        if length > 1 {
            share /= length
            length = 1
        }
        guard length > 0 else { return nil }
        var made = share * top * elapsed
        if abs(made.x) > abs(turn.x) { made.x = turn.x }
        if abs(made.y) > abs(turn.y) { made.y = turn.y }
        turn -= made
        let raw = bindings.lookDeadzone + length.squareRoot() * (1 - bindings.lookDeadzone)
        var stick = share / length * raw
        stick.y = -stick.y
        if bindings.invertX { stick.x = -stick.x }
        if bindings.invertY { stick.y = -stick.y }
        return stick
    }
}
