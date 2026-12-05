import Testing
@testable import Core

struct TouchSequenceDetectorTests {
    private func hand(_ count: Int, dx: Float = 0) -> [TrackpadTouch] {
        (0..<count).map { TrackpadTouch(id: Int32($0), x: 0.1 + Float($0) * 0.15 + dx, y: 0.5) }
    }

    @Test func fiveFingerTap() {
        var detector = TouchSequenceDetector()
        #expect(detector.process(hand(2), at: 0) == nil)       // fingers land one after another
        #expect(detector.process(hand(5), at: 0.03) == nil)
        #expect(detector.process(hand(5, dx: 0.01), at: 0.1) == nil)
        let sequence = detector.process([], at: 0.15)
        #expect(sequence?.fingers == 5)
        #expect(sequence?.isTap == true)
    }

    @Test func swipeAndLongPressAreNotTaps() {
        var detector = TouchSequenceDetector()
        _ = detector.process(hand(5), at: 0)
        _ = detector.process(hand(5, dx: 0.2), at: 0.1)
        #expect(detector.process([], at: 0.2)?.isTap == false)

        _ = detector.process(hand(5), at: 1)
        _ = detector.process(hand(5), at: 1.5)
        #expect(detector.process([], at: 1.6)?.isTap == false)
    }

    @Test func emptyFramesWithoutTouchAreIgnored() {
        var detector = TouchSequenceDetector()
        #expect(detector.process([], at: 0) == nil)
        #expect(detector.process([], at: 0.1) == nil)
    }

    @Test func missedLiftStartsAFreshSequence() {
        var detector = TouchSequenceDetector()
        _ = detector.process(hand(2), at: 0)
        // No empty frame arrived; much later a new five-finger tap.
        _ = detector.process(hand(5), at: 5)
        let sequence = detector.process([], at: 5.1)
        #expect(sequence?.fingers == 5)
        #expect(sequence?.isTap == true)
    }
}

@MainActor
struct TrackpadGestureServiceTests {
    @Test func tapReachesHandlerForItsFingerCount() {
        let service = TrackpadGestureService(usesDevices: false)
        var fives = 0
        var fours = 0
        let five = service.onTap(fingers: 5) { fives += 1 }
        _ = service.onTap(fingers: 4) { fours += 1 }

        service.deliver(TouchSequence(fingers: 5, duration: 0.1, movement: 0.01))
        service.deliver(TouchSequence(fingers: 5, duration: 0.8, movement: 0.01)) // too long
        #expect(fives == 1)
        #expect(fours == 0)

        service.remove(five)
        service.deliver(TouchSequence(fingers: 5, duration: 0.1, movement: 0.01))
        #expect(fives == 1)
        #expect(service.activeHandlerCount == 1)
    }
}
