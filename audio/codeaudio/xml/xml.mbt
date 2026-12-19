// 最小 XML 扫描器。只覆盖 CodeAudio 所需的子集：
// 元素、属性、文本、注释、CDATA、处理指令；拒绝 DOCTYPE / ENTITY。
// 解析错误带 1-based 行列号，供 CLI 源位置诊断使用。

///|
pub(all) suberror XmlError {
  UnexpectedEof(Int32, Int32)
  UnexpectedToken(Int32, Int32, String)
  MismatchedTag(Int32, Int32, String, String)
  NoRoot
  MultipleRoots(Int32, Int32)
  ForbiddenDeclaration(Int32, Int32, String)
}

///|
pub fn XmlError::position(self : XmlError) -> (Int32, Int32) {
  match self {
    UnexpectedEof(line, column) => (line, column)
    UnexpectedToken(line, column, _) => (line, column)
    MismatchedTag(line, column, _, _) => (line, column)
    NoRoot => (1, 1)
    MultipleRoots(line, column) => (line, column)
    ForbiddenDeclaration(line, column, _) => (line, column)
  }
}

///|
pub fn XmlError::message(self : XmlError) -> String {
  match self {
    UnexpectedEof(line, column) =>
      "unexpected end of XML at line \{line}, column \{column}"
    UnexpectedToken(line, column, detail) =>
      "unexpected XML token at line \{line}, column \{column}: \{detail}"
    MismatchedTag(line, column, open, close) =>
      "mismatched XML tag at line \{line}, column \{column}: <\{open}> closed by </\{close}>"
    NoRoot => "XML document has no root element"
    MultipleRoots(line, column) =>
      "XML document has more than one root element (line \{line}, column \{column})"
    ForbiddenDeclaration(line, column, detail) =>
      "forbidden XML declaration at line \{line}, column \{column}: \{detail}"
  }
}

///|
pub(all) enum XmlNode {
  Element(XmlElement)
  Text(String)
}

///|
pub(all) struct XmlElement {
  name : String
  ns : String
  attrs : Array[(String, String)]
  children : Array[XmlNode]
  line : Int32
  column : Int32
}

///|
pub fn XmlElement::attr(self : XmlElement, name : String) -> String? {
  for pair in self.attrs {
    if pair.0 == name {
      return Some(pair.1)
    }
  }
  None
}

///|
pub fn XmlElement::has_attr(self : XmlElement, name : String) -> Bool {
  self.attr(name) is Some(_)
}

///|
pub fn XmlElement::element_children(self : XmlElement) -> Array[XmlElement] {
  let out : Array[XmlElement] = []
  for child in self.children {
    if child is Element(element) {
      out.push(element)
    }
  }
  out
}

///|
pub fn XmlElement::text_content(self : XmlElement) -> String {
  let builder = StringBuilder()
  for child in self.children {
    match child {
      Text(text) => builder.write_string(text)
      Element(element) => builder.write_string(element.text_content())
    }
  }
  builder.to_string()
}

///|
/// 深度优先查找指定命名空间与本地名的元素。
pub fn XmlElement::find_all(
  self : XmlElement,
  ns : String,
  name : String,
) -> Array[XmlElement] {
  let out : Array[XmlElement] = []
  self.collect(ns, name, out)
  out
}

///|
fn XmlElement::collect(
  self : XmlElement,
  ns : String,
  name : String,
  out : Array[XmlElement],
) -> Unit {
  if self.ns == ns && self.name == name {
    out.push(self)
  }
  for child in self.element_children() {
    child.collect(ns, name, out)
  }
}

///|
pub fn XmlElement::find_first(
  self : XmlElement,
  ns : String,
  name : String,
) -> XmlElement? {
  let all = self.find_all(ns, name)
  if all.length() == 0 {
    None
  } else {
    Some(all[0])
  }
}

///|
priv struct XmlParser {
  src : String
  mut pos : Int32
  mut line : Int32
  mut column : Int32
}

///|
fn XmlParser::XmlParser(src : String) -> XmlParser {
  { src, pos: 0, line: 1, column: 1, }
}

///|
fn XmlParser::error(self : XmlParser, detail : String) -> XmlError {
  XmlError::UnexpectedToken(self.line, self.column, detail)
}

///|
fn XmlParser::eof(self : XmlParser) -> Bool {
  self.pos >= self.src.length()
}

///|
fn XmlParser::unit(self : XmlParser) -> UInt16 {
  self.src[self.pos]
}

///|
fn XmlParser::advance(self : XmlParser, count : Int32) -> Unit {
  for _ in 0..<count {
    if self.pos < self.src.length() {
      if self.src[self.pos] == '\n' {
        self.line = self.line + 1
        self.column = 1
      } else {
        self.column = self.column + 1
      }
      self.pos = self.pos + 1
    }
  }
}

///|
fn XmlParser::starts_with(self : XmlParser, text : String) -> Bool {
  self.src[self.pos:].has_prefix(text)
}

///|
fn XmlParser::skip_spaces(self : XmlParser) -> Unit {
  while !self.eof() {
    let unit = self.unit()
    if unit == ' ' || unit == '\t' || unit == '\r' || unit == '\n' {
      self.advance(1)
    } else {
      break
    }
  }
}

///|
fn XmlParser::skip_comment(self : XmlParser) -> Unit raise XmlError {
  let start_line = self.line
  let start_column = self.column
  if !self.starts_with("<!--") {
    raise self.error("expected comment")
  }
  self.advance(4)
  while !self.eof() {
    if self.starts_with("-->") {
      self.advance(3)
      return
    }
    self.advance(1)
  }
  raise XmlError::UnexpectedEof(start_line, start_column)
}

///|
fn XmlParser::skip_processing_instruction(
  self : XmlParser,
) -> Unit raise XmlError {
  let start_line = self.line
  let start_column = self.column
  self.advance(2)
  while !self.eof() {
    if self.starts_with("?>") {
      self.advance(2)
      return
    }
    self.advance(1)
  }
  raise XmlError::UnexpectedEof(start_line, start_column)
}

///|
fn XmlParser::skip_misc(self : XmlParser) -> Unit raise XmlError {
  while true {
    self.skip_spaces()
    if self.starts_with("<!--") {
      self.skip_comment()
    } else if self.starts_with("<?") {
      self.skip_processing_instruction()
    } else if self.starts_with("<!") {
      raise XmlError::ForbiddenDeclaration(
        self.line,
        self.column,
        "DOCTYPE/ENTITY",
      )
    } else {
      break
    }
  }
}

///|
fn XmlParser::read_name(self : XmlParser) -> String raise XmlError {
  let start = self.pos
  while !self.eof() {
    let unit = self.unit()
    if unit == ' ' ||
      unit == '\t' ||
      unit == '\r' ||
      unit == '\n' ||
      unit == '/' ||
      unit == '>' ||
      unit == '=' {
      break
    }
    self.advance(1)
  }
  if self.pos == start {
    raise self.error("expected a name")
  }
  self.src[start:self.pos].to_owned()
}

///|
fn parse_entity_code(text : StringView, radix : Int32) -> Int32? {
  if text.length() == 0 {
    return None
  }
  let mut value = 0
  for i in 0..<text.length() {
    let unit = text[i]
    let digit = if unit >= '0' && unit <= '9' {
      unit.to_int() - '0'.to_int()
    } else if radix == 16 && unit >= 'a' && unit <= 'f' {
      unit.to_int() - 'a'.to_int() + 10
    } else if radix == 16 && unit >= 'A' && unit <= 'F' {
      unit.to_int() - 'A'.to_int() + 10
    } else {
      return None
    }
    value = value * radix + digit
    if value > 0x10ffff {
      return None
    }
  }
  Some(value)
}

///|
fn decode_entities(text : StringView) -> String {
  let builder = StringBuilder()
  let mut index = 0
  while index < text.length() {
    let unit = text[index]
    if unit == '&' {
      let rest = text[index:].to_owned()
      if rest.find(";") is Some(end) {
        let entity = rest[1:end].to_owned()
        let decoded : String? = match entity {
          "amp" => Some("&")
          "lt" => Some("<")
          "gt" => Some(">")
          "quot" => Some("\"")
          "apos" => Some("'")
          _ => {
            let code = if entity.has_prefix("#x") || entity.has_prefix("#X") {
              parse_entity_code(entity[2:], 16)
            } else if entity.has_prefix("#") {
              parse_entity_code(entity[1:], 10)
            } else {
              None
            }
            match code {
              Some(value) =>
                if value >= 0 && value <= 0x10ffff {
                  Some(value.unsafe_to_char().to_string())
                } else {
                  None
                }
              None => None
            }
          }
        }
        if decoded is Some(value) {
          builder.write_string(value)
          index = index + end + 1
          continue
        }
      }
    }
    builder.write_char(unit.to_char().unwrap())
    index = index + 1
  }
  builder.to_string()
}

///|
fn XmlParser::parse_attributes(
  self : XmlParser,
) -> Array[(String, String)] raise XmlError {
  let attrs : Array[(String, String)] = []
  while true {
    self.skip_spaces()
    if self.eof() {
      raise XmlError::UnexpectedEof(self.line, self.column)
    }
    if self.starts_with("/>") || self.unit() == '>' {
      return attrs
    }
    let name = self.read_name()
    self.skip_spaces()
    if self.eof() || self.unit() != '=' {
      raise self.error("expected '=' after attribute \{name}")
    }
    self.advance(1)
    self.skip_spaces()
    if self.eof() {
      raise XmlError::UnexpectedEof(self.line, self.column)
    }
    let quote = self.unit()
    if quote != '"' && quote != '\'' {
      raise self.error("expected a quoted attribute value")
    }
    self.advance(1)
    let start = self.pos
    while !self.eof() && self.unit() != quote {
      self.advance(1)
    }
    if self.eof() {
      raise XmlError::UnexpectedEof(self.line, self.column)
    }
    let value = decode_entities(self.src[start:self.pos])
    self.advance(1)
    attrs.push((name, value))
  } nobreak {
    attrs
  }
}

///|
fn XmlParser::parse_element(
  self : XmlParser,
  parent_ns : String,
) -> XmlElement raise XmlError {
  let line = self.line
  let column = self.column
  if self.eof() || self.unit() != '<' {
    raise self.error("expected '<'")
  }
  self.advance(1)
  let name = self.read_name()
  let attrs = self.parse_attributes()
  let mut ns = parent_ns
  for pair in attrs {
    if pair.0 == "xmlns" {
      ns = pair.1
    }
  }
  if self.starts_with("/>") {
    self.advance(2)
    return { name, ns, attrs, children: [], line, column, }
  }
  if self.eof() || self.unit() != '>' {
    raise self.error("expected '>'")
  }
  self.advance(1)
  let children : Array[XmlNode] = []
  while true {
    if self.eof() {
      raise XmlError::UnexpectedEof(self.line, self.column)
    }
    if self.starts_with("</") {
      let close_line = self.line
      let close_column = self.column
      self.advance(2)
      let close_name = self.read_name()
      self.skip_spaces()
      if self.eof() || self.unit() != '>' {
        raise self.error("expected '>' in closing tag")
      }
      self.advance(1)
      if close_name != name {
        raise XmlError::MismatchedTag(
          close_line, close_column, name, close_name,
        )
      }
      return { name, ns, attrs, children, line, column, }
    }
    if self.starts_with("<!--") {
      self.skip_comment()
      continue
    }
    if self.starts_with("<?") {
      self.skip_processing_instruction()
      continue
    }
    if self.starts_with("<![CDATA[") {
      let cdata_line = self.line
      let cdata_column = self.column
      self.advance(9)
      let start = self.pos
      while !self.eof() && !self.starts_with("]]>") {
        self.advance(1)
      }
      if self.eof() {
        raise XmlError::UnexpectedEof(cdata_line, cdata_column)
      }
      let content = self.src[start:self.pos].to_owned()
      self.advance(3)
      children.push(Text(content))
      continue
    }
    if self.starts_with("<!") {
      raise XmlError::ForbiddenDeclaration(
        self.line,
        self.column,
        "DOCTYPE/ENTITY",
      )
    }
    if self.unit() == '<' {
      let child = self.parse_element(ns)
      children.push(Element(child))
      continue
    }
    let start = self.pos
    while !self.eof() && self.unit() != '<' {
      self.advance(1)
    }
    if self.pos > start {
      let raw = self.src[start:self.pos]
      if !raw.trim().is_empty() {
        children.push(Text(decode_entities(raw)))
      }
    }
  } nobreak {
    { name, ns, attrs, children, line, column, }
  }
}

///|
pub fn parse(source : String) -> XmlElement raise XmlError {
  let mut text = source
  if text.length() > 0 && text[0] == '\u{FEFF}' {
    text = text[1:].to_owned()
  }
  let parser = XmlParser::XmlParser(text)
  parser.skip_misc()
  if parser.eof() {
    raise XmlError::NoRoot
  }
  let root = parser.parse_element("")
  parser.skip_misc()
  if !parser.eof() {
    raise XmlError::MultipleRoots(parser.line, parser.column)
  }
  root
}
