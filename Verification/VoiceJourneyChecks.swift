// swiftc Sources/{Shortcut,BottomPanel,Overlay}.swift Verification/VoiceJourneyChecks.swift -o /tmp/yuji-journey && /tmp/yuji-journey
import AppKit

enum DraftDelivery {
  case inserted, pasteRequested, unverifiedRewriteCopied, unverifiedSkillPaste, unchanged
  case partiallyPasted, copied, copyFailed, clipboardChanged
}

@main struct VoiceJourneyChecks {
  static func main() {
    for rate in [60, 120] {
      let dt = CGFloat(1) / CGFloat(rate)
      var journey = VoiceJourney()
      func waitForFrames(_ count: Int) {
        for _ in 0..<count { journey.advance(dt) }
      }
      waitForFrames(rate * 30)
      precondition(journey.position == 0)
      for completed in 1...3 {
        let stage = VoiceStage.recognizing(completed: completed, total: 3)
        let previous = journey.position
        journey.reach(stage)
        waitForFrames(1)
        precondition(previous < journey.position && journey.position < stage.stop)
        waitForFrames(rate * 30)
        precondition(journey.position == stage.stop)
      }
      journey.reach(.composing)
      waitForFrames(rate)
      let writing = journey.position
      journey.reach(.recognizing(completed: 1, total: 3))
      waitForFrames(rate * 60)
      precondition(journey.position == writing && writing < VoiceStage.delivering.stop)
      journey.reach(.delivering)
      waitForFrames(rate)
      precondition(journey.position == VoiceStage.delivering.stop)
      print("PASS at \(rate) Hz: no drift, no regression, segment and delivery stops")
    }
  }
}
