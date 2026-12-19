///|
test "q9 dequantization law" {
  assert_eq(@quant.dequantize(0, 0), 0.0)
  assert_eq(@quant.dequantize(9, 0), 1.0)
  assert_true((@quant.dequantize(3, 0) - 1.0 / 9.0).abs() < 1.0e-15)
  assert_true((@quant.dequantize(-9, -20) + 0.1).abs() < 1.0e-15)
  assert_true((@quant.dequantize(9, -20) - 0.1).abs() < 1.0e-15)
}

///|
test "db to amplitude" {
  assert_eq(@quant.db_to_amplitude(0.0), 1.0)
  assert_true((@quant.db_to_amplitude(-20.0) - 0.1).abs() < 1.0e-15)
  assert_true(
    (@quant.db_to_amplitude(6.0) - 1.9952623149688795).abs() < 1.0e-15,
  )
}
