///|
test "legacybg xorshift sequence matches the official decoder" {
  let generator = @noise.NoiseGen::new()
  let expected = [
    -0.3062349553219974, 0.5317203062586486, -0.9054515645839274, -0.1450263177976012,
    -0.7171488609164953,
  ]
  for value in expected {
    assert_true((generator.next() - value).abs() < 1.0e-15)
  }
}

///|
test "noise amplitude uses sqrt(3) and silence floor" {
  assert_true(
    (@noise.noise_amplitude(0.5, -60.0) - 0.0008660254037844386).abs() < 1.0e-18,
  )
  assert_eq(@noise.noise_amplitude(0.5, -100.0), 0.0)
  assert_true(@noise.noise_amplitude(0.5, -99.9) > 0.0)
}
