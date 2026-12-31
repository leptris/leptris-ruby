# frozen_string_literal: true

require "spec_helper"

# Small-document binding fixed cost — the serialbench "small" rows
# (generation small 0.62x vs ox, streaming small 0.78x vs ox, measured
# on bindings riding engines before the #2459 wave).
#
# The engine parses the 281-byte canonical shape in ~0.4us and
# serializes it in ~0.5us (C probe, 1.10.19); the binding must not
# spend multiples of that around each call. Two per-call costs were
# removed:
#
# * SAX::Parser#dispatched_kinds walked eleven Method objects (~4us on
#   Ruby 4.0) for EVERY parser, and callers build a fresh Parser per
#   document (the serialbench harness does). The kind map depends only
#   on the handler's class — singleton methods aside — so it is memoized
#   per class in Ractor-local storage.
# * Native.parse_binding_document minted an FFI::Pointer eagerly although
#   #c_ptr is lazy and the native faces ride the address (one object per
#   parsed document, 4 -> 3, measured standalone); Document#to_xml now
#   reaches the native document face straight from the address (no
#   Method-name discrimination, no Pointer mint).
#
# The gates are GC.stat allocation counts and Method-object counts with
# the collector paused — deterministic on every host, independent of the
# suite's example order (which decides whether earlier specs left the
# process on the native or the FFI lane). Interleaved CPU-time A/B numbers on the
# canonical shape live in the PR: parse 2040 -> 1820 ns (1.09x ->
# 1.22x ox), parse+generate 3500 -> 2820 (0.94x -> 1.11x),
# generate-only 1260 -> 880 (0.71x -> 0.95x), SAX streaming 12760 ->
# 8760 (0.63x -> 0.85x).
SMALL_DOC = <<~XML
  <?xml version="1.0" encoding="UTF-8"?>
  <config>
    <database>
      <host>localhost</host>
      <port>5432</port>
    </database>
    <cache>
      <enabled>true</enabled>
    </cache>
  </config>
XML

RSpec.describe "small-document binding fixed cost" do
  # Allocation and ObjectSpace readings are taken with the collector
  # paused: in the full suite other examples' documents finalize
  # mid-window otherwise, and their finalizers allocate too.
  def allocated_by
    GC.start
    GC.disable
    before = GC.stat(:total_allocated_objects)
    yield
    GC.stat(:total_allocated_objects) - before
  ensure
    GC.enable
  end

  def count_of(klass)
    count = 0
    ObjectSpace.each_object(klass) { count += 1 }
    count
  end

  let(:handler_class) do
    Class.new(Leptris::XML::SAX::Document) do
      attr_reader :elements

      def initialize
        super
        @elements = []
      end

      def start_element(name, attrs = [])
        @elements << name
      end

      def end_element(name); end

      def characters(text); end
    end
  end

  describe "SAX overridden-kind map" do
    it "answers from the per-class memo instead of eleven Method objects per parser" do
      # The first parser of the class computes and caches the map.
      Leptris::XML::SAX::Parser.new(handler_class.new).dispatched_kinds
      # GC off across BOTH counts: a lazy sweep between them collects
      # old, unreachable Method objects and the delta goes negative
      # (the windows-11-arm leg read -178) — with GC disabled the
      # live set is stable and the count is deterministic.
      GC.start
      GC.disable
      methods_before = count_of(Method)
      objects_before = GC.stat(:total_allocated_objects)
      @kinds = Leptris::XML::SAX::Parser.new(handler_class.new).dispatched_kinds
      methods_delta = count_of(Method) - methods_before
      allocated = GC.stat(:total_allocated_objects) - objects_before
      GC.enable
      expect(@kinds.keys).to contain_exactly(:start_element, :end_element, :characters)
      # The uncached walk minted twelve Method objects (eleven probes
      # plus the start_element arity read); the memoized answer mints
      # none.
      expect(methods_delta).to eq(0)
      # ...and allocates only the parser, its ParseOptions flags
      # lookup and the singleton_methods probe (the walk allocated 19+).
      expect(allocated).to be < 16
    end

    it "keeps the memo per class — a second handler class sees its own map" do
      other = Class.new(Leptris::XML::SAX::Document) do
        def comment(text); end
      end
      Leptris::XML::SAX::Parser.new(handler_class.new).dispatched_kinds
      expect(Leptris::XML::SAX::Parser.new(other.new).dispatched_kinds.keys)
        .to eq([:comment])
      expect(Leptris::XML::SAX::Parser.new(handler_class.new).dispatched_kinds.keys)
        .to contain_exactly(:start_element, :end_element, :characters)
    end

    it "computes live for a handler carrying singleton methods" do
      handler = Leptris::XML::SAX::Document.new
      handler.define_singleton_method(:characters) { |_text| }
      expect(Leptris::XML::SAX::Parser.new(handler).dispatched_kinds)
        .to include(:characters)
      # The singleton's kind must not leak into the class memo.
      plain = Leptris::XML::SAX::Document.new
      expect(Leptris::XML::SAX::Parser.new(plain).dispatched_kinds)
        .not_to include(:characters)
    end

    it "recomputes when the handler is swapped" do
      only_comments = Class.new(Leptris::XML::SAX::Document) do
        def comment(text); end
      end
      parser = Leptris::XML::SAX::Parser.new(only_comments.new)
      expect(parser.dispatched_kinds.keys).to eq([:comment])
      parser.document = handler_class.new
      expect(parser.dispatched_kinds.keys)
        .to contain_exactly(:start_element, :end_element, :characters)
    end

    it "delivers every element through a fresh parser per document" do
      handler = handler_class.new
      Leptris::XML::SAX::Parser.new(handler).parse_memory(SMALL_DOC)
      expect(handler.elements).to eq(%w[config database host port cache enabled])
    end
  end

  describe "document serialization" do
    it "serializes from the address lane exactly as the general lane does" do
      document = Leptris::XML.parse(SMALL_DOC)
      expect(document.to_xml(indent: 2)).to eq(
        Leptris::XML::Serialization.to_xml(
          Leptris::XML::Serialization.document_serialize_into,
          document.c_ptr, indent: 2)
      )
      expect(document.to_xml(indent: 2)).to eq(
        Leptris::XML::Serialization.document_xml(
          document.c_address, indent: 2)
      )
      # A document parsed WITH a declaration keeps it even under
      # no_decl (pre-existing engine behavior); both lanes agree.
      expect(document.to_xml(no_decl: true)).to eq(
        Leptris::XML::Serialization.to_xml(
          Leptris::XML::Serialization.document_serialize_into,
          document.c_ptr, no_decl: true)
      )
      expect(Leptris::XML.parse("<config/>").to_xml(no_decl: true))
        .to eq("<config/>")
      expect(document.to_xml(indent: 2, indent_text: true)).to include("<database>")
      expect(document.to_xml(indent: 2, encoding: "UTF-8"))
        .to start_with('<?xml version="1.0" encoding="UTF-8"?>')
      expect(document.to_xml(indent: 2)).to include("    <host>localhost</host>")
    end
  end

  describe "strict parse fast lane" do
    it "returns the same serialization as the general lane" do
      fast = Leptris::XML.parse(SMALL_DOC, recover: false)
      general = Leptris::XML::Document.parse(SMALL_DOC, recover: true)
      expect(fast.class).to eq(general.class)
      expect(fast.to_xml(indent: 2)).to eq(general.to_xml(indent: 2))
      expect(fast.readonly?).to be false
    end

    it "honours readonly:" do
      doc = Leptris::XML.parse(SMALL_DOC, recover: false, readonly: true)
      expect(doc.readonly?).to be true
    end

    it "raises ParseError on malformed input with the engine detail" do
      expect { Leptris::XML.parse("<a>", recover: false) }
        .to raise_error(Leptris::XML::ParseError,
                        /leptris_parse_string failed: XML parse error/)
    end

    it "keeps the per-parse allocation count bounded" do
      Leptris::XML.parse(SMALL_DOC, recover: false)
      GC.start
      GC.disable
      before = GC.stat(:total_allocated_objects)
      10.times { Leptris::XML.parse(SMALL_DOC, recover: false) }
      per_parse = (GC.stat(:total_allocated_objects) - before) / 10.0
      GC.enable
      # Wrapper + Freed struct + TypedData handle (+ the occasional
      # VM-side bookkeeping object); the pre-#2604 path also crossed
      # the options/parse_strict/tap layers.
      expect(per_parse).to be <= 6
    end
  end
end
