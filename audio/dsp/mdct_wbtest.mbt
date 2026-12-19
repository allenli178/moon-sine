///|
test "sine window endpoints and symmetry" {
  let window = sine_window(1024)
  assert_eq(window.length(), 1024)
  assert_true(window[0] > 0.0)
  assert_true(window[0] < 0.01)
  assert_true(window[511] > 0.999)
  assert_true((window[0] - window[1023]).abs() < 1.0e-12)
}

///|
test "mdct basis matches direct cosine formula" {
  let hop = 64
  let bases = mdct_basis(hop)
  assert_eq(bases.length(), hop)
  let window = sine_window(2 * hop)
  for k in [0, 1, 17, 63] {
    for r in [0, 1, 31, 64, 127] {
      let omega = @math.PI * (k.to_double() + 0.5) / hop.to_double()
      let direct = window[r] *
        @math.cos(omega * (r.to_double() + 0.5 + hop.to_double() / 2.0))
      let difference = (bases[k][r] - direct).abs()
      assert_true(difference < 1.0e-9)
    }
  }
}

///|
test "single-bin overlap add is deterministic f32 accumulation" {
  let hop = 8
  let amplitudes = FixedArray::make(hop, 0.0)
  amplitudes[3] = 0.25
  let bases = mdct_basis(hop)
  let mix : FixedArray[Float] = FixedArray::make(3 * hop, 0.0)
  overlap_add_frame(mix, hop, amplitudes, bases)
  for j in 0..<(2 * hop) {
    let expected = Float::from_double(amplitudes[3] * bases[3][j])
    assert_eq(mix[hop + j], expected)
  }
}

///|
test "streaming overlap add is bit-exact with cached basis" {
  let hop = 128
  let amplitudes = FixedArray::make(hop, 0.0)
  for k in 0..<hop {
    amplitudes[k] = (k % 7 - 3).to_double() * 0.031
  }
  let bases = mdct_basis(hop)
  let window = sine_window(2 * hop)
  let cached : FixedArray[Float] = FixedArray::make(4 * hop, 0.0)
  let streaming : FixedArray[Float] = FixedArray::make(4 * hop, 0.0)
  overlap_add_frame(cached, hop, amplitudes, bases)
  overlap_add_frame_streaming(streaming, hop, amplitudes, window)
  for i in 0..<cached.length() {
    assert_eq(cached[i], streaming[i])
  }
}
