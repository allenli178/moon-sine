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
  mut template : String
  mut rate : Int32
  mut hop : Int32
  mut q_levels : Int32
  mut max_coefficients : Int32
  mut synthesis : String
  mut force : Bool
}

///|
fn usage() -> String {
  "usage: audio <decode|probe|encode|convert> <input> [options]\n" +
  "\n" +
  "  decode <input.svg|->      decode CodeAudio SVG to WAV or raw f32\n" +
  "  probe  <input.svg|->      print stream metadata without decoding\n" +
  "  encode <input.wav|->      encode PCM WAV to CodeAudio SVG\n" +
  "  convert <input> <output>  decode SVG or encode WAV based on extension\n" +
  "\n" +
  "  -o, --out <path>          output file, or '-' for stdout\n" +
  "      --format <wav|f32>    decode output format (default: wav)\n" +
  "      --synthesis <mode>    IMDCT path: bitexact (default) or fast\n" +
  "      --template <path>     SVG template used by encode\n" +
  "      --rate <16000|24000>  encode target sample rate (default: 16000)\n" +
  "      --hop <n>             encode frame hop (default: 512)\n" +
  "      --q <9>               quantizer levels (default: 9)\n" +
  "      --max-coeff <n>       per-frame coefficient budget (default: 96)\n" +
  "      --force               overwrite an existing output file\n" +
  "      --json                print report/error as JSON on stderr\n" +
  "  -h, --help                show this help\n"
}

///|
fn replace_suffix(input : String, from : String, to : String) -> String {
  if input.has_suffix(from) {
    input[0:input.length() - from.length()].to_owned() + to
  } else {
    input + to
  }
}

///|
fn default_output(command : String, input : String) -> String {
  if input == "-" {
    return "-"
  }
  if command == "encode" {
    replace_suffix(input, ".wav", ".svg")
  } else if command == "convert" {
    if input.has_suffix(".svg") {
      replace_suffix(input, ".svg", ".wav")
    } else {
      replace_suffix(input, ".wav", ".svg")
    }
  } else {
    replace_suffix(input, ".svg", ".wav")
  }
}

///|
fn take_value(
  args : Array[String],
  index : Int32,
  option : String,
) -> String raise CliError {
  if index + 1 >= args.length() {
    raise CliError::Bad("missing value for \{option}")
  }
  args[index + 1]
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
    template: "",
    rate: 16000,
    hop: 512,
    q_levels: 9,
    max_coefficients: 96,
    synthesis: "bitexact",
    force: false,
  }
  let mut index = 1
  let positional : Array[String] = []
  while index < args.length() {
    let arg = args[index]
    if arg == "-h" || arg == "--help" {
      raise CliError::Help
    } else if arg == "-o" || arg == "--out" {
      options.output = take_value(args, index, arg)
      index = index + 1
    } else if arg == "--format" {
      options.format = take_value(args, index, arg)
      index = index + 1
    } else if arg == "--template" {
      options.template = take_value(args, index, arg)
      index = index + 1
    } else if arg == "--rate" {
      let value = take_value(args, index, arg)
      options.rate = parse_int_prefix(value)
      if options.rate <= 0 {
        raise CliError::Bad("invalid --rate: \{value}")
      }
      index = index + 1
    } else if arg == "--hop" {
      let value = take_value(args, index, arg)
      options.hop = parse_int_prefix(value)
      if options.hop <= 0 {
        raise CliError::Bad("invalid --hop: \{value}")
      }
      index = index + 1
    } else if arg == "--q" {
      let value = take_value(args, index, arg)
      options.q_levels = parse_int_prefix(value)
      if options.q_levels <= 0 {
        raise CliError::Bad("invalid --q: \{value}")
      }
      index = index + 1
    } else if arg == "--max-coeff" {
      let value = take_value(args, index, arg)
      options.max_coefficients = parse_int_prefix(value)
      if options.max_coefficients <= 0 {
        raise CliError::Bad("invalid --max-coeff: \{value}")
      }
      index = index + 1
    } else if arg == "--synthesis" {
      let value = take_value(args, index, arg)
      if value != "bitexact" && value != "fast" {
        raise CliError::Bad("unsupported --synthesis: \{value}")
      }
      options.synthesis = value
      index = index + 1
    } else if arg == "--json" {
      options.json = true
    } else if arg == "--strict" {
      options.strict = true
    } else if arg == "--no-strict" {
      options.strict = false
    } else if arg == "--no-peak-limit" {
      options.no_peak_limit = true
    } else if arg == "--force" {
      options.force = true
    } else if arg.has_prefix("-") && arg != "-" {
      raise CliError::Bad("unknown option: \{arg}")
    } else {
      positional.push(arg)
    }
    index = index + 1
  }
  if positional.length() == 0 {
    raise CliError::Bad("expected a command")
  }
  options.command = positional[0]
  match options.command {
    "decode" | "probe" | "encode" => {
      if positional.length() != 2 {
        raise CliError::Bad("expected exactly one input path")
      }
      options.input = positional[1]
      if options.command != "encode" &&
        options.format != "wav" &&
        options.format != "f32" {
        raise CliError::Bad("unsupported output format: \{options.format}")
      }
    }
    "convert" => {
      if positional.length() != 3 {
        raise CliError::Bad("convert expects an input and an output path")
      }
      options.input = positional[1]
      options.output = positional[2]
    }
    _ => raise CliError::Bad("unknown command: \{options.command}")
  }
  if options.output == "" {
    options.output = default_output(options.command, options.input)
  }
  options
}

///|
fn error_exit_code(error : @ca_error.CodeAudioError) -> Int32 {
  match error {
    @ca_error.CodeAudioError::MetadataNotFound
    | @ca_error.CodeAudioError::MalformedMetadata(_)
    | @ca_error.CodeAudioError::MetadataTooLarge(_)
    | @ca_error.CodeAudioError::MissingField(_) => 4
    @ca_error.CodeAudioError::UnsupportedProfile(_)
    | @ca_error.CodeAudioError::UnsupportedQuantizer(_)
    | @ca_error.CodeAudioError::InvalidHop(_)
    | @ca_error.CodeAudioError::InvalidSampleRate(_) => 5
    @ca_error.CodeAudioError::BinOutOfRange(_)
    | @ca_error.CodeAudioError::RunTooLong(_)
    | @ca_error.CodeAudioError::RunOutOfBounds(_, _)
    | @ca_error.CodeAudioError::RunCrossesBoundary(_, _)
    | @ca_error.CodeAudioError::InvalidQuantCode(_)
    | @ca_error.CodeAudioError::FrameCountMismatch(_, _)
    | @ca_error.CodeAudioError::SampleCountMismatch(_, _)
    | @ca_error.CodeAudioError::SelfCheckFailed(_) => 6
    @ca_error.CodeAudioError::InvalidOption(_) => 2
  }
}

///|
fn audio_exit_code(error : @pcm.AudioError) -> Int32 {
  match error {
    @pcm.AudioError::UnsupportedFormat(_)
    | @pcm.AudioError::UnsupportedChannels(_)
    | @pcm.AudioError::UnsupportedSampleRate(_) => 5
    @pcm.AudioError::TruncatedInput(_, _)
    | @pcm.AudioError::InvalidHeader(_)
    | @pcm.AudioError::EmptyInput => 4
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
fn audio_error_message(error : @pcm.AudioError) -> String {
  match error {
    @pcm.AudioError::UnsupportedFormat(detail) =>
      "unsupported format: \{detail}"
    @pcm.AudioError::TruncatedInput(offset, missing) =>
      "truncated input at \{offset} (missing \{missing} bytes)"
    @pcm.AudioError::InvalidHeader(detail) => "invalid header: \{detail}"
    @pcm.AudioError::UnsupportedChannels(channels) =>
      "unsupported channels: \{channels}"
    @pcm.AudioError::UnsupportedSampleRate(rate) =>
      "unsupported sample rate: \{rate}"
    @pcm.AudioError::EmptyInput => "empty input"
  }
}

///|
fn audio_error_json(error : @pcm.AudioError) -> String {
  "{\"error\":{\"code\":\"AudioError\",\"message\":\"" +
  escape_json(audio_error_message(error)) +
  "\"}}"
}

///|
fn audio_error_text(error : @pcm.AudioError) -> String {
  "error [AudioError]: \{audio_error_message(error)}\n"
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
fn encode_report_json(
  info : @model.StreamInfo,
  snr_db : Double,
  silent : Bool,
) -> String {
  let base = info_json(info)
  let prefix = base[0:base.length() - 1].to_owned()
  prefix + ",\"snrDb\":\{snr_db},\"silent\":\{silent}}"
}

///|
fn encode_report_text(
  info : @model.StreamInfo,
  snr_db : Double,
  silent : Bool,
) -> String {
  info_text(info) + "snrDb: \{snr_db}\n" + "silent: \{silent}\n"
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
    synthesis: if options.synthesis == "fast" {
      @decode.SynthesisMode::Fast
    } else {
      @decode.SynthesisMode::BitExact
    },
  }
}

///|
fn encode_options(options : CliOptions) -> @encode.EncodeOptions {
  {
    sample_rate: options.rate,
    hop: options.hop,
    q_levels: options.q_levels,
    noise: @profile.NoiseMode::LegacyBg,
    max_run: 16,
    max_coefficients_per_frame: options.max_coefficients,
    gain_step_db: 0.1,
    apply_peak_limit: true,
  }
}

///|
fn snr_db(reference : Array[Float], actual : Array[Float]) -> Double {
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
fn default_svg_template() -> String {
  "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1\" height=\"1\"></svg>"
}
