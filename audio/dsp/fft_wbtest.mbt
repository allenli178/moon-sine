// FFT 版 MDCT/IMDCT 与直接余弦定义的对拍。两者必须落在同一数值解上，
// 差异只来自浮点求和顺序（实测 1e-12 量级）。

///|
let fft_hops : Array[Int32] = [
  128, 192, 256, 384, 512, 576, 768, 1024, 1152, 1536,
]

///|
fn direct_mdct(samples : FixedArray[Double], hop : Int32) -> FixedArray[Double] {
  let size = 2 * hop
  let out = FixedArray::make(hop, 0.0)
  for k in 0..<hop {
    let step = 2.0 * @math.PI * (k.to_double() + 0.5) / size.to_double()
    let mut sum = 0.0
    for r in 0..<size {
      sum = sum +
        samples[r] *
        @math.cos(step * (r.to_double() + hop.to_double() / 2.0 + 0.5))
    }
    out[k] = sum
  }
  out
}

///|
fn direct_imdct(
  spectrum : FixedArray[Double],
  hop : Int32,
) -> FixedArray[Double] {
  let size = 2 * hop
  let out = FixedArray::make(size, 0.0)
  for r in 0..<size {
    let mut sum = 0.0
    for k in 0..<hop {
      let step = 2.0 * @math.PI * (k.to_double() + 0.5) / size.to_double()
      sum = sum +
        spectrum[k] *
        @math.cos(step * (r.to_double() + hop.to_double() / 2.0 + 0.5))
    }
    out[r] = sum
  }
  out
}

///|
fn probe_signal(hop : Int32) -> FixedArray[Double] {
  let size = 2 * hop
  let out = FixedArray::make(size, 0.0)
  for i in 0..<size {
    let t = i.to_double() / size.to_double()
    out[i] = 0.7 * @math.sin(2.0 * @math.PI * 3.0 * t) +
      0.3 * @math.cos(2.0 * @math.PI * 11.0 * t) -
      0.2 * t
  }
  out
}

///|
test "fft mdct matches direct cosine for every allowed hop" {
  for hop in fft_hops {
    let plan = MdctPlan::new(hop)
    let signal = probe_signal(hop)
    let expected = direct_mdct(signal, hop)
    let actual = plan.forward(signal)
    assert_eq(actual.length(), hop)
    for k in 0..<hop {
      let difference = (actual[k] - expected[k]).abs()
      assert_true(difference < 1.0e-8)
    }
  }
}

///|
test "fft imdct matches direct cosine for every allowed hop" {
  for hop in fft_hops {
    let plan = MdctPlan::new(hop)
    let spectrum = FixedArray::make(hop, 0.0)
    for k in 0..<hop {
      spectrum[k] = @math.sin(0.37 * k.to_double()) /
        (1.0 + k.to_double() / 8.0)
    }
    let expected = direct_imdct(spectrum, hop)
    let actual = plan.inverse(spectrum)
    assert_eq(actual.length(), 2 * hop)
    for r in 0..<(2 * hop) {
      let difference = (actual[r] - expected[r]).abs()
      assert_true(difference < 1.0e-8)
    }
  }
}

///|
test "fft overlap add matches cached basis accumulation" {
  let hop = 128
  let plan = MdctPlan::new(hop)
  let window = sine_window(2 * hop)
  let amplitudes = FixedArray::make(hop, 0.0)
  for k in 0..<hop {
    amplitudes[k] = (k % 9 - 4).to_double() * 0.05
  }
  let bases = mdct_basis(hop)
  let cached : FixedArray[Float] = FixedArray::make(4 * hop, 0.0)
  overlap_add_frame(cached, hop, amplitudes, bases)
  let via_fft : FixedArray[Float] = FixedArray::make(4 * hop, 0.0)
  overlap_add_frame_fft(via_fft, hop, amplitudes, plan, window)
  for i in 0..<cached.length() {
    let difference = (cached[i].to_double() - via_fft[i].to_double()).abs()
    assert_true(difference < 1.0e-5)
  }
}

///|
test "plan falls back to a generic size without losing accuracy" {
  // hop = 150 -> size = 300 = 2^2 * 75，没有 3 的纯幂，走通用合并路径。
  let hop = 150
  let plan = MdctPlan::new(hop)
  let signal = probe_signal(hop)
  let expected = direct_mdct(signal, hop)
  let actual = plan.forward(signal)
  for k in 0..<hop {
    let difference = (actual[k] - expected[k]).abs()
    assert_true(difference < 1.0e-8)
  }
}
