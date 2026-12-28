# frozen_string_literal: true

require "spec_helper"
require "stringio"

GAP_BOM = "\xEF\xBB\xBF".freeze

# leptris-ruby#801: SAX streaming feed gaps. The engine's SAX state
# machine (streaming.c, 1.10.19) skips XML 1.0 §2.11 line-end
# normalization and §3.3.3 attribute-value whitespace folding, cannot
# start a Name on a non-ASCII byte, mishandles a DOCTYPE internal
# subset, and has no BOM strip. The binding's InputNormalizer repairs
# all of it on both transports (parse/parse_memory string lane and
# parse_io chunked lane), with identical events across every chunk
# boundary down to one-byte chunks.
RSpec.describe "SAX streaming gaps (#801)" do
  class GapRecordingHandler < Leptris::XML::SAX::Document
    attr_reader :events

    def initialize
      @events = []
    end

    def start_document; @events << [:start_document]; end
    def end_document;   @events << [:end_document]; end
    def start_element(name, attrs = [])
      @events << [:start_element, name, attrs]
    end
    def end_element(name); @events << [:end_element, name]; end
    def characters(text); @events << [:characters, text]; end
    def comment(text); @events << [:comment, text]; end
    def cdata_block(text); @events << [:cdata, text]; end
    def processing_instruction(target, data)
      @events << [:pi, target, data]
    end
    def start_prefix_mapping(prefix, uri)
      @events << [:start_prefix, prefix, uri]
    end
    def end_prefix_mapping(prefix)
      @events << [:end_prefix, prefix]
    end
    def error(message, line = 0, column = 0)
      @events << [:error, message, line, column]
    end
  end

  # IO that hands out exactly +size+ bytes per read, so a document can
  # be streamed one byte at a time across every token boundary.
  class ChunkedGapIO
    def initialize(string, size)
      @string = string
      @size = size
      @pos = 0
    end

    def read(max = nil)
      return nil if @pos >= @string.bytesize

      len = max ? [@size, max].min : @size
      chunk = @string.byteslice(@pos, len)
      @pos += chunk.bytesize
      chunk
    end
  end

  def events_for(input, lane, chunk: 1)
    handler = GapRecordingHandler.new
    parser = Leptris::XML::SAX::Parser.new(handler)
    case lane
    when :string
      parser.parse(input)
    when :io
      parser.parse_io(StringIO.new(input))
    when :chunked
      parser.parse_io(ChunkedGapIO.new(input, chunk))
    end
    handler.events
  rescue Leptris::XML::ParseError
    handler.events
  end

  def text_of(events)
    events.select { |e| e[0] == :characters }.map { |e| e[1] }.join
  end

  def cdata_of(events)
    events.select { |e| e[0] == :cdata }.map { |e| e[1] }.join
  end

  def attrs_of(events, element_name)
    ev = events.find { |e| e[0] == :start_element && e[1] == element_name }
    ev ? ev[2] : nil
  end

  def normalized(events)
    out = []
    events.each do |ev|
      if ev[0] == :characters && out.last && out.last[0] == :characters
        out[-1] = [:characters, out.last[1] + ev[1]]
      elsif ev[0] != :error
        out << ev
      end
    end
    out
  end

  describe "XML 1.0 §2.11 line-end normalization" do
    ["<r>a\r\nb</r>", "<r>a\rb</r>", "<r>a\r\n\rb</r>",
     "<r>a\n\rb</r>"].each_with_index do |xml, i|
      it "folds CRLF and lone CR to LF on both lanes (case #{i})" do
        expected = xml.gsub(/\r\n|\r/, "\n")
        expected = expected.delete_prefix("<r>").delete_suffix("</r>")
        [:string, :io].each do |lane|
          expect(text_of(events_for(xml, lane))).to eq(expected)
        end
      end
    end

    it "normalizes CDATA line endings on both lanes" do
      xml = "<r><![CDATA[a\r\nb\rc]]></r>"
      [:string, :io].each do |lane|
        expect(cdata_of(events_for(xml, lane))).to eq("a\nb\nc")
      end
    end

    it "normalizes comment line endings on both lanes" do
      xml = "<r><!--a\r\nb\rc--></r>"
      [:string, :io].each do |lane|
        ev = events_for(xml, lane).find { |e| e[0] == :comment }
        expect(ev[1]).to eq("a\nb\nc")
      end
    end

    it "folds CRLF at a 4 KiB chunk boundary on the IO lane" do
      xml = "<r>#{"a" * 4095}\r\nb</r>"
      expect(text_of(events_for(xml, :io))).to eq("#{"a" * 4095}\nb")
    end

    it "holds a lone CR at a chunk boundary (one-byte chunks)" do
      xml = "<r>a\r\nb\rc</r>"
      expect(text_of(events_for(xml, :chunked, chunk: 1))).to eq("a\nb\nc")
    end
  end

  describe "XML 1.0 §3.3.3 attribute-value normalization" do
    it "folds literal newline/TAB/CRLF in attribute values to spaces on both lanes" do
      xml = "<r a=\"x\ny\tz\r\nw\"/>"
      [:string, :io].each do |lane|
        expect(attrs_of(events_for(xml, lane), "r")).to eq([["a", "x y z w"]])
      end
    end

    it "folds single-quoted attribute values too" do
      xml = "<r a='x\ny\tw'/>"
      [:string, :io].each do |lane|
        expect(attrs_of(events_for(xml, lane), "r")).to eq([["a", "x y w"]])
      end
    end

    it "keeps character references distinct from literal whitespace (libxml2 parity)" do
      xml = %q{<r a="x&#10;y&#9;z&#13;w"/>}
      [:string, :io].each do |lane|
        expect(attrs_of(events_for(xml, lane), "r"))
          .to eq([["a", "x\ny\tz\rw"]])
      end
    end

    it "normalizes an attribute value spanning a 4 KiB chunk boundary" do
      xml = "<r a=\"#{"x" * 4090}\n#{"y" * 20}\"/>"
      [:io, :chunked].each do |lane|
        got = attrs_of(events_for(xml, lane), "r").first[1]
        expect(got.bytesize).to eq(4090 + 1 + 20)
        expect(got[4090, 3]).to eq(" yy")
      end
    end

    it "normalizes attribute values split across one-byte chunks" do
      xml = "<r a=\"p\r\nq\tr\ns\"/>"
      expect(attrs_of(events_for(xml, :chunked, chunk: 1), "r"))
        .to eq([["a", "p q r s"]])
    end

    it "folds whitespace when there are spaces around '='" do
      xml = "<r a = \"x\ny\"/>"
      [:string, :io].each do |lane|
        expect(attrs_of(events_for(xml, lane), "r")).to eq([["a", "x y"]])
      end
    end

    it "leaves text and CDATA newlines and tabs untouched" do
      xml = "<r>a\tb\nc<![CDATA[d\ne]]></r>"
      [:string, :io].each do |lane|
        ev = events_for(xml, lane)
        expect(text_of(ev)).to eq("a\tb\nc")
        expect(cdata_of(ev)).to eq("d\ne")
      end
    end
  end

  describe "non-ASCII names over the IO transport" do
    it "accepts an element name starting with a non-ASCII byte on both lanes" do
      xml = "<入力/>"
      [:string, :io, :chunked].each do |lane|
        ev = events_for(xml, lane)
        expect(ev).to include([:start_element, "入力", []])
        expect(ev).to include([:end_element, "入力"])
        expect(ev.any? { |e| e[0] == :error }).to be(false)
      end
    end

    it "restores non-ASCII element and attribute names on parse_io" do
      xml = "<入力 属性=\"v\"><子/></入力>"
      [:string, :io, :chunked].each do |lane|
        ev = events_for(xml, lane)
        expect(attrs_of(ev, "入力")).to eq([["属性", "v"]])
        expect(ev.map { |e| e[1] }.compact).to include("入力", "子")
        ev.each do |e|
          expect(e[1].encoding).to eq(Encoding::UTF_8) if e[1].is_a?(String)
        end
      end
    end

    it "keeps underscore names and namespace prefixes intact" do
      xml = %q{<a_b c_d="1"><p:q_x xmlns:p="urn:p"/></a_b>}
      [:string, :io, :chunked].each do |lane|
        ev = events_for(xml, lane)
        expect(attrs_of(ev, "a_b")).to eq([["c_d", "1"]])
        expect(attrs_of(ev, "p:q_x")).to eq([["xmlns:p", "urn:p"]])
        expect(ev).to include([:start_prefix, "p", "urn:p"])
        expect(ev).to include([:end_prefix, "p"])
      end
    end

    it "restores a non-ASCII attribute name after a CRLF tag break" do
      xml = "<r a=\"1\"\r\n属=\"v\"/>"
      [:string, :io].each do |lane|
        expect(attrs_of(events_for(xml, lane), "r"))
          .to eq([["a", "1"], ["属", "v"]])
      end
    end

    it "restores a non-ASCII name split across one-byte chunks" do
      ev = events_for("<入力/>", :chunked, chunk: 1)
      expect(ev).to include([:start_element, "入力", []])
      expect(ev).to include([:end_element, "入力"])
    end

    it "still delivers events for ASCII-named documents through the pre-pass" do
      xml = "<r><a b=\"1\">t</a></r>"
      [:string, :io].each do |lane|
        expect(events_for(xml, lane)).to include([:start_element, "a", [["b", "1"]]])
      end
    end
  end

  describe "internal DTD subsets" do
    it "materializes an ATTLIST default attribute on both lanes" do
      xml = %q{<!DOCTYPE doc [<!ATTLIST e9 attr CDATA "default">]><doc><e9/></doc>}
      [:string, :io, :chunked].each do |lane|
        ev = events_for(xml, lane)
        expect(attrs_of(ev, "e9")).to eq([["attr", "default"]])
        expect(ev.any? { |e| e[0] == :error }).to be(false)
      end
    end

    it "does not override an explicit attribute with the default" do
      xml = %q{<!DOCTYPE doc [<!ATTLIST e9 attr CDATA "default">]><doc><e9 attr="own"/></doc>}
      [:string, :io].each do |lane|
        expect(attrs_of(events_for(xml, lane), "e9")).to eq([["attr", "own"]])
      end
    end

    it "normalizes literal whitespace in an ATTLIST default value" do
      xml = "<!DOCTYPE doc [<!ATTLIST e9 attr CDATA \"de\tfault\">]><doc><e9/></doc>"
      [:string, :io].each do |lane|
        expect(attrs_of(events_for(xml, lane), "e9"))
          .to eq([["attr", "de fault"]])
      end
    end

    it "skips #IMPLIED and #REQUIRED declarations" do
      xml = %q{<!DOCTYPE doc [<!ATTLIST e9 a CDATA #IMPLIED b CDATA #REQUIRED>]><doc><e9 b="1"/></doc>}
      [:string, :io].each do |lane|
        expect(attrs_of(events_for(xml, lane), "e9")).to eq([["b", "1"]])
      end
    end

    it "expands an internal general entity in content on both lanes" do
      xml = %q{<!DOCTYPE doc [<!ENTITY e "hello">]><doc>&e;</doc>}
      [:string, :io, :chunked].each do |lane|
        ev = events_for(xml, lane)
        expect(text_of(ev)).to eq("hello")
        expect(ev.any? { |e| e[0] == :error }).to be(false)
      end
    end

    it "expands an internal entity inside an attribute value" do
      xml = %q{<!DOCTYPE doc [<!ENTITY e "hello">]><doc a="x&e;y"/>}
      [:string, :io].each do |lane|
        expect(attrs_of(events_for(xml, lane), "doc")).to eq([["a", "xhelloy"]])
      end
    end

    it "expands nested entities and entity values containing '>'" do
      xml = %q{<!DOCTYPE doc [<!ENTITY g "a>b"><!ENTITY a "&g;">]><doc>&a;</doc>}
      [:string, :io].each do |lane|
        expect(text_of(events_for(xml, lane))).to eq("a>b")
      end
    end

    it "expands markup inside an entity replacement text" do
      xml = %q{<!DOCTYPE doc [<!ENTITY m "<b>hi</b>">]><doc>&m;</doc>}
      [:string, :io].each do |lane|
        ev = events_for(xml, lane)
        expect(ev).to include([:start_element, "b", []])
        expect(text_of(ev)).to eq("hi")
      end
    end

    it "still accepts a plain and a SYSTEM DOCTYPE" do
      [%q{<!DOCTYPE doc><doc/>}, %q{<!DOCTYPE doc SYSTEM "doc.dtd"><doc/>}].each do |xml|
        [:string, :io].each do |lane|
          ev = events_for(xml, lane)
          expect(ev).to include([:start_element, "doc", []])
          expect(ev.any? { |e| e[0] == :error }).to be(false)
        end
      end
    end

    it "parses a subset with a comment and other declarations across chunks" do
      xml = %q{<!DOCTYPE doc [<!ELEMENT doc ANY><!-- note > ] --><!ATTLIST doc a CDATA "x"><!ENTITY e "hi">]><doc>&e;</doc>}
      [:string, :io, :chunked].each do |lane|
        ev = events_for(xml, lane)
        expect(attrs_of(ev, "doc")).to eq([["a", "x"]])
        expect(text_of(ev)).to eq("hi")
      end
    end

    it "parses a subset larger than one 4 KiB chunk on the IO lane" do
      pad = "x" * 5000
      xml = %Q{<!DOCTYPE doc [<!ENTITY e "#{pad}">]><doc>&e;</doc>}
      ev = events_for(xml, :io)
      expect(text_of(ev)).to eq(pad)
    end
  end

  describe "leading UTF-8 BOM" do
        it "strips a leading BOM on both lanes" do
      xml = GAP_BOM + "<r>a</r>"
      [:string, :io].each do |lane|
        ev = events_for(xml, lane)
        expect(ev).to include([:start_element, "r", []])
        expect(text_of(ev)).to eq("a")
        expect(ev.any? { |e| e[0] == :error }).to be(false)
      end
    end

    it "strips a BOM split across one-byte chunks" do
      xml = GAP_BOM + "<r/>"
      ev = events_for(xml, :chunked, chunk: 1)
      expect(ev).to include([:start_element, "r", []])
      expect(ev.any? { |e| e[0] == :error }).to be(false)
    end

    it "combines BOM, CRLF and non-ASCII names" do
      xml = GAP_BOM + "<入力>\r\n<子/></入力>"
      ev = events_for(xml, :chunked, chunk: 1)
      expect(ev).to include([:start_element, "入力", []])
      expect(ev).to include([:start_element, "子", []])
      expect(text_of(ev)).to eq("\n")
    end
  end

  describe "lane parity across chunk sizes" do
    documents = [
      "<r a=\"1\"><b>x</b></r>",
      "<r>a\r\nb\rc</r>",
      "<r a=\"x\r\ny\rz\tw\"/>",
      %q{<r a="x&#10;y&#9;z&#13;w"/>},
      "<入力 属性=\"v\"><子/></入力>",
      %q{<a_b c_d="1"><p:q_x xmlns:p="urn:p"/></a_b>},
      %q{<!DOCTYPE doc [<!ATTLIST e9 attr CDATA "default">]><doc><e9/></doc>},
      %q{<!DOCTYPE doc [<!ENTITY e "hello">]><doc>&e;</doc>},
      GAP_BOM + "<r>a\r\nb</r>",
      "<?xml version=\"1.0\"?>\n<!-- c -->\n<library xmlns:foo=\"http://f\">\n  <book id=\"1\"><title lang=\"en\">Ruby</title></book>\n</library>\n"
    ]

    documents.each_with_index do |xml, i|
      it "string, StringIO and 1-byte-chunked IO agree (document #{i})" do
        base = normalized(events_for(xml, :string))
        expect(normalized(events_for(xml, :io))).to eq(base)
        expect(normalized(events_for(xml, :chunked, chunk: 1))).to eq(base)
      end
    end
  end

  describe "DOM fallback (streaming: false) attribute parity" do
    it "normalizes raw attribute whitespace and character references" do
      ev = []
      handler = Class.new(Leptris::XML::SAX::Document) do
        define_method(:start_element) { |n, a = []| ev << [n, a] }
      end.new
      Leptris::XML::SAX::Parser.new(handler, streaming: false)
        .parse(%(<r a="x\ny\tz\r\nw" b="p&#10;q"/>))
      expect(ev).to eq([["r", [["a", "x y z w"], ["b", "p\nq"]]]])
    end
  end
end
