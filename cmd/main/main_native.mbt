// native / wasm 入口：支持文件与 stdin/stdout。

///|
async fn write_stderr(message : String) -> Unit {
  try @stdio.stderr.text.write_string(message) catch {
    _ => ()
  } noraise {
    _ => ()
  }
}

///|
async fn load_bytes(options : CliOptions) -> Bytes? {
  try {
    if options.input == "-" {
      Some(@stdio.stdin.read_all())
    } else {
      Some(@fs.read_binary(options.input))
    }
  } catch {
    _ => None
  } noraise {
    value => value
  }
}

///|
async fn store_bytes(path : String, bytes : Bytes) -> Bool {
  try {
    if path == "-" {
      @stdio.stdout.write(bytes[:])
    } else {
      @fs.write_binary(path, bytes[:])
    }
    true
  } catch {
    _ => false
  } noraise {
    value => value
  }
}

///|
async fn output_exists(path : String) -> Bool {
  try {
    let _ = @fs.kind(path)
    true
  } catch {
    _ => false
  } noraise {
    value => value
  }
}

///|
async fn report_decode_error(
  options : CliOptions,
  error : @ca_error.CodeAudioError,
) -> Int32 {
  write_stderr(
    if options.json {
      error_json(error) + "\n"
    } else {
      error_text(error)
    },
  )
  error_exit_code(error)
}

///|
async fn check_overwrite(options : CliOptions) -> Bool {
  if options.output != "-" && !options.force && output_exists(options.output) {
    write_stderr(
      "error: output already exists: \{options.output} (use --force to overwrite)\n",
    )
    return false
  }
  true
}

///|
async fn run_decode(options : CliOptions) -> Int32 {
  let bytes = match load_bytes(options) {
    Some(bytes) => bytes
    None => {
      write_stderr("error: cannot read \{options.input}\n")
      return 3
    }
  }
  let decoded_text = try Some(@utf8.decode(bytes)) catch {
    _ => None
  } noraise {
    value => value
  }
  let svg = match decoded_text {
    Some(text) => text
    None => {
      write_stderr("error: input is not valid UTF-8 text\n")
      return 4
    }
  }
  let decode_options = decode_options(options)
  if options.command == "probe" {
    let (info, code) = try
      (Some(@decode.probe_svg(svg, options=decode_options)), 0)
    catch {
      @ca_error.CodeAudioError::_ as err => {
        write_stderr(
          if options.json {
            error_json(err) + "\n"
          } else {
            error_text(err)
          },
        )
        (None, error_exit_code(err))
      }
    } noraise {
      value => value
    }
    match info {
      Some(info) => {
        println(if options.json { info_json(info) } else { info_text(info) })
        0
      }
      None => code
    }
  } else {
    let (audio, code) = try
      (Some(@decode.decode_svg(svg, options=decode_options)), 0)
    catch {
      @ca_error.CodeAudioError::_ as err => {
        write_stderr(
          if options.json {
            error_json(err) + "\n"
          } else {
            error_text(err)
          },
        )
        (None, error_exit_code(err))
      }
    } noraise {
      value => value
    }
    let audio = match audio {
      Some(value) => value
      None => return code
    }
    let (bytes, code) = try
      (Some(encode_output(audio.pcm, options.format)), 0)
    catch {
      @pcm.AudioError::_ as err => {
        write_stderr(
          if options.json {
            audio_error_json(err) + "\n"
          } else {
            audio_error_text(err)
          },
        )
        (None, audio_exit_code(err))
      }
    } noraise {
      value => value
    }
    let bytes = match bytes {
      Some(value) => value
      None => return code
    }
    if !check_overwrite(options) {
      return 8
    }
    if !store_bytes(options.output, bytes) {
      write_stderr("error: cannot write \{options.output}\n")
      return 8
    }
    if options.json {
      write_stderr(decode_report_json(audio) + "\n")
    }
    0
  }
}

///|
async fn run_encode(options : CliOptions) -> Int32 {
  let bytes = match load_bytes(options) {
    Some(bytes) => bytes
    None => {
      write_stderr("error: cannot read \{options.input}\n")
      return 3
    }
  }
  let (pcm, wav_code) = try (Some(@wav.wav_decode(bytes)), 0) catch {
    @pcm.AudioError::_ as err => {
      write_stderr(
        if options.json {
          audio_error_json(err) + "\n"
        } else {
          audio_error_text(err)
        },
      )
      (None, audio_exit_code(err))
    }
  } noraise {
    value => value
  }
  let pcm = match pcm {
    Some(value) => value
    None => return wav_code
  }
  let (mono, resample_code) = try
    (
      Some(
        @resample.resample(pcm, options.rate, options={
          quality: @resample.ResampleQuality::Balanced,
          channels: 1,
        }),
      ),
      0,
    )
  catch {
    @pcm.AudioError::_ as err => {
      write_stderr(
        if options.json {
          audio_error_json(err) + "\n"
        } else {
          audio_error_text(err)
        },
      )
      (None, audio_exit_code(err))
    }
  } noraise {
    value => value
  }
  let mono = match mono {
    Some(value) => value
    None => return resample_code
  }
  let template = if options.template == "" {
    default_svg_template()
  } else {
    let text = try Some(@fs.read_text(options.template)) catch {
      _ => None
    } noraise {
      value => value
    }
    match text {
      Some(value) => value
      None => {
        write_stderr("error: cannot read template \{options.template}\n")
        return 3
      }
    }
  }
  let (svg, encode_code) = try
    (
      Some(@encode.encode_svg(mono, template, options=encode_options(options))),
      0,
    )
  catch {
    @ca_error.CodeAudioError::_ as err => {
      write_stderr(
        if options.json {
          error_json(err) + "\n"
        } else {
          error_text(err)
        },
      )
      (None, error_exit_code(err))
    }
  } noraise {
    value => value
  }
  let svg = match svg {
    Some(value) => value
    None => return encode_code
  }
  let decoded = try Some(@decode.decode_svg(svg)) catch {
    _ => None
  } noraise {
    value => value
  }
  let decoded = match decoded {
    Some(value) => value
    None => {
      let error = @ca_error.CodeAudioError::SelfCheckFailed(
        "the generated SVG could not be decoded back",
      )
      return report_decode_error(options, error)
    }
  }
  let info = decoded.report.info
  let samples = mono.frames()
  let frames = (samples + options.hop - 1) / options.hop
  let silent = mono.peak() < 1.0e-6
  let snr = if silent {
    300.0
  } else {
    snr_db(mono.samples, decoded.pcm.samples)
  }
  let consistent = info.sample_rate == options.rate &&
    info.hop == options.hop &&
    info.samples == samples &&
    info.frames == frames
  if !consistent || (!silent && snr < -3.0) || decoded.pcm.peak() > 1.0 + 1.0e-6 {
    let error = @ca_error.CodeAudioError::SelfCheckFailed(
      "generated stream does not match the requested parameters or SNR floor",
    )
    return report_decode_error(options, error)
  }
  if !check_overwrite(options) {
    return 8
  }
  if !store_bytes(options.output, @utf8.encode(svg)) {
    write_stderr("error: cannot write \{options.output}\n")
    return 8
  }
  write_stderr(
    if options.json {
      encode_report_json(info, snr, silent) + "\n"
    } else {
      encode_report_text(info, snr, silent)
    },
  )
  0
}

///|
async fn run_command(options : CliOptions) -> Int32 {
  if options.command == "encode" {
    run_encode(options)
  } else if options.command == "convert" {
    if options.input.has_suffix(".svg") {
      run_decode(options)
    } else {
      run_encode(options)
    }
  } else {
    run_decode(options)
  }
}

///|
fn main {
  let code = try {
    let args = @env.args()
    let options = parse_cli(args)
    run_command(options)
  } catch {
    CliError::Help => {
      println(usage())
      0
    }
    CliError::Bad(message) => {
      println("error: \{message}\n\{usage()}")
      2
    }
    _ => 9
  } noraise {
    value => value
  }
  @env.exit(code)
}
