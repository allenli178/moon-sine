// 基准夹具生成器：把 WAV / CodeAudio SVG 写到临时目录，并输出 manifest.json。
// 夹具体积大，不提交仓库；所有内容可由此工具确定性重建。
//
// 用法：moon run --release --target native bench/main -- gen <outdir>

///|
let gen_rate : Int32 = 16000

///|
let chunk_seconds : Int32 = 60

///|
let gen_template : String = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1\" height=\"1\"></svg>"

///|
fn encode_options() -> @encode.EncodeOptions {
  {
    sample_rate: gen_rate,
    hop: 512,
    q_levels: 9,
    noise: @profile.NoiseMode::LegacyBg,
    max_run: 16,
    max_coefficients_per_frame: 96,
    gain_step_db: 0.1,
    apply_peak_limit: true,
  }
}

///|
fn chunk_frames(duration : Int32, rate : Int32, part : Int32) -> Int32 {
  let start = part * chunk_seconds
  let remaining = duration - start
  let seconds = if remaining < chunk_seconds {
    remaining
  } else {
    chunk_seconds
  }
  seconds * rate
}

///|
async fn write_fixture(path : String, bytes : Bytes) -> Unit {
  @fs.write_binary(path, bytes[:])
}

///|
fn files_json(files : Array[String]) -> String {
  let builder = StringBuilder()
  builder.write_string("[")
  for index in 0..<files.length() {
    if index > 0 {
      builder.write_string(",")
    }
    builder.write_string("\"\{files[index]}\"")
  }
  builder.write_string("]")
  builder.to_string()
}

///|
fn decode_entry(
  id : String,
  waveform : String,
  files : Array[String],
  samples : Int32,
  duration : Int32,
  hop : Int32,
  dense : Bool,
) -> String {
  "{\"kind\":\"decode\",\"id\":\"\{id}\",\"waveform\":\"\{waveform}\"" +
  ",\"files\":\{files_json(files)},\"samples\":\{samples}" +
  ",\"duration_s\":\{duration},\"rate\":\{gen_rate},\"channels\":1" +
  ",\"hop\":\{hop},\"dense\":\{dense}}"
}

///|
fn encode_entry(
  id : String,
  waveform : String,
  files : Array[String],
  frames : Int32,
  duration : Int32,
  rate : Int32,
  channels : Int32,
) -> String {
  "{\"kind\":\"encode\",\"id\":\"\{id}\",\"waveform\":\"\{waveform}\"" +
  ",\"files\":\{files_json(files)},\"frames\":\{frames}" +
  ",\"duration_s\":\{duration},\"rate\":\{rate},\"channels\":\{channels}" +
  ",\"target_rate\":\{gen_rate}}"
}

///|
/// <audio> 必须能被本仓解码器接受；生成后立刻 probe 一次，避免把坏夹具带进压测。
fn check_dense(svg : String, id : String) -> Unit {
  let _ = try @decode.probe_svg(svg) catch {
    error => abort("dense fixture \{id} does not parse: \{error.message()}")
  } noraise {
    _ => ()
  }
}

///|
async fn generate(dir : String) -> Unit {
  let wav_dir = dir + "/wav"
  let dense_dir = dir + "/dense"
  let sparse_dir = dir + "/sparse"
  @fs.mkdir(dir, recursive=true, allow_existing=true)
  @fs.mkdir(wav_dir, recursive=true, allow_existing=true)
  @fs.mkdir(dense_dir, recursive=true, allow_existing=true)
  @fs.mkdir(sparse_dir, recursive=true, allow_existing=true)
  let entries : Array[String] = []
  let durations : Array[Int32] = [1, 10, 60, 300]
  let stereo_rates : Array[Int32] = [44100, 48000]
  for wave in @fixtures.all_waveforms() {
    let waveform = wave.to_string()
    for duration in durations {
      let parts = (duration + chunk_seconds - 1) / chunk_seconds
      let wav_files : Array[String] = []
      let svg_files : Array[String] = []
      for part in 0..<parts {
        let frames = chunk_frames(duration, gen_rate, part)
        let pcm = @fixtures.waveform_pcm(wave, gen_rate, 1, frames)
        let suffix = if parts == 1 { "" } else { "-part\{part}" }
        let wav_name = "wav/\{waveform}-r\{gen_rate}-mono-\{duration}s\{suffix}.wav"
        write_fixture(dir + "/" + wav_name, @wav.wav_encode(pcm))
        wav_files.push(wav_name)
        let svg = @encode.encode_svg(
          pcm,
          gen_template,
          options=encode_options(),
        )
        let svg_name = "sparse/\{waveform}-r\{gen_rate}-h512-\{duration}s\{suffix}.svg"
        write_fixture(dir + "/" + svg_name, @utf8.encode(svg))
        svg_files.push(svg_name)
      }
      entries.push(
        encode_entry(
          "encode-\{waveform}-r\{gen_rate}-mono-\{duration}s",
          waveform,
          wav_files,
          duration * gen_rate,
          duration,
          gen_rate,
          1,
        ),
      )
      entries.push(
        decode_entry(
          "decode-sparse-\{waveform}-h512-\{duration}s",
          waveform,
          svg_files,
          duration * gen_rate,
          duration,
          512,
          false,
        ),
      )
    }
    for rate in stereo_rates {
      for duration in durations {
        let parts = (duration + chunk_seconds - 1) / chunk_seconds
        let files : Array[String] = []
        for part in 0..<parts {
          let frames = chunk_frames(duration, rate, part)
          let pcm = @fixtures.waveform_pcm(wave, rate, 2, frames)
          let suffix = if parts == 1 { "" } else { "-part\{part}" }
          let name = "wav/\{waveform}-r\{rate}-stereo-\{duration}s\{suffix}.wav"
          write_fixture(dir + "/" + name, @wav.wav_encode(pcm))
          files.push(name)
        }
        entries.push(
          encode_entry(
            "encode-\{waveform}-r\{rate}-stereo-\{duration}s",
            waveform,
            files,
            duration * rate,
            duration,
            rate,
            2,
          ),
        )
      }
    }
  }
  // 解码最坏情况：hop=512 稠密 bin；时长上限受 samples <= 1_440_000 约束，按 60s 分片。
  for duration in durations {
    let parts = (duration + chunk_seconds - 1) / chunk_seconds
    let files : Array[String] = []
    for part in 0..<parts {
      let samples = chunk_frames(duration, gen_rate, part)
      let suffix = if parts == 1 { "" } else { "-part\{part}" }
      let name = "dense/h512-\{duration}s\{suffix}.svg"
      let svg = @fixtures.dense_svg(gen_rate, 512, samples)
      check_dense(svg, name)
      write_fixture(dir + "/" + name, @utf8.encode(svg))
      files.push(name)
    }
    entries.push(
      decode_entry(
        "decode-dense-h512-\{duration}s",
        "dense",
        files,
        duration * gen_rate,
        duration,
        512,
        true,
      ),
    )
  }
  for hop in [128, 1024, 1536] {
    let samples = 10 * gen_rate
    let name = "dense/h\{hop}-10s.svg"
    let svg = @fixtures.dense_svg(gen_rate, hop, samples)
    check_dense(svg, name)
    write_fixture(dir + "/" + name, @utf8.encode(svg))
    entries.push(
      decode_entry(
        "decode-dense-h\{hop}-10s",
        "dense",
        [name],
        samples,
        10,
        hop,
        true,
      ),
    )
  }
  let manifest = "{\"entries\":[\n" + entries.join(",\n") + "\n]}\n"
  write_fixture(dir + "/manifest.json", @utf8.encode(manifest))
}

///|
fn main {
  let code = try {
    match @env.args()[1:] {
      ["gen", dir] => {
        generate(dir)
        0
      }
      _ => {
        println("usage: bench-main gen <outdir>")
        2
      }
    }
  } catch {
    error => {
      println("bench-main failed: \{error}")
      1
    }
  } noraise {
    value => value
  }
  @env.exit(code)
}
