# frozen_string_literal: true

require "leptris/xml"
require "stringio"

# Native SAX transport event-materialization fast paths (#2604):
#
# * Attribute-less start_element events hand the handler a shared,
#   frozen empty attrs Array instead of minting an Array per event.
#   Handlers only read attrs (Array of [name, value] pairs); mutating
#   it now raises FrozenError, and the shared object is the same
#   instance for every attribute-less start across parses.
# * end_element hands back the same String object start_element
#   received for that element (the transport keeps a LIFO stack of the
#   start-tag name Strings) — one String allocation less per element.
#   The content is re-checked against the engine's name at close: a
#   handler that mutated the name String in place still receives the
#   true end-tag name as a fresh String.
#
# The gates are object identity / frozen state, deterministic on every
# host, and only meaningfully assert on the native transport.
RSpec.describe "SAX native transport event fast paths" do
  let(:handler_class) do
    Class.new do
      attr_reader :events

      def initialize
        @events = []
      end

      def start_element(name, attrs = [])
        @events << [:start, name, attrs]
        yield(name, attrs) if block_given?
      end

      def end_element(name)
        @events << [:end, name]
      end

      def characters(string)
        @events << [:chars, string] unless string.strip.empty?
      end
    end
  end

  before do
    skip "native transport not loaded (FFI surface)" unless
      defined?(Leptris::XML::NATIVE_FAST)
  end

  it "shares one frozen empty attrs Array across attribute-less starts" do
    h = handler_class.new
    Leptris::XML::SAX::Parser.new(h).parse_memory(
      "<r><a/><b>x</b></r>")
    starts = h.events.select { |e| e[0] == :start }
    expect(starts.map { |e| e[1] }).to eq(%w[r a b])
    starts.each do |e|
      expect(e[2]).to eq([])
      expect(e[2]).to be_frozen
    end
    expect(starts[0][2]).to equal(starts[1][2])
    expect(starts[1][2]).to equal(starts[2][2])

    # A second parse returns the same shared object (no per-event alloc).
    h2 = handler_class.new
    Leptris::XML::SAX::Parser.new(h2).parse_memory("<z/>")
    expect(h2.events[0][2]).to equal(starts[0][2])
  end

  it "passes attributes as a fresh mutable [name, value] pair array" do
    h = handler_class.new
    Leptris::XML::SAX::Parser.new(h).parse_memory(
      '<r a="1" b="2"><c/></r>')
    starts = h.events.select { |e| e[0] == :start }
    expect(starts[0][2]).to eq([%w[a 1], %w[b 2]])
    expect(starts[0][2]).not_to be_frozen
    expect(starts[1][2]).to be_frozen
    # Mutating the handler's pairs array never leaks into a later parse.
    starts[0][2] << %w[c 3]
    h2 = handler_class.new
    Leptris::XML::SAX::Parser.new(h2).parse_memory('<r a="1"/>')
    expect(h2.events[0][2]).to eq([%w[a 1]])
  end

  it "reuses the start_element name String for end_element" do
    h = handler_class.new
    Leptris::XML::SAX::Parser.new(h).parse_memory(
      "<r><a><b/></a><c/></r>")
    starts = h.events.select { |e| e[0] == :start }
    ends = h.events.select { |e| e[0] == :end }
    expect(starts.map { |e| e[1] }).to eq(%w[r a b c])
    expect(ends.map { |e| e[1] }).to eq(%w[b a c r])
    by_name = starts.to_h { |e| [e[1], e[1]] }
    ends.each { |e| expect(e[1]).to equal(by_name[e[1]]) }
  end

  it "gives the true end-tag name when the handler mutates the name String" do
    mutator = Class.new do
      attr_reader :events

      def initialize
        @events = []
      end

      def start_element(name, _attrs = [])
        @events << [:start, name.dup]
        name << "-mutated"
      end

      def end_element(name)
        @events << [:end, name]
      end
    end.new
    Leptris::XML::SAX::Parser.new(mutator).parse_memory("<r><a/></r>")
    expect(mutator.events).to eq([
      [:start, "r"], [:start, "a"],
      [:end, "a"], [:end, "r"]
    ])
    mutator.events.select { |e| e[0] == :end }.each do |e|
      expect(e[1]).not_to end_with("-mutated")
    end
  end

  it "keeps the reuse contract on the IO/feed transport" do
    h = handler_class.new
    Leptris::XML::SAX::Parser.new(h).parse_io(
      StringIO.new("<r><a/><b>x</b></r>"))
    starts = h.events.select { |e| e[0] == :start }
    ends = h.events.select { |e| e[0] == :end }
    expect(ends.map { |e| e[1] }).to eq(%w[a b r])
    by_name = starts.to_h { |e| [e[1], e[1]] }
    ends.each { |e| expect(e[1]).to equal(by_name[e[1]]) }
    expect(starts[0][2]).to be_frozen
    expect(starts[0][2]).to eq([])
  end
end
