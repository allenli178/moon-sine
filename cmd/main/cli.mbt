// CLI 命令解析、报告渲染与错误映射。文件 IO 在两个入口文件中按目标分流。

///|
pub(all) suberror CliError {
  Help
  Bad(String)
}

///|
struct CliOptions {
  mut command : String
  mut input : String
  mut output : String
  mut format : String
  mut json : Bool
  mut strict : Bool
  mut no_peak_limit : Bool
}

///|
fn usage() -> String {
  "usage: audio <decode|probe> <input.svg|-> [options]\n" +
  "\n" +
  "  -o, --out <path>       output file, or '-' for stdout\n" +
  "      --format <wav|f32> output format (default: wav)\n" +
  "      --json             print report/error as JSON\n" +
  "      --strict           treat warnings as errors\n" +
  "      --no-peak-limit    ignore the metadata peak attribute\n" +
  "  -h, --help             show this help\n"
}

///|
fn default_output(input : String) -> String {
  if input == "-" {
    return "-"
  }
  if input.has_suffix(".svg") {
    input[0:input.length() - 4].to_owned() + ".wav"
  } else {
    input + ".wav"
  }
}

///|
fn parse_cli(args : Array[String]) -> CliOptions raise CliError {
  let options : CliOptions = {
    command: "",
    input: "",
    output: "",
    format: "wav",
    json: false,
    strict: true,
    no_peak_limit: false,
  }
  let mut index = 1
  let positional : Array[String] = []
  while index < args.length() {
    let arg = args[index]
    if arg == "-h" || arg == "--help" {
      raise CliError::Help
    } else if arg == "-o" || arg == "--out" {
      index = index + 1
      if index >= args.length() {
        raise CliError::Bad("missing value for \{arg}")
      }
      options.output = args[index]
    } else if arg == "--format" {
      index = index + 1
      if index >= args.length() {
        raise CliError::Bad("missing value for --format")
      }
      options.format = args[index]
    } else if arg == "--json" {
      options.json = true
    } else if arg == "--strict" {
      options.strict = true
    } else if arg == "--no-strict" {
      options.strict = false
    } else if arg == "--no-peak-limit" {
      options.no_peak_limit = true
    } else if arg.has_prefix("-") && arg != "-" {
      raise CliError::Bad("unknown option: \{arg}")
    } else {
      positional.push(arg)
    }
    index = index + 1
  }
  if positional.length() != 2 {
    raise CliError::Bad("expected a command and an input path")
  }
  options.command = positional[0]
  options.input = positional[1]
  if options.command != "decode" && options.command != "probe" {
    raise CliError::Bad("unknown command: \{options.command}")
  }
  if options.format != "wav" && options.format != "f32" {
    raise CliError::Bad("unsupported output format: \{options.format}")
  }
  if options.output == "" {
    options.output = default_output(options.input)
  }
  options
}

///|
fn error_exit_code(error : @ca_error.CodeAudioError) -> Int32 {
  match error {
    @ca_error.CodeAudioError::MetadataNotFound => 2
    @ca_error.CodeAudioError::MalformedMetadata(_) => 3
    @ca_error.CodeAudioError::MetadataTooLarge(_) => 3
    _ => 4
  }
}

///|
fn parse_position(message : String) -> (Int32, Int32) {
  let mut line = 0
  let mut column = 0
  if message.find("line ") is Some(start) {
    let rest = message[start + 5:].to_owned()
    let end = match rest.find(",") {
      Some(value) => value
      None => rest.length()
    }
    line = parse_int_prefix(rest[0:end].to_owned())
  }
  if message.find("column ") is Some(start) {
    let rest = message[start + 7:].to_owned()
    let mut end = 0
    while end < rest.length() && rest[end] >= '0' && rest[end] <= '9' {
      end = end + 1
    }
    column = parse_int_prefix(rest[0:end].to_owned())
  }
  (line, column)
}

///|
fn parse_int_prefix(text : String) -> Int32 {
  let mut value = 0
  for i in 0..<text.length() {
    let unit = text[i]
    if unit < '0' || unit > '9' {
      break
    }
    value = value * 10 + (unit.to_int() - '0'.to_int())
  }
  value
}

///|
fn escape_json(text : String) -> String {
  let builder = StringBuilder()
  for i in 0..<text.length() {
    let unit = text[i]
    if unit == '"' {
      builder.write_string("\\\"")
    } else if unit == '\\' {
      builder.write_string("\\\\")
    } else if unit == '\n' {
      builder.write_string("\\n")
    } else if unit == '\r' {
      builder.write_string("\\r")
    } else if unit == '\t' {
      builder.write_string("\\t")
    } else {
      builder.write_char(unit.to_char().unwrap())
    }
  }
  builder.to_string()
}

///|
fn error_json(error : @ca_error.CodeAudioError) -> String {
  let (line, column) = parse_position(error.message())
  "{\"error\":{\"code\":\"\{error.code()}\",\"message\":\"" +
  escape_json(error.message()) +
  "\",\"line\":\{line},\"column\":\{column}}}"
}

///|
fn error_text(error : @ca_error.CodeAudioError) -> String {
  "error [\{error.code()}]: \{error.message()}\n"
}

///|
fn info_text(info : @model.StreamInfo) -> String {
  let builder = StringBuilder()
  builder.write_string("profile: \{info.profile}\n")
  builder.write_string("sampleRate: \{info.sample_rate}\n")
  builder.write_string("hop: \{info.hop}\n")
  builder.write_string("frames: \{info.frames}\n")
  builder.write_string("segments: \{info.segments}\n")
  builder.write_string("samples: \{info.samples}\n")
  builder.write_string("explicitCoefficients: \{info.explicit_coefficients}\n")
  builder.write_string("noiseBins: \{info.noise_bins}\n")
  builder.write_string("bandEdgesHz: ")
  for i in 0..<info.band_edges_hz.length() {
    if i > 0 {
      builder.write_string(",")
    }
    builder.write_string("\{info.band_edges_hz[i]}")
  }
  builder.write_string("\n")
  builder.to_string()
}

///|
fn info_json(info : @model.StreamInfo) -> String {
  let builder = StringBuilder()
  builder.write_string("{\"profile\":\"\{info.profile}\",")
  builder.write_string("\"sampleRate\":\{info.sample_rate},")
  builder.write_string("\"hop\":\{info.hop},")
  builder.write_string("\"frames\":\{info.frames},")
  builder.write_string("\"segments\":\{info.segments},")
  builder.write_string("\"samples\":\{info.samples},")
  builder.write_string(
    "\"explicitCoefficients\":\{info.explicit_coefficients},",
  )
  builder.write_string("\"noiseBins\":\{info.noise_bins},")
  builder.write_string("\"bandEdgesHz\":[")
  for i in 0..<info.band_edges_hz.length() {
    if i > 0 {
      builder.write_string(",")
    }
    builder.write_string("\{info.band_edges_hz[i]}")
  }
  builder.write_string("]}")
  builder.to_string()
}

///|
fn decode_report_json(audio : @model.DecodedAudio) -> String {
  let info = audio.report.info
  let base = info_json(info)
  let prefix = base[0:base.length() - 1].to_owned()
  prefix +
  ",\"peakBeforeLimit\":\{audio.report.peak_before_limit},\"limited\":\{audio.report.limited},\"warnings\":[]}"
}

///|
fn encode_f32(pcm : @pcm.Pcm) -> Bytes {
  let buffer = @buffer.Buffer::Buffer(capacity=pcm.samples.length() * 4)
  for sample in pcm.samples {
    buffer.write_float_le(sample)
  }
  buffer.to_bytes()
}

///|
fn encode_output(
  pcm : @pcm.Pcm,
  format : String,
) -> Bytes raise @pcm.AudioError {
  if format == "f32" {
    encode_f32(pcm)
  } else {
    @wav.wav_encode(pcm)
  }
}

///|
fn decode_options(options : CliOptions) -> @decode.DecodeOptions {
  {
    strict: options.strict,
    apply_peak_limit: !options.no_peak_limit,
    max_metadata_bytes: 8 * 1024 * 1024,
  }
}
