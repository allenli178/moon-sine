// 黑盒测试：编码 → 解码往返、验收项 R-01..R-06、确定性与序列化契约。

///|
fn test_sine(
  sample_rate : Int32,
  frequency : Double,
  frames : Int32,
  amplitude : Double,
) -> Array[Float] {
  let out : Array[Float] = []
  for n in 0..<frames {
    let angle = 2.0 *
      @math.PI *
      frequency *
      n.to_double() /
      sample_rate.to_double()
    out.push(Float::from_double(amplitude * @math.sin(angle)))
  }
  out
}

///|
fn test_snr(reference : Array[Float], actual : Array[Float]) -> Double {
  let mut signal = 0.0
  let mut noise = 0.0
  for i in 0..<reference.length() {
    let value = reference[i].to_double()
    let error = actual[i].to_double() - value
    signal = signal + value * value
    noise = noise + error * error
  }
  if noise == 0.0 {
    return 300.0
  }
  10.0 * @math.log10(signal / noise)
}

///|
fn parse_small_integer(text : StringView) -> Int32 {
  let mut value = 0
  for i in 0..<text.length() {
    let unit = text[i]
    if unit >= '0' && unit <= '9' {
      value = value * 10 + (unit.to_int() - '0'.to_int())
    }
  }
  value
}

///|
fn assert_runs_legal(metadata : String, hop : Int32) -> Unit raise {
  let mut offset = 0
  while offset < metadata.length() {
    let found = match metadata[offset:].find("bins=\"") {
      Some(value) => offset + value + 6
      None => break
    }
    let end = match metadata[found:].find("\"") {
      Some(value) => found + value
      None => break
    }
    let text = metadata[found:end].to_owned()
    for chunk in text.split(" ") {
      let parts : Array[StringView] = chunk.split(":").collect()
      assert_eq(parts.length(), 2)
      let first = parse_small_integer(parts[0])
      let values : Array[StringView] = parts[1].split(",").collect()
      assert_true(values.length() >= 1)
      assert_true(values.length() <= 16)
      assert_true(first >= 0)
      assert_true(first + values.length() <= hop)
    }
    offset = end + 1
  }
}

///|
test "R-01 440 Hz sine reaches 24 dB SNR" {
  let pcm = @pcm.Pcm::new(16000, 1, test_sine(16000, 440.0, 48000, 0.5))
  let metadata = @encode.encode_metadata(pcm)
  assert_runs_legal(metadata, 512)
  let decoded = @decode.decode_metadata(metadata)
  assert_eq(decoded.pcm.samples.length(), 48000)
  assert_true(test_snr(pcm.samples, decoded.pcm.samples) >= 24.0)
}

///|
test "R-02 sweep worst case stays above 18 dB" {
  let mut worst = 300.0
  for frequency in [20.0, 100.0, 500.0, 1500.0, 4000.0, 7000.0, 7900.0] {
    let pcm = @pcm.Pcm::new(16000, 1, test_sine(16000, frequency, 8000, 0.5))
    let decoded = @decode.decode_metadata(@encode.encode_metadata(pcm))
    let value = test_snr(pcm.samples, decoded.pcm.samples)
    if value < worst {
      worst = value
    }
    assert_true(value >= 18.0)
  }
  assert_true(worst >= 18.0)
}

///|
test "R-04 silence decodes to exact zeros" {
  let samples : Array[Float] = []
  for _ in 0..<16000 {
    samples.push(0.0)
  }
  let pcm = @pcm.Pcm::new(16000, 1, samples)
  let decoded = @decode.decode_metadata(@encode.encode_metadata(pcm))
  for value in decoded.pcm.samples {
    assert_eq(value, 0.0)
  }
}

///|
test "R-05 full scale square is peak limited" {
  let samples : Array[Float] = []
  for n in 0..<16000 {
    let phase = n * 200 % 16000
    let value : Float = if phase < 8000 { 1.0 } else { -1.0 }
    samples.push(value)
  }
  let pcm = @pcm.Pcm::new(16000, 1, samples)
  let decoded = @decode.decode_metadata(@encode.encode_metadata(pcm))
  let peak = decoded.pcm.peak()
  assert_true(peak <= 1.0)
  assert_true(peak >= 0.5)
}

///|
test "R-06 44.1 kHz stereo survives resample and encode" {
  let frames = 44100
  let stereo : Array[Float] = []
  for n in 0..<frames {
    let angle = 2.0 * @math.PI * 440.0 * n.to_double() / 44100.0
    let value = Float::from_double(0.4 * @math.sin(angle))
    stereo.push(value)
    stereo.push(value)
  }
  let pcm = @pcm.Pcm::new(44100, 2, stereo)
  let mono = @resample.resample(pcm, 16000, options={
    quality: @resample.ResampleQuality::Balanced,
    channels: 1,
  })
  let decoded = @decode.decode_metadata(@encode.encode_metadata(mono))
  assert_true(test_snr(mono.samples, decoded.pcm.samples) >= 20.0)
}

///|
test "encoding is deterministic" {
  let pcm = @pcm.Pcm::new(16000, 1, test_sine(16000, 660.0, 8000, 0.3))
  let first = @encode.encode_metadata(pcm)
  let second = @encode.encode_metadata(pcm)
  assert_eq(first, second)
}

///|
test "probe matches the encode parameters" {
  let pcm = @pcm.Pcm::new(16000, 1, test_sine(16000, 440.0, 8000, 0.5))
  let template = "<svg xmlns=\"http://www.w3.org/2000/svg\"><metadata/></svg>"
  let svg = @encode.encode_svg(pcm, template)
  let info = @decode.probe_svg(svg)
  assert_eq(info.sample_rate, 16000)
  assert_eq(info.hop, 512)
  assert_eq(info.samples, 8000)
  assert_eq(info.frames, 16)
  assert_eq(info.profile, "mdct-r16000-h512-q9-legacybg")
  assert_eq(info.band_edges_hz.length(), 12)
}

///|
test "inject_metadata replaces an existing metadata element" {
  let template = "<svg xmlns=\"http://www.w3.org/2000/svg\"><metadata>old</metadata><rect/></svg>"
  let injected = @encode.inject_metadata(template, "<audio/>")
  assert_true(
    injected.contains(
      "<![CDATA[<svg xmlns=\"http://www.w3.org/2000/svg\"><metadata><audio/></metadata></svg>]]>",
    ),
  )
  assert_true(!injected.contains("old"))
  assert_true(injected.contains("<rect/>"))
}

///|
test "inject_metadata adds a metadata element when missing" {
  let template = "<svg xmlns=\"http://www.w3.org/2000/svg\"><rect/></svg>"
  let injected = @encode.inject_metadata(template, "<audio/>")
  assert_true(injected.contains("<metadata><![CDATA[<svg"))
  assert_true(injected.contains("</metadata></svg>]]></metadata></svg>"))
}

///|
test "inject_metadata rejects a CDATA terminator" {
  let failed = try {
    let _ = @encode.inject_metadata("<svg></svg>", "a]]>b")
    false
  } catch {
    @ca_error.CodeAudioError::SelfCheckFailed(_) => true
    _ => false
  }
  assert_true(failed)
}

///|
test "invalid encode options are rejected" {
  let pcm = @pcm.Pcm::new(16000, 1, test_sine(16000, 440.0, 1024, 0.5))
  let bad_hop = try {
    let _ = @encode.encode_metadata(pcm, options={
      ..@encode.EncodeOptions::default(),
      hop: 100,
    })
    false
  } catch {
    @ca_error.CodeAudioError::InvalidHop(hop) => hop == 100
    _ => false
  }
  assert_true(bad_hop)
  let bad_rate = try {
    let _ = @encode.encode_metadata(pcm, options={
      ..@encode.EncodeOptions::default(),
      sample_rate: 8000,
    })
    false
  } catch {
    @ca_error.CodeAudioError::InvalidSampleRate(rate) => rate == 8000
    _ => false
  }
  assert_true(bad_rate)
}

///|
test "broadband noise roundtrip stays above the noise-fill floor" {
  let mut state : UInt32 = 12345
  let samples : Array[Float] = []
  for _ in 0..<16000 {
    state = state * 1664525 + 1013904223
    let value = state.to_double() / 2147483648.0 - 1.0
    samples.push(Float::from_double(0.3 * value))
  }
  let pcm = @pcm.Pcm::new(16000, 1, samples)
  let decoded = @decode.decode_metadata(@encode.encode_metadata(pcm))
  assert_true(test_snr(pcm.samples, decoded.pcm.samples) > -3.0)
}
