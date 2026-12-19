///|
test "all error variants expose stable codes and messages" {
  let errors : Array[CodeAudioError] = [
    CodeAudioError::MetadataNotFound,
    CodeAudioError::MetadataTooLarge(9),
    CodeAudioError::MalformedMetadata("bad"),
    CodeAudioError::UnsupportedProfile("x"),
    CodeAudioError::UnsupportedQuantizer(8),
    CodeAudioError::InvalidHop(500),
    CodeAudioError::InvalidSampleRate(48000),
    CodeAudioError::MissingField("samples"),
    CodeAudioError::BinOutOfRange(512),
    CodeAudioError::RunTooLong(17),
    CodeAudioError::RunOutOfBounds(510, 4),
    CodeAudioError::RunCrossesBoundary(30, 4),
    CodeAudioError::InvalidQuantCode(10),
    CodeAudioError::FrameCountMismatch(1, 2),
    CodeAudioError::SampleCountMismatch(16000, 16001),
    CodeAudioError::SelfCheckFailed("snr"),
  ]
  for error in errors {
    assert_true(error.code().length() > 0)
    assert_true(error.message().length() > 0)
  }
  assert_eq(errors.length(), 16)
}
