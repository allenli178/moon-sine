// 负例：profile / hop / band / bin run / 时间网格 / 字段范围。

///|
fn replace_first(source : String, old : String, new : String) -> String {
  match source.find(old) {
    Some(index) =>
      source[0:index].to_owned() +
      new +
      source[index + old.length():].to_owned()
    None => source
  }
}

///|
fn expect_error(svg : String) -> @decode.CodeAudioError {
  let mut captured : @decode.CodeAudioError? = None
  try {
    let _ = @decode.decode_svg(svg)
  } catch {
    @decode.CodeAudioError::_ as err => captured = Some(err)
  } noraise {
    _ => ()
  }
  captured.unwrap()
}

///|
test "reject non-power-of-two but unsupported hop" {
  let svg = replace_first(@fixtures.fixture_a_svg, "h512-q9", "h500-q9")
  assert_true(expect_error(svg) is @decode.CodeAudioError::InvalidHop(500))
}

///|
test "reject unsupported quantizer" {
  let svg = replace_first(@fixtures.fixture_a_svg, "q9", "q8")
  assert_true(
    expect_error(svg) is @decode.CodeAudioError::UnsupportedQuantizer(8),
  )
}

///|
test "reject unsupported profile rate" {
  let svg = replace_first(@fixtures.fixture_a_svg, "r16000", "r48000")
  let svg = replace_first(svg, "rate=\"16000\"", "rate=\"48000\"")
  assert_true(
    expect_error(svg) is @decode.CodeAudioError::InvalidSampleRate(48000),
  )
}

///|
test "reject rate attribute disagreeing with profile" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "rate=\"16000\"", "rate=\"24000\"",
  )
  assert_true(
    expect_error(svg) is @decode.CodeAudioError::InvalidSampleRate(24000),
  )
}

///|
test "reject band edges that do not match the profile" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "<band lo=\"0\" hi=\"10\"", "<band lo=\"1\" hi=\"10\"",
  )
  assert_true(expect_error(svg) is @decode.CodeAudioError::MalformedMetadata(_))
}

///|
test "reject bin run crossing a coarse boundary" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "bins=\"18:7,-6", "bins=\"30:7,-6,-5",
  )
  assert_true(
    expect_error(svg) is @decode.CodeAudioError::RunCrossesBoundary(30, 3),
  )
}

///|
test "reject bin run longer than 16" {
  let long = "0:" + "1,".repeat(16) + "1"
  let svg = replace_first(
    @fixtures.fixture_a_svg,
    "bins=\"18:7,-6",
    "bins=\"" + long,
  )
  assert_true(expect_error(svg) is @decode.CodeAudioError::RunTooLong(17))
}

///|
test "reject bin start outside the hop" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "bins=\"18:7,-6", "bins=\"600:-1",
  )
  assert_true(expect_error(svg) is @decode.CodeAudioError::BinOutOfRange(600))
}

///|
test "reject bin run beyond the hop" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "bins=\"18:7,-6", "bins=\"510:1,2,3",
  )
  assert_true(
    expect_error(svg) is @decode.CodeAudioError::RunOutOfBounds(510, 3),
  )
}

///|
test "reject quantized coefficient outside [-9, 9]" {
  let svg = replace_first(@fixtures.fixture_a_svg, "18:7", "18:10")
  assert_true(expect_error(svg) is @decode.CodeAudioError::InvalidQuantCode(10))
}

///|
test "reject segment start off the 16-frame grid" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "<g at=\"0s\" gainDb=\"-18\"", "<g at=\"0.032s\" gainDb=\"-18\"",
  )
  assert_true(expect_error(svg) is @decode.CodeAudioError::MalformedMetadata(_))
}

///|
test "reject timestamp off the hop grid" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "<g at=\"0s\"", "<g at=\"0.001s\"",
  )
  assert_true(expect_error(svg) is @decode.CodeAudioError::MalformedMetadata(_))
}

///|
test "reject frame beyond synthesis frame count" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "at=\"0.224s\"", "at=\"0.288s\"",
  )
  assert_true(
    expect_error(svg) is @decode.CodeAudioError::FrameCountMismatch(9, 10),
  )
}

///|
test "reject duplicate cosine frame" {
  let svg = replace_first(@fixtures.fixture_a_svg, "at=\"0.032s\"", "at=\"0s\"")
  assert_true(expect_error(svg) is @decode.CodeAudioError::MalformedMetadata(_))
}

///|
test "reject duration inconsistent with samples" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "duration=\"0.256s\"", "duration=\"0.300s\"",
  )
  assert_true(
    expect_error(svg) is @decode.CodeAudioError::SampleCountMismatch(4096, 4800),
  )
}

///|
test "reject unsupported peak value" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "peak=\"0.99\"", "peak=\"0.5\"",
  )
  assert_true(expect_error(svg) is @decode.CodeAudioError::MalformedMetadata(_))
}

///|
test "reject noise gain outside [0, 2]" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "noiseGain=\"0.5\"", "noiseGain=\"2.5\"",
  )
  assert_true(expect_error(svg) is @decode.CodeAudioError::MalformedMetadata(_))
}

///|
test "reject missing required profile field" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "profile=\"mdct-r16000-h512-q9-legacybg\" ", "",
  )
  assert_true(
    expect_error(svg) is @decode.CodeAudioError::MissingField("profile"),
  )
}

///|
test "reject band knots that do not start at frame zero" {
  let svg = replace_first(
    @fixtures.fixture_a_svg, "knots=\"0s:-72", "knots=\"0.032s:-72",
  )
  assert_true(expect_error(svg) is @decode.CodeAudioError::MalformedMetadata(_))
}

///|
test "reject document without audio metadata" {
  let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>"
  assert_true(expect_error(svg) is @decode.CodeAudioError::MetadataNotFound)
}

///|
test "reject malformed XML with a source position" {
  let svg = replace_first(@fixtures.fixture_a_svg, "</g></g>", "</g>")
  let error = expect_error(svg)
  assert_true(error is @decode.CodeAudioError::MalformedMetadata(_))
  assert_true(error.message().contains("line "))
}

///|
test "reject forbidden DOCTYPE" {
  let svg = "<!DOCTYPE svg>" + @fixtures.fixture_a_svg
  assert_true(expect_error(svg) is @decode.CodeAudioError::MalformedMetadata(_))
}

///|
test "decode metadata payload alone" {
  let svg = @fixtures.fixture_a_svg
  let start = svg.find("<audio").unwrap()
  let end = svg.find("</audio>").unwrap() + 8
  let metadata = svg[start:end].to_owned()
  let audio = @decode.decode_metadata(metadata)
  assert_eq(audio.pcm.samples.length(), 4096)
  assert_eq(audio.report.info.hop, 512)
}

///|
test "decode audio nested in a metadata CDATA block" {
  let svg = @fixtures.fixture_a_svg
  let start = svg.find("<audio").unwrap()
  let end = svg.find("</audio>").unwrap() + 8
  let metadata = svg[start:end].to_owned()
  let wrapped = "<svg xmlns=\"http://www.w3.org/2000/svg\"><metadata><![CDATA[" +
    metadata +
    "]]></metadata></svg>"
  let audio = @decode.decode_svg(wrapped)
  assert_eq(audio.pcm.samples.length(), 4096)
}
