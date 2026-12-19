// 黑盒测试：重采样的采样率、长度、混叠抑制与声道约定。

///|
fn sine(
  sample_rate : Int32,
  frequency : Double,
  frames : Int32,
) -> Array[Float] {
  let out : Array[Float] = []
  for n in 0..<frames {
    let angle = 2.0 *
      @math.PI *
      frequency *
      n.to_double() /
      sample_rate.to_double()
    out.push(Float::from_double(0.5 * @math.sin(angle)))
  }
  out
}

///|
fn snr_db(
  reference : Array[Float],
  actual : Array[Float],
  skip : Int32,
) -> Double {
  let mut signal = 0.0
  let mut noise = 0.0
  for i in skip..<(reference.length() - skip) {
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
fn rms(samples : Array[Float], skip : Int32) -> Double {
  let mut total = 0.0
  let mut count = 0
  for i in skip..<(samples.length() - skip) {
    let value = samples[i].to_double()
    total = total + value * value
    count = count + 1
  }
  (total / count.to_double()).sqrt()
}

///|
test "same rate copy is bit exact" {
  let pcm = @pcm.Pcm::new(16000, 1, [0.1, -0.2, 0.3])
  let output = @resample.resample(pcm, 16000)
  assert_eq(output.sample_rate, 16000)
  assert_eq(output.channels, 1)
  assert_eq(output.samples.length(), 3)
  for i in 0..<3 {
    assert_eq(output.samples[i], pcm.samples[i])
  }
}

///|
test "same rate downmix averages channels" {
  let pcm = @pcm.Pcm::new(16000, 2, [1.0, 0.0, 0.5, -0.5])
  let output = @resample.resample(pcm, 16000, options={
    quality: @resample.ResampleQuality::Balanced,
    channels: 1,
  })
  assert_eq(output.channels, 1)
  assert_eq(output.samples.length(), 2)
  assert_eq(output.samples[0], 0.5)
  assert_eq(output.samples[1], 0.0)
}

///|
test "44100 to 16000 keeps a 1 kHz tone" {
  let input = sine(44100, 1000.0, 44100)
  let pcm = @pcm.Pcm::new(44100, 1, input)
  let output = @resample.resample(pcm, 16000)
  assert_eq(output.sample_rate, 16000)
  assert_eq(output.frames(), 16000)
  let reference = sine(16000, 1000.0, 16000)
  assert_true(snr_db(reference, output.samples, 200) > 60.0)
}

///|
test "48000 to 16000 keeps a 1 kHz tone" {
  let input = sine(48000, 1000.0, 48000)
  let pcm = @pcm.Pcm::new(48000, 1, input)
  let output = @resample.resample(pcm, 16000)
  assert_eq(output.frames(), 16000)
  let reference = sine(16000, 1000.0, 16000)
  assert_true(snr_db(reference, output.samples, 200) > 60.0)
}

///|
test "44100 to 16000 suppresses a 12 kHz tone by 60 dB" {
  let input = sine(44100, 12000.0, 44100)
  let pcm = @pcm.Pcm::new(44100, 1, input)
  let output = @resample.resample(pcm, 16000)
  let ratio = rms(output.samples, 200) / rms(input, 0)
  assert_true(ratio < 1.0e-3)
}

///|
test "output length is ceil of the rational ratio" {
  let pcm = @pcm.Pcm::new(44100, 1, sine(44100, 440.0, 4410))
  let output = @resample.resample(pcm, 16000)
  assert_eq(output.frames(), 1600)
  let odd = @pcm.Pcm::new(44100, 1, sine(44100, 440.0, 4411))
  let rounded = @resample.resample(odd, 16000)
  assert_eq(rounded.frames(), 1601)
}

///|
test "all quality levels produce finite output" {
  let pcm = @pcm.Pcm::new(44100, 1, sine(44100, 1000.0, 4410))
  for
    quality in [
      @resample.ResampleQuality::LowLatency,
      @resample.ResampleQuality::Balanced,
      @resample.ResampleQuality::HighQuality,
    ] {
    let output = @resample.resample(pcm, 16000, options={
      quality,
      channels: 0,
    })
    assert_eq(output.frames(), 1600)
    for value in output.samples {
      assert_true(value.is_finite())
    }
  }
}

///|
test "invalid target rate raises" {
  let pcm = @pcm.Pcm::new(16000, 1, [0.0, 0.1])
  let failed = try {
    let _ = @resample.resample(pcm, 0)
    false
  } catch {
    @pcm.AudioError::UnsupportedSampleRate(rate) => rate == 0
    _ => false
  }
  assert_true(failed)
}

///|
test "invalid channel target raises" {
  let pcm = @pcm.Pcm::new(16000, 1, [0.0, 0.1])
  let failed = try {
    let _ = @resample.resample(pcm, 16000, options={
      quality: @resample.ResampleQuality::Balanced,
      channels: 3,
    })
    false
  } catch {
    @pcm.AudioError::UnsupportedChannels(channels) => channels == 3
    _ => false
  }
  assert_true(failed)
}
