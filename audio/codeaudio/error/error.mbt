// CodeAudio 的公开错误与诊断类型。

///|
pub(all) suberror CodeAudioError {
  MetadataNotFound
  MetadataTooLarge(Int32)
  MalformedMetadata(String)
  UnsupportedProfile(String)
  UnsupportedQuantizer(Int32)
  InvalidHop(Int32)
  InvalidSampleRate(Int32)
  MissingField(String)
  BinOutOfRange(Int32)
  RunTooLong(Int32)
  RunOutOfBounds(Int32, Int32)
  RunCrossesBoundary(Int32, Int32)
  InvalidQuantCode(Int32)
  FrameCountMismatch(Int32, Int32)
  SampleCountMismatch(Int32, Int32)
  InvalidOption(String)
  SelfCheckFailed(String)
}

///|
pub(all) enum Severity {
  Info
  Warning
}

///|
pub(all) struct Diagnostic {
  code : String
  severity : Severity
  message : String
  line : Int32
  column : Int32
}

///|
pub fn Severity::all() -> Array[Severity] {
  [Info, Warning]
}

///|
pub fn Diagnostic::new(
  code : String,
  severity : Severity,
  message : String,
  line~ : Int32 = 0,
  column~ : Int32 = 0,
) -> Diagnostic {
  { code, severity, message, line, column, }
}

///|
pub fn CodeAudioError::code(self : CodeAudioError) -> String {
  match self {
    MetadataNotFound => "MetadataNotFound"
    MetadataTooLarge(_) => "MetadataTooLarge"
    MalformedMetadata(_) => "MalformedMetadata"
    UnsupportedProfile(_) => "UnsupportedProfile"
    UnsupportedQuantizer(_) => "UnsupportedQuantizer"
    InvalidHop(_) => "InvalidHop"
    InvalidSampleRate(_) => "InvalidSampleRate"
    MissingField(_) => "MissingField"
    BinOutOfRange(_) => "BinOutOfRange"
    RunTooLong(_) => "RunTooLong"
    RunOutOfBounds(_, _) => "RunOutOfBounds"
    RunCrossesBoundary(_, _) => "RunCrossesBoundary"
    InvalidQuantCode(_) => "InvalidQuantCode"
    FrameCountMismatch(_, _) => "FrameCountMismatch"
    SampleCountMismatch(_, _) => "SampleCountMismatch"
    InvalidOption(_) => "InvalidOption"
    SelfCheckFailed(_) => "SelfCheckFailed"
  }
}

///|
pub fn CodeAudioError::message(self : CodeAudioError) -> String {
  match self {
    MetadataNotFound =>
      "<metadata> with a urn:audio-mdct <audio> element was not found"
    MetadataTooLarge(bytes) => "metadata is too large: \{bytes} bytes"
    MalformedMetadata(detail) => "malformed CodeAudio metadata: \{detail}"
    UnsupportedProfile(profile) => "unsupported profile: \{profile}"
    UnsupportedQuantizer(levels) => "unsupported quantizer: q\{levels}"
    InvalidHop(hop) => "invalid hop: \{hop}"
    InvalidSampleRate(rate) => "invalid sample rate: \{rate}"
    MissingField(name) => "missing required field: \{name}"
    BinOutOfRange(start) => "bin start is outside [0, hop): \{start}"
    RunTooLong(len) => "bin run is too long: \{len}"
    RunOutOfBounds(start, len) =>
      "bin run [\{start}, \{start + len}) is out of bounds"
    RunCrossesBoundary(start, len) =>
      "bin run [\{start}, \{start + len}) crosses a bin boundary"
    InvalidQuantCode(code) => "invalid quantized coefficient: \{code}"
    FrameCountMismatch(expected, actual) =>
      "declared frame count \{expected} does not match metadata rows \{actual}"
    SampleCountMismatch(expected, actual) =>
      "declared sample count \{expected} does not match duration \{actual}"
    InvalidOption(detail) => "invalid encode option: \{detail}"
    SelfCheckFailed(detail) => "self check failed: \{detail}"
  }
}
