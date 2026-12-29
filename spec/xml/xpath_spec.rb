# frozen_string_literal: true

require "leptris/xml"

RSpec.describe "Leptris::XML Searchable via XPath" do
  let(:doc) do
    Leptris::XML::Document.parse(<<~XML)
      <library version="2.0">
        <book id="1"><title>Ruby</title></book>
        <book id="2"><title>XML</title></book>
        <book id="3"><title>XPath</title></book>
      </library>
    XML
  end

  it "evaluates count() and returns a Float" do
    expect(doc.xpath("count(//book)")).to eq(3.0)
  end

  it "returns a NodeSet for //element queries" do
    books = doc.xpath("//book")
    expect(books).to be_a(Leptris::XML::NodeSet)
    expect(books.length).to eq(3)
  end

  it "returns a String for string() queries" do
    title = doc.xpath("string(//book[@id='1']/title)")
    expect(title).to eq("Ruby")
  end

  it "returns a Boolean for predicate-only queries" do
    # Uses boolean() which libleptris v0.5.5+ flat XPath dispatcher
    # correctly supports.
    expect(doc.xpath("boolean(//book)")).to be true
    expect(doc.xpath("boolean(//missing)")).to be false
  end

  # Regression for upstream libleptris #201 (fixed in v0.5.7): the v0.5.5
  # flat XPath dispatcher over-matched expressions starting with count(...),
  # returning the inner number rather than evaluating the full comparison.
  it "returns a Boolean for count(...) > N expressions" do
    expect(doc.xpath("count(//book) > 0")).to be true
    expect(doc.xpath("count(//missing) > 0")).to be false
    expect(doc.xpath("count(//book) > 5")).to be false
    expect(doc.xpath("count(//book) >= 3")).to be true
  end

  it "supports at_xpath returning the first match" do
    first_book = doc.at_xpath("//book")
    expect(first_book["id"]).to eq("1")
  end

  it "supports xpath on Element receiver (context-relative)" do
    second_book = doc.at_xpath("//book[@id='2']")
    title = second_book.xpath("title")
    expect(title).to be_a(Leptris::XML::NodeSet)
    expect(title.first.content).to eq("XML")
  end

  it "supports . at context node" do
    first_book = doc.at_xpath("//book")
    expect(first_book.xpath(".")).to be_a(Leptris::XML::NodeSet)
  end

  it "supports XPath on NodeSet (search each member)" do
    books = doc.xpath("//book")
    all_titles = books.xpath("title")
    expect(all_titles.length).to eq(3)
    expect(all_titles.map(&:content)).to eq(%w[Ruby XML XPath])
  end
end

RSpec.describe "upstream #630: relative namespaced descendant paths" do
  it "evaluates .//ns:x and descendant::ns:x from element context" do
    doc = Leptris::XML::Document.parse(
      %q{<r xmlns:x="urn:x"><a><x:b id="1"/></a><x:b id="2"/></r>})
    a = doc.root.element_children.first
    ns = { "x" => "urn:x" }
    expect(a.xpath(".//x:b", ns).map { |e| e["id"] }).to eq(%w[1])
    expect(a.xpath("descendant::x:b", ns).map { |e| e["id"] }).to eq(%w[1])
    expect(doc.xpath("//x:b", ns).map { |e| e["id"] }).to eq(%w[1 2])
  end
end

RSpec.describe "leptris-ruby#103: prefixed attribute predicate without a binding set" do
  it "resolves the prefix through the document's own declarations" do
    doc = Leptris::XML::Document.parse(
      %(<root xmlns:p="http://x.org"><item id="1" p:kind="a">alpha</item>) +
      %(<item id="2">beta</item></root>))
    expect(doc.xpath(%(//item[@id="2"])).size).to eq(1)
    expect(doc.xpath(%(//item[@p:kind="a"])).size).to eq(1)
    expect(doc.xpath(%(//item/@p:kind)).size).to eq(1)
  end
end

RSpec.describe "standalone XPath 2/3.1 expression subset (libleptris 1.9.35+)" do
  let(:doc) { Leptris::XML::Document.parse("<r><a>1</a><a>2</a></r>") }

  {
    "let … return (3.0)"        => ["let $x := 2 return $x + 1", 3.0],
    # for-return's items come back as opaque result nodes (not Text/
    # Element) — read them through an aggregate until the engine
    # materializes readable sequence items.
    "for … return (2.0)"        => ["count(for $i in //a return $i)", 2.0],
    "if/then/else (2.0)"        => ['if (count(//a) = 2) then "two" else "no"', "two"],
    "sequence literal (2.0)"    => ["count((1, 2, 3))", 3.0],
    "range expression (2.0)"    => ["count(1 to 4)", 4.0],
    "arrow operator (3.1)"      => ["//a => count()", 2.0],
    "simple map ! (3.1)"        => ["count(//a ! string(.))", 2.0],
    "string concat || (3.1)"    => ['"x" || "y"', "xy"],
  }.each do |label, (expr, expected)|
    it "evaluates #{label}" do
      result = doc.xpath(expr)
      expect(result.is_a?(Leptris::XML::NodeSet) ? result.to_a : result).to eq(expected)
    end
  end

  it "accepts FLWOR order-by in the standalone face (engine 1.9.215 grew the #692 family)" do
    result = doc.xpath("for $a in //a order by $a return $a")
    expect(result).to be_a(Leptris::XML::NodeSet)
    expect(result.size).to eq(2)
  end

  it "raises explicitly when an XPath 3.0 function item would cross the FFI boundary" do
    expect { doc.xpath("concat#2") }
      .to raise_error(Leptris::XML::XPathError, /function items cannot cross the FFI boundary/)
  end
end

RSpec.describe "XQuery 3.0 tail and fn: catalog slices (libleptris 1.9.77-1.9.79)" do
  let(:doc) do
    Leptris::XML::Document.parse(%q{<a><b id="1"/><c/><b id="2"/><c><d/></c></a>})
  end

  {
    "braceless switch"          => ["switch (2) case 1 return 'one' case 2 return 'two' default return 'other'", "two"],
    "array { } constructor"     => ["array { 1 to 3 }?2", "2"],
    "parse-xml document node"   => ["count(parse-xml('<r><x/><y/></r>')/*/*)", 2.0],
    "fn:innermost"              => ["count(innermost(//b | //c/d))", 3.0],
    "fn:outermost"              => ["count(outermost(//c/d))", 1.0],
    "fn:has-children (true)"    => ["has-children(//c[d])", true],
    "fn:has-children (false)"   => ["has-children(//b[1])", false],
    "fn:path positional form"   => ["path(//b[@id = '2'])", "/a/b[2]"],
    "fn:nilled"                 => ["nilled(//b[1])", false],
    "fn:base-uri (in-memory)"   => ["string(base-uri(/a))", ""],
    "fn:compare"                => ["compare('a', 'b')", -1.0],
    "fn:codepoint-equal"        => ["codepoint-equal('a', 'a')", true],
    "fn:round with precision"   => ["round(15, -1)", 20.0],
    "rng ?number seeded"        => ["random-number-generator(42)?number < 1", true],
  }.each do |label, (expr, expected)|
    it "evaluates #{label}" do
      expect(doc.xpath(expr)).to eq(expected)
    end
  end

  # utf8proc is vendored since TODO.restructure/20: built per
  # platform with a relocatable @rpath install name and pre-loaded
  # by ffi.rb — the function is unconditionally available.
  #
  # fn:normalize-unicode passes its argument through VERBATIM in the
  # one-argument form; normalization requires the two-argument form
  # (engine #691). string-length counts codepoints, not bytes —
  # the pre-1.9.231 lead-byte table over-advanced past the NUL and
  # the old 4.0 expectation here enshrined a phantom byte.
  it "counts codepoints on the verbatim one-argument passthrough" do
    expect(doc.xpath("string-length(normalize-unicode('é́'))")).to eq(2.0)
  end

  it "normalizes unicode (NFD splits precomposed characters)" do
    expect(doc.xpath("normalize-unicode('é́', 'NFD')").bytes).to eq(
      [101, 204, 129, 204, 129])
    expect(doc.xpath("string-length(normalize-unicode('é́', 'NFD'))")).to eq(3.0)
  end
end

RSpec.describe "fn:format-number standalone (libleptris 1.9.80)" do
  let(:doc) { Leptris::XML::Document.parse("<r/>") }

  {
    "grouping + decimals" => ["format-number(12345.678, '#,##0.00')", "12,345.68"],
    "percent"             => ["format-number(0.42, '0%')", "42%"],
    "zero padding"        => ["format-number(42, '00000')", "00042"],
  }.each do |label, (expr, expected)|
    it "formats #{label}" do
      expect(doc.xpath(expr)).to eq(expected)
    end
  end
end

RSpec.describe "fn:snapshot and fn:analyze-string (libleptris 1.9.81-1.9.82)" do
  let(:doc) { Leptris::XML::Document.parse(%q{<r><b id="1">x</b><b id="2">y</b></r>}) }

  it "deep-copies each input onto an anchored document (fn:snapshot)" do
    expect(doc.xpath("count(snapshot(//b))")).to eq(2.0)
    expect(doc.xpath("string(snapshot(//b)[2]/@id)")).to eq("2")
  end

  it "splits input into the fn:match / fn:non-match model (fn:analyze-string)" do
    skip "regex engine unavailable on MSVC builds" if Gem.win_platform?
    result = doc.xpath("analyze-string('a1b2c3', '[0-9]')")
    expect(result.size).to eq(1)
    expect(result.first.to_xml)
      .to include("<fn:match>1</fn:match>", "<fn:non-match>a</fn:non-match>")
    expect(doc.xpath("count(analyze-string('a1b2c3', '[0-9]')/*[local-name() = 'match'])")).to eq(3.0)
    expect(doc.xpath("string(analyze-string('a1b', '[0-9]'))")).to eq("a1b")
  end

  # 1.9.87 (#846): constructed elements are namespace-aware — the
  # analyze-string root DECLARES xmlns:fn, so prefixed tests select
  # under a bound fn prefix and namespace-uri() answers.
  it "selects analyze-string output with a bound fn prefix (libleptris 1.9.87, #846)" do
    skip "regex engine unavailable on MSVC builds" if Gem.win_platform?
    fn = { "fn" => "http://www.w3.org/2005/xpath-functions" }
    expect(doc.xpath("count(analyze-string('a1b2', '[0-9]')/fn:match)", fn)).to eq(2.0)
    expect(doc.xpath(
      "namespace-uri(analyze-string('a1', '[0-9]')/*[1])"))
      .to eq("http://www.w3.org/2005/xpath-functions")
    expect(doc.xpath("analyze-string('a1', '[0-9]')").first.to_xml)
      .to include('xmlns:fn="http://www.w3.org/2005/xpath-functions"')
  end
end

RSpec.describe "fn:analyze-string group spans (libleptris 1.9.89, leptris/leptris#857)" do
  let(:doc) { Leptris::XML::Document.parse("<r/>") }
  let(:fn) { { "fn" => "http://www.w3.org/2005/xpath-functions" } }

  it "reads group values at non-zero match offsets" do
    skip "regex engine unavailable on MSVC builds" if Gem.win_platform?
    result = doc.xpath("analyze-string('ab12cd', '([0-9]+)')", fn)
    expect(result.first.to_xml)
      .to include('<fn:match><fn:group nr="1">12</fn:group></fn:match>')
  end

  it "carries multi-group matches without cross-call contamination" do
    skip "regex engine unavailable on MSVC builds" if Gem.win_platform?
    expect(doc.xpath("count(analyze-string('x1y22z', '([a-z]+)([0-9]+)')/fn:match/fn:group)", fn))
      .to eq(4.0)
    expect(doc.xpath("count(analyze-string('a1', '[0-9]')/fn:match/fn:group)", fn))
      .to eq(0.0)
  end
end

RSpec.describe "XPath 3.1 value-level surface (libleptris 1.9.51-1.9.63)" do
  let(:doc) { Leptris::XML::Document.parse("<r/>") }

  {
    "map lookup ?key"            => ["map { 'b': 'beta' }?b", "beta"],
    "map:get"                    => ["map:get(map { 'b': 'beta' }, 'b')", "beta"],
    "map:size"                   => ["map:size(map { 'a': 1, 'b': 2 })", 2.0],
    "array lookup ?index"        => ["[10, 20, 30]?2", "20"],
    "array:get"                  => ["array:get([10, 20, 30], 2)", "20"],
    "array:size"                 => ["array:size([10, 20, 30])", 3.0],
    "parse-json + lookup"        => [%(parse-json('{"b": "beta", "n": 2}')?b), "beta"],
    "serialize json method"      => [
      %(serialize(parse-json('{"b": "beta", "n": 2}'), map { 'method': 'json' })),
      '{"b":"beta","n":2}'],
    "closure immediate call"     => ["function($x) { $x + 1 }(41)", 42.0],
    "let-bound closure call"     => ["let $f := function($x) { $x * 2 } return $f(21)", 42.0],
    "function-lookup item"       => ["function-lookup('concat', 2) instance of item()", true],
    "fold-left"                  => ["fold-left(1 to 4, 0, function($a, $b) { $a + $b })", "10"],
  }.each do |label, (expr, expected)|
    it "evaluates #{label}" do
      expect(doc.xpath(expr)).to eq(expected)
    end
  end

  it "counts for-each sequence items" do
    expect(doc.xpath("count(for-each(1 to 3, function($x) { $x * 10 }))")).to eq(3.0)
  end
end

RSpec.describe "sequence items are readable (ResultText)" do
  let(:doc) { Leptris::XML::Document.parse(%q{<r><a v="1"/><a v="2"/></r>}) }

  it "serves for-return string values through #content" do
    expect(doc.xpath("for $w in //a return string($w/@v)").map(&:content))
      .to eq(["1", "2"])
  end

  it "serves sequence literals item by item" do
    expect(doc.xpath("(1, 2, 3)").map(&:content)).to eq(%w[1 2 3])
    expect(doc.xpath("(4, 5)")[1].content).to eq("5")
  end

  it "composes through inner_text" do
    expect(doc.xpath("(4, 5)").inner_text).to eq("45")
  end

  it "keeps map values readable through the aggregate path" do
    expect(doc.xpath("string-join((1 to 3), ',')")).to eq("1,2,3")
  end
end

RSpec.describe "XPath 2.0 ledger standalone (libleptris 1.9.69-1.9.73)" do
  let(:doc) { Leptris::XML::Document.parse(%q{<r><a v="1"/><a v="2"/></r>}) }

  {
    "value comparator eq"  => ["//a[1]/@v eq '1'", true],
    "value comparator gt"  => ["2 gt 1", true],
    "quantifier some"      => ["some $a in //a satisfies number($a/@v) > 1", true],
    "quantifier every"     => ["every $a in //a satisfies number($a/@v) >= 1", true],
    "except"               => ["count(//a except //a[@v = 1])", 1.0],
    "intersect"            => ["count(//a intersect //a[@v = 1])", 1.0],
    "node identity is"     => ["string(//a[1] is //a[1])", "true"],
  }.each do |label, (expr, expected)|
    it "evaluates #{label}" do
      expect(doc.xpath(expr)).to eq(expected)
    end
  end
end

RSpec.describe "xs: atomic constructors and sequence-use keys (libleptris 1.9.47-1.9.49)" do
  it "constructs atomics from any expression (Saxon ground truth, 1.9.49)" do
    doc = Leptris::XML::Document.parse("<r><a v='1'>alpha</a></r>")
    expect(doc.xpath("xs:integer('42') + 1")).to eq(43.0)
    expect(doc.xpath("xs:double('1.5') * 2")).to eq(3.0)
    expect(doc.xpath("xs:decimal('2.5') + 1")).to eq(3.5)
    expect(doc.xpath("xs:boolean('true')")).to be(true)
    expect(doc.xpath("xs:string(7)")).to eq("7")
    expect(doc.xpath("xs:anyURI('urn:x')")).to eq("urn:x")
  end

  it "indexes every item of a sequence xsl:key use (#720 fixed in 1.9.47)" do
    expect(Leptris::XML::XSLT.parse(<<~XSL)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="3.0">
        <xsl:key name="k" match="a" use="@v, ."/>
        <xsl:template match="/"><out><xsl:value-of select="count(key('k','1'))"/>|<xsl:value-of select="count(key('k','alpha'))"/></out></xsl:template>
      </xsl:stylesheet>
    XSL
      .apply_to(Leptris::XML::Document.parse("<r><a v='1'>alpha</a></r>")).to_s)
      .to include("<out>1|1</out>")
  end
end

RSpec.describe "XPath 2.0 type operators standalone (libleptris 1.9.50)" do
  let(:doc) { Leptris::XML::Document.parse("<r><a>1</a></r>") }

  {
    "'42' castable as xs:integer" => true,
    "'x' castable as xs:integer"  => false,
    "1.9 cast as xs:integer"      => 1.0,
    "1 treat as xs:integer"       => 1.0,
    "//a instance of node()+"     => true,
    "'s' instance of xs:string"   => true,
    "1 instance of xs:double"     => true,
  }.each do |expr, expected|
    it "evaluates #{expr}" do
      expect(doc.xpath(expr)).to eq(expected)
    end
  end

  it "casts through the constructor semantics (xs:integer truncates toward zero)" do
    expect(doc.xpath("-1.9 cast as xs:integer")).to eq(-1.0)
  end

  # Known edges, not specced as expectations: sequence literals come
  # back as opaque result nodes so `(1,2) instance of xs:integer+`
  # answers over nodes, and an invalid `cast as` returns instead of
  # raising FORG0001 — both tracked with the #683 grammar work.
end


# ruby#153: attribute-node results must come back as usable
# attribute wrappers (name/value faces), not generic Nodes whose
# #name raises — moxml gates native routing on this.
RSpec.describe "attribute-node results" do
  it "wraps as usable attribute nodes" do
    d = Leptris::XML::Document.parse(%(<r><item id="1"/><item id="2"/></r>))
    r = d.xpath("//item/@id")
    expect(r.size).to eq(2)
    first = r.to_a.first
    expect(first.name).to eq("id")
    expect(first.value).to eq("1")
    expect(first.to_s).to eq("1")
  end

  it "serves attribute values through the single-node seam" do
    d = Leptris::XML::Document.parse(%(<r><item id="7"/></r>))
    expect(d.at_xpath("//item/@id").value).to eq("7")
  end
end

RSpec.describe "xpath version pin (libleptris lane 15)" do
  it "evaluates the full 3.1 grammar under :xpath31" do
    doc = Leptris::XML::Document.parse("<r><a>1</a></r>")
    expect(doc.xpath_versioned("//a => count()", :xpath31)).to eq(1.0)
  end

  it "rejects 3.x syntax under :xpath10, accepts classic 1.0" do
    doc = Leptris::XML::Document.parse("<r><a>1</a></r>")
    expect { doc.xpath_versioned("//a => count()", :xpath10) }
      .to raise_error(Leptris::XML::XPathError)
    expect(doc.xpath_versioned("count(//a)", :xpath10)).to eq(1.0)
  end

  it "raises ArgumentError for an unknown version" do
    expect { Leptris::XML::Document.parse("<r/>").xpath_versioned("count(//r)", :bogus) }
      .to raise_error(ArgumentError, /:xpath10 or :xpath31/)
  end
end

RSpec.describe "XPath version selection (leptris-ruby#183, mirroring leptris-py#105)" do
  let(:doc) do
    Leptris::XML::Document.parse(
      %q{<r xmlns:x="urn:x" xmlns:version="urn:v"><x:t id="1"/><version:t/></r>})
  end

  it "accepts the strict 1.0 surface via version:" do
    expect(doc.xpath("count(//x:t)", version: "1.0")).to eq(1.0)
    expect(doc.at_xpath("//x:t[1]/@id", version: "1.0").value).to eq("1")
  end

  it "rejects 3.x syntax under 1.0 and evaluates it under 3.1" do
    expect { doc.xpath("//x:t ! @id", version: "1.0") }
      .to raise_error(Leptris::XML::XPathError)
    expect(doc.xpath("//x:t ! string(@id)", version: "3.1").map(&:content)).to eq(["1"])
  end

  it "raises at the boundary for unknown versions" do
    expect { doc.xpath("//t", version: "2.0") }
      .to raise_error(ArgumentError, /unknown XPath version "2.0"/)
  end

  it "keeps the namespace channels intact — string, symbol, and a prefix literally named version" do
    expect(doc.xpath("//x:t", { "x" => "urn:x" }).size).to eq(1)
    expect(doc.xpath("//x:t", { x: "urn:x" }).size).to eq(1)
    expect(doc.xpath("//version:t", { version: "urn:v" }).size).to eq(1)
  end

  it "refuses version combined with namespace bindings (engine gap)" do
    expect { doc.xpath("//x:t", "x" => "urn:x", version: "1.0") }
      .to raise_error(ArgumentError, /cannot be combined with namespace bindings/)
  end

  it "compiles with a version pin" do
    strict = Leptris::XML::XPath.compile("//x:t[1]/@id", version: "1.0")
    expect(strict.eval(doc).first.value).to eq("1")
    bang = Leptris::XML::XPath.compile("//x:t ! string(@id)", version: "3.1")
    expect(bang.eval(doc).map(&:content)).to eq(["1"])
    expect { Leptris::XML::XPath.compile("//x:t ! @id", version: "1.0").eval(doc) }
      .to raise_error(Leptris::XML::XPathError)
  end

  it "refuses version on css" do
    expect { doc.css("t", version: "1.0") }
      .to raise_error(ArgumentError, /XPath-only/)
  end
end

RSpec.describe "Searchable#at with namespace bindings (ruby#473)" do
  let(:xml) do
    <<~XML
      <svgmap xmlns="http://www.example.org/doc">
        <figure><m:svg xmlns:m="http://www.w3.org/2000/svg"/></figure>
      </svgmap>
    XML
  end

  # The svgmap element: xpath("//svgmap") is nil here — an unprefixed
  # test against a DEFAULT-namespaced element matches nothing
  # (XPath 1.0 §2.3, the same on nokogiri).
  let(:svgmap) { Leptris::XML.parse(xml).root }

  it "delegates the bindings hash to at_xpath" do
    expect(svgmap.at(".//m:svg", "m" => "http://www.w3.org/2000/svg")&.name)
      .to eq("svg")
  end

  it "keeps the array-of-paths form working" do
    expect(svgmap.at([".//m:svg"], "m" => "http://www.w3.org/2000/svg")&.name)
      .to eq("svg")
  end

  it "keeps the css shape working" do
    doc = Leptris::XML.parse('<r><a class="x">t</a></r>')
    expect(doc.at("a.x")&.name).to eq("a")
  end
end

# leptris-ruby#775: Document#xpath answered .size only after
# materializing every row wrapper (the native wrap_xpath_result eager
# pass), while moxml's wrapper — on this same binding — counted from
# the C result. The default path stays lazy now: size/length come from
# the C count, and iteration still takes the one-crossing bulk
# materializer.
RSpec.describe "xpath result stays lazy until iterated (leptris-ruby#775)" do
  let(:doc) { Leptris::XML.parse("<r>" + ("<item id='i'/>" * 400) + "</r>") }

  it "answers size from the C count without minting a wrapper per row" do
    # Warm the compiled-expression cache on a throwaway document: the
    # measured call must hit an identity-cache-COLD document, or the
    # document's wrapper cache hides the allocation the lazy count
    # avoids.
    Leptris::XML.parse("<r><item/></r>").xpath("//item")
    cold = Leptris::XML.parse("<r>" + ("<item id='i'/>" * 400) + "</r>")
    GC.start
    before = GC.stat(:total_allocated_objects)
    n = cold.xpath("//item").size
    allocated = GC.stat(:total_allocated_objects) - before
    expect(n).to eq(400)
    # one wrapper per row would allocate hundreds; the lazy count
    # allocates the NodeSet and a handful of bookkeeping objects.
    expect(allocated).to be < 120
  end

  it "counts without consuming: iteration after size still yields the rows" do
    set = doc.xpath("//item")
    expect(set.size).to eq(400)
    nodes = set.to_a
    expect(nodes.size).to eq(400)
    expect(nodes.first.name).to eq("item")
    expect(nodes.first["id"]).to eq("i")
    expect(set.size).to eq(400)
  end
end

# leptris/leptris#2497: on the small canonical document the engine's own
# eval is ~0.1-0.25 us, while Document#xpath(expr).size cost ~2.8 us and
# TWELVE objects per call — the wrapper mint, not the query, was the
# small-document row. Three cuts: a single-String fast path through
# parse_search_args, one shared AutoPointer releaser (no Method per
# result), and a native TypedData handle that owns the lazy NodeSet's
# result instead of an FFI::AutoPointer (5 objects + a Releaser mint).
# The bounds below FAIL on the pre-fix binding (13 objects on a warm
# document, 26 on the first query of a fresh one) and pass on both
# ownership paths (native TypedData handle / FFI AutoPointer fallback).
RSpec.describe "xpath per-call wrapper cost (leptris/leptris#2497)" do
  let(:doc) { Leptris::XML.parse("<r><user id='101'><name>a</name></user></r>") }

  it "answers a warm small-document query in a bounded number of objects" do
    doc.xpath("//user[@id='101']").size # warm: expression cache + doc handles
    GC.start
    before = GC.stat(:total_allocated_objects)
    results = 20.times.map { doc.xpath("//user[@id='101']").size }
    per_call = (GC.stat(:total_allocated_objects) - before) / 20.0
    expect(results.uniq).to eq([1])
    # pre-fix 13: the splat Array, 4 parse_search_args objects, a minted
    # releaser Method, and the AutoPointer mint (pointer + Releaser +
    # finalizer bookkeeping) around the one FFI result pointer. The
    # post-fix count is 5 on darwin/linux and 8.2 on windows-11-arm
    # (ruby 3.4 there mints extra handle bookkeeping), so the bound
    # stays < 10 — pre-fix (13) still fails it.
    expect(per_call).to be < 10
  end

  it "bounds the first query on a fresh document (the harness shape)" do
    Leptris::XML.parse("<r><user/></r>").xpath("//user") # warm the caches
    docs = 5.times.map do
      Leptris::XML.parse("<r><user id='101'><name>a</name></user></r>")
    end
    GC.start
    before = GC.stat(:total_allocated_objects)
    docs.each { |d| expect(d.xpath("//user[@id='101']").size).to eq(1) }
    per_doc = (GC.stat(:total_allocated_objects) - before) / 5.0
    # pre-fix 26 per fresh document; the document's own handle minting
    # (c_ptr, identity cache) is the remainder.
    expect(per_doc).to be < 22
  end

  it "keeps the result readable and releasable across the native handle" do
    set = doc.xpath("//user")
    expect(set.size).to eq(1)
    expect(set.first["id"]).to eq("101")
    expect(set.to_a.size).to eq(1)
    # many discarded lazy sets: the new dfree must release each result
    # exactly once (a double free here aborts the process)
    200.times { doc.xpath("//user").size }
    GC.start
    expect(doc.xpath("//name").first.content).to eq("a")
  end
end

# leptris-ruby#808: NodeSet#each adopts the C bulk_xpath array
# directly when every row is a finished wrapper — the per-row Ruby
# rebuild loop (equal? sentinel probe + push into a second array)
# is gone; deferred kinds (synthetic attribute / sequence rows,
# compacted NULL slots) answer nil from the C face and take the
# per-index path.
RSpec.describe "xpath NodeSet#each direct bulk adoption (leptris-ruby#808)" do
  let(:doc) do
    Leptris::XML.parse("<r>" + "<item id='i'>v</item>" * 400 + "</r>")
  end

  it "materializes a 400-row element result in a bounded number of objects" do
    3.times { doc.xpath("//item").each { |_| } } # warm caches
    GC.start
    before = GC.stat(:total_allocated_objects)
    5.times { doc.xpath("//item").each { |_| } }
    per_call = (GC.stat(:total_allocated_objects) - before) / 5.0
    # pre-fix 9.8: the rebuild loop's second array + per-row probe
    # bookkeeping; post-fix 6.8 (result handle, NodeSet, lazy bits).
    # Windows: RUBY_FIXNUM_MAX is LONG_MAX/2 with a 32-bit long
    # (2^30-1), so the identity-cache key ULL2NUM(address) in the C
    # bulk path is a freshly allocated Bignum — one per row (measured
    # 407.2 on 3.3, 410.2 on 3.4-arm; darwin/linux addresses are
    # Fixnums and stay at 6.8). The tight bound is meaningful where
    # addresses are Fixnums; Windows gets the row-count bound.
    limit = Gem.win_platform? ? 450 : 8
    expect(per_call).to be < limit
  end

  it "serves every row of the adopted array in order with identity" do
    set = doc.xpath("//item")
    rows = set.to_a
    expect(rows.size).to eq(400)
    expect(rows.map(&:name).uniq).to eq(["item"])
    expect(set[0]).to equal(rows.first)
    expect(set.last).to equal(rows.last)
    # one wrapper per address across evaluations (identity cache)
    expect(doc.xpath("//item").to_a.first).to equal(rows.first)
  end

  it "keeps deferred attribute rows on the per-index path" do
    rows = doc.xpath("//item/@id").to_a
    expect(rows.size).to eq(400)
    expect(rows).to all(be_a(Leptris::XML::ResultAttr))
    expect(rows.first.name).to eq("id")
    expect(rows.first.value).to eq("i")
  end

  it "keeps deferred sequence rows readable through #content" do
    set = doc.xpath("(1, 2, 3)")
    expect(set.map(&:content)).to eq(%w[1 2 3])
    expect(set[1].content).to eq("2")
  end
end
