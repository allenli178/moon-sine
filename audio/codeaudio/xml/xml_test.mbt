///|
test "parse attributes and nested elements" {
  let root = @xml.parse("<a x=\"1\"><b y='2'/><b y='3'>text</b></a>")
  assert_eq(root.name, "a")
  assert_eq(root.attr("x"), Some("1"))
  let children = root.element_children()
  assert_eq(children.length(), 2)
  assert_eq(children[0].attr("y"), Some("2"))
  assert_eq(children[1].text_content(), "text")
}

///|
test "parse CDATA as text" {
  let root = @xml.parse("<a><![CDATA[<b> & raw]]></a>")
  assert_eq(root.text_content(), "<b> & raw")
}

///|
test "decode XML entities" {
  let root = @xml.parse("<a v=\"&lt;&amp;&gt;&#65;\"/>")
  assert_eq(root.attr("v"), Some("<&>A"))
}

///|
test "mismatched tag carries a source position" {
  let mut matched = false
  try {
    let _ = @xml.parse("<a>\n<b></a>")
  } catch {
    @xml.XmlError::MismatchedTag(line, column, _, _) => {
      assert_eq(line, 2)
      assert_true(column > 0)
      matched = true
    }
    _ => ()
  } noraise {
    _ => ()
  }
  assert_true(matched)
}

///|
test "reject DOCTYPE declarations" {
  let mut matched = false
  try {
    let _ = @xml.parse("<!DOCTYPE svg><a/>")
  } catch {
    @xml.XmlError::ForbiddenDeclaration(_, _, _) => matched = true
    _ => ()
  } noraise {
    _ => ()
  }
  assert_true(matched)
}

///|
test "find elements by namespace" {
  let root = @xml.parse(
    "<svg xmlns=\"http://www.w3.org/2000/svg\"><audio xmlns=\"urn:audio-mdct\"/></svg>",
  )
  let found = root.find_all("urn:audio-mdct", "audio")
  assert_eq(found.length(), 1)
  assert_eq(found[0].ns, "urn:audio-mdct")
}
