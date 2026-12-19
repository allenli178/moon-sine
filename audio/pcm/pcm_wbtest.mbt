///|
test "audio error variants" {
  let errors : Array[AudioError] = [
    AudioError::UnsupportedFormat("mp3"),
    AudioError::TruncatedInput(0, 4),
    AudioError::InvalidHeader("x"),
    AudioError::UnsupportedChannels(3),
    AudioError::UnsupportedSampleRate(0),
    AudioError::EmptyInput,
  ]
  assert_eq(errors.length(), 6)
}
