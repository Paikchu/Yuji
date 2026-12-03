enum DictationDraft {
  static func text(from transcript: String) -> String {
    // Wait for the full utterance: a later chunk may contain a correction or close a quotation.
    DictationList.apply(to: DictationCorrection.apply(to: transcript))
  }
}
