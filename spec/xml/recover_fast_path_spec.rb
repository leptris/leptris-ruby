# frozen_string_literal: true

require "spec_helper"

# leptris-ruby#697: `recover: true` (the Nokogiri-parity default) is a
# FALLBACK, not the lane. Document.parse rides the strict native fast
# path first for every caller; only when that parse fails does a
# recover: true parse re-run the input through the error-tolerant
# lane. Well-formed input builds the identical DOM under both lanes, so
# default semantics are unchanged while the fast path is reachable by
# default again (~1.5x on serialbench medium).
#
# Lane observability without timing: leptris_parse_string_ex (the
# options-struct entry) is the recover lane's ONLY carrier — the strict
# lane is leptris_parse_string / _flags through the native face when
# loaded, else through FFI. The probe below prepends counters onto those
# entries and records only while a probe is active.
module ParseLaneProbe
  LANES = { ex: :recover, strict: :strict, flags: :strict,
            native_strict: :strict, native_recover: :recover }.freeze
  class << self
    attr_accessor :active
    attr_reader :calls
  end
  @active = false
  @calls = []

  def self.record(entry)
    @calls << LANES.fetch(entry) if @active
  end

  def self.lanes
    @calls.dup
  end
end

module ParseLaneProbeFfi
  def leptris_parse_string_ex(*args)
    ParseLaneProbe.record(:ex)
    super
  end

  def leptris_parse_string(*args)
    ParseLaneProbe.record(:strict)
    super
  end

  def leptris_parse_string_flags(*args)
    ParseLaneProbe.record(:flags)
    super
  end
end

# aarch64-mingw-ucrt freezes Leptris::XML::FFI for Ractor shareability
# (ffi.rb — the ffi gem's libffi #905 workaround), and a frozen module
# takes no prepend: the probe cannot attach there. Lane assertions carry
# :lane_probe and skip on that platform; every behavior assertion (the
# shape battery, the recovered-tree pins, the raise pins) runs everywhere.
FFI_PROBED = begin
  Leptris::XML::FFI.singleton_class.prepend(ParseLaneProbeFfi)
  true
rescue FrozenError
  false
end

NATIVE_PROBED =
  if defined?(Leptris::XML::Native)
    module ParseLaneProbeNative
      def parse_binding_document(*args)
        ParseLaneProbe.record(args.size > 1 && args[1] ? :native_recover : :native_strict)
        super
      end
    end
    begin
      Leptris::XML::Native.singleton_class.prepend(ParseLaneProbeNative)
      true
    rescue FrozenError
      false
    end
  else
    true
  end

LANE_PROBE = FFI_PROBED && NATIVE_PROBED

RSpec.describe "Document.parse: strict fast path first, recover as the fallback (leptris-ruby#697)" do
  before(:each, :lane_probe) do
    skip "the lane probe cannot attach: Leptris::XML::FFI is frozen on #{RUBY_PLATFORM} (ffi.rb)" unless LANE_PROBE
  end
  around do |example|
    ParseLaneProbe.calls.clear
    ParseLaneProbe.active = true
    example.run
  ensure
    ParseLaneProbe.active = false
  end

  # Parses and returns [document, lanes]; the CALLER frees the document.
  def parse_probe(xml, **opts)
    [Leptris::XML::Document.parse(xml, **opts), ParseLaneProbe.lanes]
  end

  # The recover lane reached DIRECTLY — once the fast path runs first,
  # no public entry takes that lane for well-formed input. This is the
  # lane's one carrier (the options-struct entry with recover = 1),
  # wrapped exactly as the fallback wraps it; the CALLER frees.
  def recover_lane(xml)
    options = Leptris::XML::ParseOptions.new(recover: true)
    raw = Leptris::XML::FFI.leptris_parse_string_ex(
      xml, xml.bytesize, options.to_c_struct.pointer, nil
    )
    Leptris::XML::Document.wrap(raw)
  end

  WELL_FORMED = {
    "minimal" => "<r/>",
    "declaration + trailing whitespace" =>
      "<?xml version='1.0'?>\n<r>\n  <a>text</a>\n</r>\n\n",
    "declaration with encoding and standalone" =>
      "<?xml version='1.0' encoding='UTF-8' standalone='yes'?><r/>",
    "byte-order mark" => "\xEF\xBB\xBF<r/>",
    "CRLF line ends" => "<r>\r\n<a>a\r\nb</a>\r\n</r>\r\n",
    "character and predefined entity references" =>
      "<r>&amp;&lt;&gt;&quot;&apos;&#65;&#x42;</r>",
    "references inside attribute values" => "<r a='&lt;&amp;&gt;' b='&#65;'/>",
    "CDATA sections" => "<r><![CDATA[<not markup & stuff>]]>x<![CDATA[]]></r>",
    "comments and processing instructions around and inside the root" =>
      "<!-- c1 --><?pi data?><r><!-- in --><?pi2 x?></r><!-- after --><?pi3?>",
    "DOCTYPE with an internal subset and a general entity" =>
      "<!DOCTYPE r [<!ENTITY e 'v'><!ELEMENT r (#PCDATA)>]><r>&e;</r>",
    "DOCTYPE with PUBLIC and SYSTEM ids" =>
      "<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.0 Strict//EN\" \"http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd\"><r/>",
    "namespaces (default, prefixed, rebinding)" =>
      "<r xmlns='http://d' xmlns:p='http://p' p:a='1' b='2'><p:c xmlns:q='http://q'><q:d/></p:c></r>",
    "whitespace runs inside attribute values" => "<r a='x\n\ty' b=\"  \" c='a  b'/>",
    "mixed content" => "<r>a<b/>c<d>e</d>f</r>",
    "multi-byte UTF-8 text and attribute" => "<r a='😀'>é中文 emoji 😀 ß</r>",
    "duplicate attribute (tolerated identically by both lanes)" =>
      "<r a='1' a='2'/>",
    "nesting 64 deep" => "<r>#{"<a>" * 64}#{"</a>" * 64}</r>",
    "200 siblings with attributes" =>
      (["<r>"] + Array.new(200) { |i| "<a id='#{i}'/>" } + ["</r>"]).join
  }.freeze

  MALFORMED = {
    "mismatched close naming an ancestor" => "<r><a><b>text</wrong></a></r>",
    "unclosed elements at end of document" => "<r><a><b>text</b>",
    "unclosed root" => "<r>",
    "stray close tag" => "<r></x><a/></r>",
    "child closed by its parent's close" => "<r><a></r>",
    "unescaped < in text" => "<r>a < b</r>",
    "unescaped < and & in text with a stray close" => "<r>a < b</wrong></r>",
    "duplicate attribute plus a tag mismatch" => "<r a='1' a='2'><b></c></r>",
    "duplicate attribute plus an unclosed root" => "<r a='1' a='2'>",
    "unrecoverable: second root element" => "<r/><s/>",
    "unrecoverable: text after the root" => "<r/>tail",
    "unrecoverable: truncated start tag" => "<broken",
    "unrecoverable: attribute without a value" => "<r a><b/></r>"
  }.freeze

  # The recovered result the default lane produced BEFORE the fast path
  # existed — pinned verbatim so the fallback cannot drift.
  RECOVERED = {
    "mismatched close naming an ancestor" =>
      ['<?xml version="1.0"?><r><a><b>text</b></a></r>',
       [["Stray close tag </wrong> dropped", :recoverable],
        ["Element b closed implicitly by </a>", :recoverable]]],
    "unclosed elements at end of document" =>
      ['<?xml version="1.0"?><r><a><b>text</b></a></r>',
       [["Element a still open at end of document", :fatal],
        ["Element r still open at end of document", :fatal]]],
    "unclosed root" =>
      ['<?xml version="1.0"?><r/>',
       [["Element r still open at end of document", :fatal]]],
    "stray close tag" =>
      ['<?xml version="1.0"?><r><a/></r>',
       [["Stray close tag </x> dropped", :recoverable]]],
    "child closed by its parent's close" =>
      ['<?xml version="1.0"?><r><a/></r>',
       [["Element a closed implicitly by </r>", :recoverable]]],
    "unescaped < in text" =>
      ['<?xml version="1.0"?><r>a &lt; b</r>',
       [["Unescaped < not allowed in a text node", :fatal]]],
    "unescaped < and & in text with a stray close" =>
      ['<?xml version="1.0"?><r>a &lt; b</r>',
       [["Unescaped < not allowed in a text node", :fatal],
        ["Stray close tag </wrong> dropped", :recoverable]]],
    "duplicate attribute plus a tag mismatch" =>
      ['<?xml version="1.0"?><r a="1"><b/></r>',
       [["Attribute a redefined", :recoverable],
        ["Stray close tag </c> dropped", :recoverable],
        ["Element b closed implicitly by </r>", :recoverable]]],
    "duplicate attribute plus an unclosed root" =>
      ['<?xml version="1.0"?><r a="1"/>',
       [["Attribute a redefined", :recoverable],
        ["Element r still open at end of document", :fatal]]],
    "unrecoverable: second root element" => [nil, []],
    "unrecoverable: text after the root" => [nil, []],
    "unrecoverable: truncated start tag" => [nil, []],
    "unrecoverable: attribute without a value" => [nil, []]
  }.freeze

  describe "the default lane for well-formed input" do
    it "never consults the recover carrier and rides the strict lane once", :lane_probe do
      doc, lanes = parse_probe("<r><a id='1'>text</a><b/></r>")
      expect(lanes).to eq([:strict])
      expect(lanes).not_to include(:recover)
      expect(doc.root.name).to eq("r")
    ensure
      doc&.free
    end

    it "does so for every well-formed shape in the battery", :lane_probe do
      WELL_FORMED.each_value do |xml|
        ParseLaneProbe.calls.clear
        doc, = parse_probe(xml)
        doc&.free
        expect(ParseLaneProbe.lanes).to eq([:strict]), "input: #{xml[0, 60].inspect}"
      end
    end

    it "does so through the top-level Leptris::XML.parse entry", :lane_probe do
      doc = Leptris::XML.parse("<r><a/></r>")
      expect(doc.root.name).to eq("r")
      expect(ParseLaneProbe.lanes).to eq([:strict])
    ensure
      doc&.free
    end

    it "does so through Document.open", :lane_probe do
      Leptris::XML::Document.open("<r/>") do |doc|
        expect(doc.root.name).to eq("r")
      end
      expect(ParseLaneProbe.lanes).to eq([:strict])
    end

    it "keeps the readonly kwarg riding the same lane", :lane_probe do
      doc, lanes = parse_probe("<r/>", readonly: true)
      expect(lanes).to eq([:strict])
      expect(doc.readonly?).to eq(true)
    ensure
      doc&.free
    end

    it "keeps the strict kwarg riding the same lane", :lane_probe do
      doc, lanes = parse_probe("<r/>", strict: true)
      expect(lanes).to eq([:strict])
    ensure
      doc&.free
    end

    it "rides the flags lane once when ParseOptions are given", :lane_probe do
      doc, lanes = parse_probe("<r>\n  <a/>\n</r>", options: Leptris::XML::ParseOptions.noblanks)
      expect(lanes).to eq([:strict])
      expect(lanes).not_to include(:recover)
      expect(doc.root.children.map(&:name)).to eq(["a"])
    ensure
      doc&.free
    end
  end

  describe "DOM equivalence of the strict and recover lanes on well-formed input" do
    def shape(doc)
      [doc.to_xml, doc.errors.map { |e| [e.message, e.severity] }, doc.last_error,
       doc.xml_version, doc.xml_encoding, doc.xml_standalone,
       doc.processing_instructions, doc.comments,
       doc.doctype && [doc.doctype.name, doc.doctype.public_id, doc.doctype.system_id],
       doc.xpath("//node()").to_a.length, doc.root&.name]
    end

    WELL_FORMED.each do |label, xml|
      it "builds the identical DOM for #{label}" do
        strict = Leptris::XML::Document.parse(xml, recover: false)
        recovered = recover_lane(xml)
        expect(shape(strict)).to eq(shape(recovered))
      ensure
        strict&.free
        recovered&.free
      end
    end
  end

  describe "the recover fallback for malformed input" do
    RECOVERED.each do |label, (expected_xml, expected_errors)|
      it "recovers exactly as before: #{label}" do
        doc = Leptris::XML::Document.parse(MALFORMED.fetch(label))
        expect(doc.errors.map { |e| [e.message, e.severity] }).to eq(expected_errors)
        if expected_xml.nil?
          expect(doc.root).to be_nil
        else
          expect(doc.to_xml).to eq(expected_xml)
        end
      ensure
        doc&.free
      end

      it "reaches that result through strict then recover: #{label}", :lane_probe do
        doc, lanes = parse_probe(MALFORMED.fetch(label))
        expect(lanes).to eq(%i[strict recover])
      ensure
        doc&.free
      end
    end

    it "answers the same document as the recover lane called directly" do
      MALFORMED.each_value do |xml|
        default = Leptris::XML::Document.parse(xml)
        recovered = recover_lane(xml)
        expect(default.to_xml).to eq(recovered.to_xml)
        expect(default.errors.map(&:message)).to eq(recovered.errors.map(&:message))
        expect(default.last_error).to eq(recovered.last_error)
      ensure
        default&.free
        recovered&.free
      end
    end

    it "keeps doc.errors readable as SyntaxError records with severity" do
      doc = Leptris::XML::Document.parse("<r><a><b>text</b>")
      expect(doc.errors.map(&:class).uniq).to eq([Leptris::XML::SyntaxError])
      expect(doc.errors.map(&:message)).to eq(["Element a still open at end of document",
                                               "Element r still open at end of document"])
      expect(doc.errors.map(&:fatal?)).to eq([true, true])
    ensure
      doc&.free
    end

    it "consults the recover carrier exactly once after a failed strict parse with ParseOptions",
       :lane_probe do
      doc, lanes = parse_probe("<r><a></r>", options: Leptris::XML::ParseOptions.noblanks)
      expect(lanes).to eq(%i[strict recover])
      expect(doc.to_xml).to eq('<?xml version="1.0"?><r><a/></r>')
    ensure
      doc&.free
    end

    it "keeps an explicit recover: true on the strict lane's success (one parse, no fallback)",
       :lane_probe do
      doc, lanes = parse_probe("<r/>", recover: true)
      expect(lanes).to eq([:strict])
    ensure
      doc&.free
    end
  end

  describe "raise-on-malformed under recover: false" do
    it "raises ParseError with the engine's failure detail" do
      expect { Leptris::XML::Document.parse("<r><a><b>text</wrong></a></r>", recover: false) }
        .to raise_error(Leptris::XML::ParseError, /Opening and ending tag mismatch/)
      expect { Leptris::XML::Document.parse("<broken", recover: false) }
        .to raise_error(Leptris::XML::ParseError, /leptris_parse_string failed/)
    end

    it "never consults the recover carrier", :lane_probe do
      expect { Leptris::XML::Document.parse("<r><a></r>", recover: false) }
        .to raise_error(Leptris::XML::ParseError)
      expect(ParseLaneProbe.lanes).to eq([:strict])
      ParseLaneProbe.calls.clear
      expect { Leptris::XML::Document.parse("<broken", strict: true) }
        .to raise_error(Leptris::XML::ParseError)
      expect(ParseLaneProbe.lanes).to eq([:strict])
    end

    it "raises ParseError with ParseOptions given", :lane_probe do
      expect do
        Leptris::XML::Document.parse("<r><a></r>", options: Leptris::XML::ParseOptions.noblanks,
                                                   recover: false)
      end.to raise_error(Leptris::XML::ParseError)
      expect(ParseLaneProbe.lanes).to eq([:strict])
    end

    it "keeps strict: true raising ParseError" do
      expect { Leptris::XML::Document.parse("<r><a></r>", strict: true) }
        .to raise_error(Leptris::XML::ParseError, /Opening and ending tag mismatch/)
    end

    it "keeps ParseOptions#recover? authoritative when recover: false is passed alongside" do
      doc, = parse_probe("<r><a></r>", options: Leptris::XML::ParseOptions.recovering,
                                       recover: false)
      expect(doc.to_xml).to eq('<?xml version="1.0"?><r><a/></r>')
    ensure
      doc&.free
    end

    it "routes that authoritative recovery through strict then recover", :lane_probe do
      doc, lanes = parse_probe("<r><a></r>", options: Leptris::XML::ParseOptions.recovering,
                                             recover: false)
      expect(lanes).to eq(%i[strict recover])
    ensure
      doc&.free
    end
  end
end
