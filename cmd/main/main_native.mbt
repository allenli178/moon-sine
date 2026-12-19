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
async fn run_native(args : Array[String]) -> Int32 {
  let parsed = try Some(parse_cli(args)) catch {
    CliError::Help => None
    CliError::Bad(message) => {
      write_stderr("error: \{message}\n\{usage()}")
      None
    }
  } noraise {
    value => value
  }
  let options = match parsed {
    Some(options) => options
    None => return 1
  }
  let input = try {
    let text = if options.input == "-" {
      @utf8.decode(@stdio.stdin.read_all())
    } else {
      @fs.read_text(options.input)
    }
    Some(text)
  } catch {
    _ => {
      write_stderr("error: cannot read \{options.input}\n")
      None
    }
  } noraise {
    value => value
  }
  let svg = match input {
    Some(text) => text
    None => return 6
  }
  let decode_options = decode_options(options)
  if options.command == "probe" {
    let probed = try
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
    let (info, code) = probed
    match info {
      Some(info) => {
        println(if options.json { info_json(info) } else { info_text(info) })
        0
      }
      None => code
    }
  } else {
    let decoded = try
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
    let (audio, code) = decoded
    match audio {
      None => code
      Some(audio) => {
        let encoded = try encode_output(audio.pcm, options.format) catch {
          @pcm.AudioError::_ => {
            write_stderr("error: audio encoding failed\n")
            None
          }
        } noraise {
          bytes => Some(bytes)
        }
        let bytes = match encoded {
          Some(bytes) => bytes
          None => return 6
        }
        let written = try {
          if options.output == "-" {
            @stdio.stdout.write(bytes[:])
          } else {
            @fs.write_binary(options.output, bytes[:])
          }
          true
        } catch {
          _ => {
            write_stderr("error: cannot write \{options.output}\n")
            false
          }
        } noraise {
          value => value
        }
        if !written {
          return 6
        }
        if options.json {
          write_stderr(decode_report_json(audio) + "\n")
        }
        0
      }
    }
  }
}

///|
fn main {
  let code = try run_native(@env.args()) catch {
    _ => 6
  } noraise {
    value => value
  }
  @env.exit(code)
}
