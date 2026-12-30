# frozen_string_literal: true

require "spec_helper"

# leptris-ruby#697: `recover: true` (the Nokogiri-parity default) is a
# FALLBACK, not the lane. Document.parse rides the strict native fast
# path first for every caller; only when that parse fails does a
# recover: true parse re-run the input through the error-tolerant
# lane. Well-formed input builds the identical DOM under both lanes, so
# default semantics are unchanged while the fast path is reachable by
# default again.
#
# Lane observability without timing — counters prepended onto the
# Ruby-side seams each lane MUST cross:
#
#   strict lane   :: the native face (Native.parse_binding_document)
#                    when the compiled layer is loaded, else FFI's
#                    leptris_parse_string / leptris_parse_string_flags
#                    (the flags lane is FFI-only — no native face)
#   recover lane  :: leptris_parse_string_ex, the options-struct entry
#                    — recover is a struct field, not a parse flag —
#                    whose Ruby-side twin is ParseOptions#to_c_struct
#                    (only parse_recovering builds a C options struct)
#
# CONFIGURATION-AWARE (windows-11-arm): ffi.rb freezes Leptris::XML::FFI
# at load on aarch64-mingw-ucrt (Library#freeze — the Ractor redemption
# path for ffi's un-shareable Proc wrappers there), so its entries
# cannot be prepended (FrozenError at load). Each probe is installed
# only when its target is not frozen — the frozen state is read up
# front, nothing is rescued — and a lane assertion skips explicitly,
# naming the configuration, only when no probe could be installed on
# an entry that lane crosses. On windows-11-arm the native face and
# ParseOptions#to_c_struct still carry the strict and recover lanes,
# so only the FFI-only flags lane skips there. The tree, diagnostic
# and raise pins never depend on the probes and run everywhere.
module ParseLaneProbe
  ENTRY_LANE = { ex: :recover, strict: :strict, flags: :strict,
                 native_strict: :strict, native_recover: :recover,
                 struct: :recover }.freeze

  # No probe on any strict-lane entry: FFI frozen AND no native layer.
  UNAVAILABLE =
    "lane assertions skipped: Leptris::XML::FFI is frozen in this " \
    "configuration (ffi.rb — Library#freeze on aarch64-mingw-ucrt, the " \
    "Ractor redemption path) and the native layer is not loaded, so " \
    "the strict lane crosses no entry a probe can observe"

  # The flags lane has no native face: FFI-only by construction.
  FLAGS_UNAVAILABLE =
    "flags-lane assertions skipped: ParseOptions parses ride FFI's " \
    "leptris_parse_string_flags (no native face) and " \
    "Leptris::XML::FFI is frozen in this configuration (ffi.rb — " \
    "Library#freeze on aarch64-mingw-ucrt), so the entry cannot be " \
    "prepended"

  class << self
    attr_accessor :active
    attr_writer :ffi_probe, :native_probe, :struct_probe
    attr_reader :calls
  end
  @active = false
  @calls = []
  @ffi_probe = @native_probe = @struct_probe = false

  def self.record(entry)
    @calls << entry if @active
  end

  # The lanes consulted, in call order. With the FFI probe installed the
  # recover lane is read off leptris_parse_string_ex itself; the
  # options-struct build is the same lane's twin and is dropped so the
  # lane is never counted twice.
  def self.lanes
    recorded = ffi_probe? ? @calls.reject { |entry| entry == :struct } : @calls
    recorded.map { |entry| ENTRY_LANE.fetch(entry) }
  end

  def self.ffi_probe?
    @ffi_probe
  end

  def self.native_probe?
    @native_probe
  end

  # The default lane's strict parse: native face, else FFI
  # leptris_parse_string.
  def self.strict_observable?
    native_probe? || ffi_probe?
  end

  # The flags lane (ParseOptions given): FFI-only.
  def self.flags_observable?
    ffi_probe?
  end

  def self.recover_observable?
    ffi_probe? || @struct_probe
  end

  def self.default_lanes_observable?
    strict_observable? && recover_observable?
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

module ParseLaneProbeNative
  def parse_binding_document(*args)
    ParseLaneProbe.record(args.size > 1 && args[1] ? :native_recover : :native_strict)
    super
  end
end

module ParseLaneProbeStruct
  def to_c_struct
    ParseLaneProbe.record(:struct)
    super
  end
end

unless Leptris::XML::FFI.frozen? || Leptris::XML::FFI.singleton_class.frozen?
  Leptris::XML::FFI.singleton_class.prepend(ParseLaneProbeFfi)
  ParseLaneProbe.ffi_probe = true
end
if defined?(Leptris::XML::Native) && !Leptris::XML::Native.singleton_class.frozen?
  Leptris::XML::Native.singleton_class.prepend(ParseLaneProbeNative)
  ParseLaneProbe.native_probe = true
end
unless Leptris::XML::ParseOptions.frozen?
  Leptris::XML::ParseOptions.prepend(ParseLaneProbeStruct)
  ParseLaneProbe.struct_probe = true
end

RSpec.describe "Document.parse: strict fast path first, recover as the fallback (leptris-ruby#697)" do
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
    # engine 1.10.27 (#2545): XML 1.0 §3.1 WFC Unique Att Spec — the
    # strict lane rejects a repeated attribute name ("Attribute a
    # redefined"); the recover lane keeps first-wins and records the
    # RECOVER diagnostic.
    "duplicate attribute (strict lane rejects; recover keeps first-wins)" => "<r a='1' a='2'/>",
    "duplicate attribute plus a tag mismatch" => "<r a='1' a='2'><b></c></r>",
    "duplicate attribute plus an unclosed root" => "<r a='1' a='2'>",
    "second root element (extra content after the root)" => "<r/><s/>",
    "text after the root (extra content)" => "<r/>tail",
    "truncated start tag" => "<broken",
    "attribute without a value" => "<r a><b/></r>"
  }.freeze

  # The recover fallback's verdict per malformed shape. The TREES are
  # libxml2's XML_PARSE_RECOVER verdicts (engine 1.10.11 through
  # 1.10.13, #2428/#2440 parity: read off libxml2 2.13.9 through
  # Nokogiri 1.19.8); the messages are leptris's own narration of each
  # recovery. Every malformed shape above now matches libxml2's tree.
  RECOVERED = {
    "mismatched close naming an ancestor" =>
      ['<?xml version="1.0"?><r><a><b>text</b></a></r>',
       [["Element b closed implicitly by </wrong>", :recoverable]]],
    "unclosed elements at end of document" =>
      ['<?xml version="1.0"?><r><a><b>text</b></a></r>',
       [["Element a still open at end of document", :fatal],
        ["Element r still open at end of document", :fatal]]],
    "unclosed root" =>
      ['<?xml version="1.0"?><r/>',
       [["Element r still open at end of document", :fatal]]],
    "stray close tag" =>
      ['<?xml version="1.0"?><r/>',
       [["Element r closed implicitly by </x>", :recoverable],
        ["Extra content at the end of the document", :recoverable]]],
    "child closed by its parent's close" =>
      ['<?xml version="1.0"?><r><a/></r>',
       [["Element a closed implicitly by </r>", :recoverable],
        ["Element r still open at end of document", :fatal]]],
    "unescaped < in text" =>
      ['<?xml version="1.0"?><r>a  b</r>',
       [["Unescaped < not allowed in a text node", :fatal]]],
    "unescaped < and & in text with a stray close" =>
      ['<?xml version="1.0"?><r>a  b</r>',
       [["Unescaped < not allowed in a text node", :fatal],
        ["Element r closed implicitly by </wrong>", :recoverable],
        ["Extra content at the end of the document", :recoverable]]],
    "duplicate attribute (strict lane rejects; recover keeps first-wins)" =>
      ['<?xml version="1.0"?><r a="1"/>',
       [["Attribute a redefined", :recoverable]]],
    "duplicate attribute plus a tag mismatch" =>
      ['<?xml version="1.0"?><r a="1"><b/></r>',
       [["Attribute a redefined", :recoverable],
        ["Element b closed implicitly by </c>", :recoverable]]],
    "duplicate attribute plus an unclosed root" =>
      ['<?xml version="1.0"?><r a="1"/>',
       [["Attribute a redefined", :recoverable],
        ["Element r still open at end of document", :fatal]]],
    "second root element (extra content after the root)" =>
      ['<?xml version="1.0"?><r/>',
       [["Extra content at the end of the document", :recoverable]]],
    "text after the root (extra content)" =>
      ['<?xml version="1.0"?><r/>',
       [["Extra content at the end of the document", :recoverable]]],
    # engine 1.10.13 (#2440): both used to be rootless (#547 fallback).
    "truncated start tag" =>
      ['<?xml version="1.0"?><broken/>',
       [["Couldn't find end of Start Tag broken", :fatal]]],
    "attribute without a value" =>
      ['<?xml version="1.0"?><r><b/></r>',
       [["Specification mandates value for attribute a", :recoverable]]]
  }.freeze

  # ---- tree and diagnostic pins: no probe, every configuration ----------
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
      it "recovers like libxml2 (engine #2428 parity): #{label}" do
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

    it "carries the caller's ParseOptions flags into the fallback" do
      doc = Leptris::XML::Document.parse("<r>\n  <a/>\n</r>",
                                         options: Leptris::XML::ParseOptions.noblanks)
      expect(doc.to_xml).to eq('<?xml version="1.0"?><r><a/></r>')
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

    it "raises ParseError with ParseOptions given" do
      expect do
        Leptris::XML::Document.parse("<r><a></r>", options: Leptris::XML::ParseOptions.noblanks,
                                                   recover: false)
      end.to raise_error(Leptris::XML::ParseError)
    end

    it "keeps strict: true raising ParseError" do
      expect { Leptris::XML::Document.parse("<r><a></r>", strict: true) }
        .to raise_error(Leptris::XML::ParseError, /Opening and ending tag mismatch/)
    end

    it "keeps ParseOptions#recover? authoritative when recover: false is passed alongside" do
      doc = Leptris::XML::Document.parse("<r><a></r>", options: Leptris::XML::ParseOptions.recovering,
                                                       recover: false)
      expect(doc.to_xml).to eq('<?xml version="1.0"?><r><a/></r>')
    ensure
      doc&.free
    end
  end

  # ---- lane assertions: probe-dependent, skip explicitly when unobservable
  describe "which engine entry each parse crosses" do
    before do
      skip ParseLaneProbe::UNAVAILABLE unless ParseLaneProbe.default_lanes_observable?
    end

    it "rides the strict lane once for well-formed input, never the recover carrier" do
      doc, lanes = parse_probe("<r><a id='1'>text</a><b/></r>")
      expect(lanes).to eq([:strict])
      expect(doc.root.name).to eq("r")
    ensure
      doc&.free
    end

    it "does so for every well-formed shape in the battery" do
      WELL_FORMED.each_value do |xml|
        ParseLaneProbe.calls.clear
        doc, = parse_probe(xml)
        doc&.free
        expect(ParseLaneProbe.lanes).to eq([:strict]), "input: #{xml[0, 60].inspect}"
      end
    end

    it "does so through the top-level Leptris::XML.parse entry" do
      doc = Leptris::XML.parse("<r><a/></r>")
      expect(doc.root.name).to eq("r")
      expect(ParseLaneProbe.lanes).to eq([:strict])
    ensure
      doc&.free
    end

    it "does so through Document.open" do
      Leptris::XML::Document.open("<r/>") do |doc|
        expect(doc.root.name).to eq("r")
      end
      expect(ParseLaneProbe.lanes).to eq([:strict])
    end

    it "keeps the readonly kwarg on the strict lane" do
      doc, lanes = parse_probe("<r/>", readonly: true)
      expect(lanes).to eq([:strict])
      expect(doc.readonly?).to eq(true)
    ensure
      doc&.free
    end

    it "keeps an explicit recover: true on the strict lane when the strict parse succeeds" do
      doc, lanes = parse_probe("<r/>", recover: true)
      expect(lanes).to eq([:strict])
    ensure
      doc&.free
    end

    it "consults the strict lane then the recover carrier for every malformed shape" do
      MALFORMED.each_value do |xml|
        ParseLaneProbe.calls.clear
        doc, = parse_probe(xml)
        doc&.free
        expect(ParseLaneProbe.lanes).to eq(%i[strict recover]), "input: #{xml[0, 60].inspect}"
      end
    end

    it "consults the recover carrier exactly once per failed strict parse" do
      doc, lanes = parse_probe("<r><a></r>")
      expect(lanes).to eq(%i[strict recover])
      expect(doc.to_xml).to eq('<?xml version="1.0"?><r><a/></r>')
    ensure
      doc&.free
    end

    it "never consults the recover carrier under recover: false" do
      expect { Leptris::XML::Document.parse("<r><a></r>", recover: false) }
        .to raise_error(Leptris::XML::ParseError)
      expect(ParseLaneProbe.lanes).to eq([:strict])
    end

    it "never consults the recover carrier under strict: true" do
      expect { Leptris::XML::Document.parse("<broken", strict: true) }
        .to raise_error(Leptris::XML::ParseError)
      expect(ParseLaneProbe.lanes).to eq([:strict])
    end

    it "lets ParseOptions#recover? drive the fallback when recover: false is passed alongside" do
      doc, lanes = parse_probe("<r><a></r>", options: Leptris::XML::ParseOptions.recovering,
                                             recover: false)
      expect(lanes).to eq(%i[strict recover])
      expect(doc.to_xml).to eq('<?xml version="1.0"?><r><a/></r>')
    ensure
      doc&.free
    end

    describe "the flags lane (ParseOptions given)" do
      before do
        skip ParseLaneProbe::FLAGS_UNAVAILABLE unless ParseLaneProbe.flags_observable?
      end

      it "rides the flags lane once for well-formed input, never the recover carrier" do
        doc, lanes = parse_probe("<r>\n  <a/>\n</r>", options: Leptris::XML::ParseOptions.noblanks)
        expect(lanes).to eq([:strict])
        expect(doc.root.children.map(&:name)).to eq(["a"])
      ensure
        doc&.free
      end

      it "consults the flags lane then the recover carrier for malformed input" do
        doc, lanes = parse_probe("<r><a></r>", options: Leptris::XML::ParseOptions.noblanks)
        expect(lanes).to eq(%i[strict recover])
        expect(doc.to_xml).to eq('<?xml version="1.0"?><r><a/></r>')
      ensure
        doc&.free
      end

      it "never consults the recover carrier under recover: false" do
        expect do
          Leptris::XML::Document.parse("<r><a></r>", options: Leptris::XML::ParseOptions.noblanks,
                                                     recover: false)
        end.to raise_error(Leptris::XML::ParseError)
        expect(ParseLaneProbe.lanes).to eq([:strict])
      end
    end
  end
end
