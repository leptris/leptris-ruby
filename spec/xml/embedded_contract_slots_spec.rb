# frozen_string_literal: true

require "spec_helper"
begin
  require "leptris/xml/native_layer"
rescue LoadError
end

# leptris-ruby#808: the embedded consumer-contract slots on NativeNode
# and the C walk faces built on them (define_hot_text,
# define_hot_children, define_node_set_each, serialize epoch). These
# specs exercise the binding faces directly with real documents and
# real wrapper classes.
if defined?(Leptris::XML::NativeNode)
  module Embedded808
    class Context
      def initialize
        @children_generation = 0
      end

      def bump
        @children_generation += 1
      end
    end

    class NodeSet
      class << self
        attr_accessor :ruby_each_calls
      end

      attr_reader :nodes, :context, :parent_node

      def initialize(nodes, context, parent_node = nil, prewrapped: false,
                     ordered: false, wrapped: nil)
        @nodes = nodes
        @context = context
        @parent_node = parent_node
        @prewrapped = prewrapped
        @adopted_gen = nil
      end

      def each(&block)
        return to_enum(:each) unless block

        self.class.ruby_each_calls = self.class.ruby_each_calls.to_i + 1
        (@nodes || []).each(&block)
        self
      end
      alias_method :__each_ruby, :each
    end

    module Contract
      class << self
        attr_accessor :stamp, :fallback_set, :doc_state_calls

        def reset!
          @stamp = 0
          @fallback_set = nil
          @doc_state_calls = 0
        end
      end
      reset!

      def doc_state_stamp
        Contract.doc_state_calls += 1
        Contract.stamp
      end

      def __children_ruby
        Contract.fallback_set
      end
    end

    ELEMENT = Class.new(Leptris::XML::NativeNode) { include Contract }
    TEXT = Class.new(Leptris::XML::NativeNode) { include Contract }
    COMMENT = Class.new(Leptris::XML::NativeNode) { include Contract }
    CDATA = Class.new(Leptris::XML::NativeNode) { include Contract }
    PI = Class.new(Leptris::XML::NativeNode) { include Contract }
    KINDS = [ELEMENT, TEXT, COMMENT, CDATA, PI].freeze
  end
end

RSpec.describe "NativeNode embedded contract slots (leptris-ruby#808)",
               if: defined?(Leptris::XML::NativeNode) &&
                   Leptris::XML::NativeNode.method_defined?(:contract_prime) do
  let(:doc) { Leptris::XML::Document.parse("<r><a>one</a><b>two</b></r>") }
  let(:root) { doc.native_node }

  before do
    skip "binding lacks the embedded contract slots" unless
      defined?(Embedded808) &&
        Leptris::XML::Native.respond_to?(:define_hot_children)

    Leptris::XML::Native.define_hot_children(
      Embedded808::ELEMENT, Embedded808::NodeSet, Embedded808::Contract,
    )
    Leptris::XML::Native.define_hot_children(
      Embedded808::TEXT, Embedded808::NodeSet, Embedded808::Contract,
    )
    if Leptris::XML::Native.respond_to?(:define_node_set_each)
      Leptris::XML::Native.define_node_set_each(Embedded808::NodeSet)
    end
    Embedded808::Contract.reset!
    Embedded808::NodeSet.ruby_each_calls = 0
  end

  def primed_root(ctx, adapter = :adapter)
    parsed = Leptris::XML::Document.parse(
      "<r><a>one</a><b><c>two</c></b></r>",
    )
    parsed.register_wrapper_klasses(Embedded808::KINDS)
    wrapper = Embedded808::ELEMENT.from(parsed, parsed.native_node)
    wrapper.contract_prime(ctx, adapter)
    [parsed, wrapper]
  end

  describe "contract_* slots" do
    it "round-trips the contract state through the C struct" do
      expect(root.contract_primed?).to be(false)
      expect(root.contract_context).to be_nil
      expect(root.contract_native).to be_nil

      root.contract_prime(doc, Leptris::XML::Native)
      expect(root.contract_primed?).to be(true)
      expect(root.contract_native).to equal(root)
      expect(root.contract_context).to equal(doc)
      expect(root.contract_adapter).to equal(Leptris::XML::Native)

      root.contract_node_type_set(:element)
      expect(root.contract_node_type).to eq(:element)
      root.contract_parent_set(doc)
      expect(root.contract_parent).to equal(doc)
      root.contract_stamp_set(12)
      expect(root.contract_stamp).to eq(12)
      children = []
      root.contract_children_set(children)
      expect(root.contract_children).to equal(children)
      root.contract_children_gen_set(3)
      expect(root.contract_children_gen).to eq(3)

      root.contract_parent_set(nil)
      expect(root.contract_parent).to be_nil
      root.contract_children_set(nil)
      expect(root.contract_children).to be_nil
      root.contract_stamp_set(nil)
      expect(root.contract_stamp).to be_nil
    end

    it "marks slot-held values for the GC" do
      root.contract_prime(doc, Leptris::XML::Native)
      payload = Array.new(8) { |i| +"slot-payload-#{i}" }
      root.contract_children_set(payload)
      root.contract_stamp_set(+"stamp-#{'x' * 32}")
      root.contract_parent_set(doc)
      payload = nil
      GC.start(full_mark: true, immediate_sweep: true)
      expect(root.contract_children).to eq(
        Array.new(8) { |i| "slot-payload-#{i}" },
      )
      expect(root.contract_stamp).to eq("stamp-#{'x' * 32}")
      expect(root.contract_parent).to equal(doc)
    end
  end

  describe "define_hot_text" do
    before do
      skip "binding lacks define_hot_text" unless
        Leptris::XML::Native.respond_to?(:define_hot_text)
    end

    let(:hot_class) do
      fallback = Module.new do
        def __text_ruby
          "ruby:#{text_read}"
        end
      end
      Class.new(Leptris::XML::NativeNode) { include fallback }.tap do |klass|
        Leptris::XML::Native.define_hot_text(klass)
      end
    end

    it "serves marker-free UTF-8 element text straight from C" do
      parsed = Leptris::XML::Document.parse("<r><a>hello</a>tail</r>")
      node = hot_class.from(parsed, parsed.native_node)
      expect(node.text).to eq("hellotail")
    end

    it "delegates marker-bearing content to the Ruby contract" do
      parsed = Leptris::XML::Document.parse("<r><a>x\u{FFFC}\u{FEFF}y</a></r>")
      node = hot_class.from(parsed, parsed.native_node)
      expect(node.text).to eq("ruby:x\u{FFFC}\u{FEFF}y")
    end

    it "delegates the literal &#xFFFC; spelling to the Ruby contract" do
      parsed = Leptris::XML::Document.parse("<r><a>x&amp;#xFFFC;y</a></r>")
      node = hot_class.from(parsed, parsed.native_node)
      expect(node.text).to eq("ruby:x&#xFFFC;y")
    end
  end

  describe "define_hot_children" do
    it "builds a prewrapped NodeSet, primes children, and memoizes per generation" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_root(ctx)
      set = wrapper.children
      expect(set).to be_a(Embedded808::NodeSet)
      expect(set.context).to equal(ctx)
      expect(set.parent_node).to equal(wrapper)
      expect(set.nodes.map(&:name)).to eq(%w[a b])
      expect(wrapper.children).to equal(set)

      a = set.nodes[0]
      expect(a.contract_primed?).to be(true)
      expect(a.contract_native).to equal(a)
      expect(a.contract_context).to equal(ctx)
      expect(a.contract_adapter).to eq(:adapter)
      expect(a.contract_parent).to equal(wrapper)
      expect(a.contract_stamp).to eq(0)

      b = set.nodes[1]
      expect(b.contract_parent).to equal(wrapper)
      nested = b.children
      expect(nested.nodes.map(&:name)).to eq(["c"])
      expect(nested.parent_node).to equal(b)
      expect(b.contract_children_gen).to eq(0)

      calls = Embedded808::Contract.doc_state_calls
      expect(wrapper.children).to equal(set)
      expect(Embedded808::Contract.doc_state_calls).to eq(calls)

      ctx.bump
      rebuilt = wrapper.children
      expect(rebuilt).not_to equal(set)
      expect(Embedded808::Contract.doc_state_calls).to be > calls
      expect(rebuilt.nodes.map(&:name)).to eq(%w[a b])
      expect(rebuilt.parent_node).to equal(wrapper)
    end

    it "re-resolves an inherited stamp when the serialize epoch advances" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_root(ctx)
      set = wrapper.children
      b = set.nodes[1]
      calls = Embedded808::Contract.doc_state_calls
      Leptris::XML::Native.bump_serialize_epoch
      nested = b.children
      expect(nested.nodes.map(&:name)).to eq(["c"])
      expect(Embedded808::Contract.doc_state_calls).to eq(calls + 1)
    end

    it "delegates to __children_ruby for entity stamps and unprimed nodes" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_root(ctx)
      fallback = Embedded808::NodeSet.new([], ctx)
      Embedded808::Contract.fallback_set = fallback
      Embedded808::Contract.stamp = 2 # entity-bearing bit
      expect(wrapper.children).to equal(fallback)

      Embedded808::Contract.stamp = 0
      fresh_doc = Leptris::XML::Document.parse("<r><x/></r>")
      fresh = Embedded808::ELEMENT.from(fresh_doc, fresh_doc.native_node)
      expect(fresh.contract_primed?).to be(false)
      expect(fresh.children).to equal(fallback)
    end
  end

  describe "define_node_set_each" do
    before do
      skip "binding lacks define_node_set_each" unless
        Leptris::XML::Native.respond_to?(:define_node_set_each)
    end

    it "serves the prewrapped adopted path in C and forwards other shapes" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_root(ctx)
      set = wrapper.children
      rows = set.nodes

      Embedded808::NodeSet.ruby_each_calls = 0
      seen = []
      returned = set.each { |row| seen << row }
      expect(returned).to equal(set)
      expect(seen).to eq(rows)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(0)

      enum = set.each
      expect(enum).to be_a(Enumerator)
      expect(enum.to_a).to eq(rows)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(0)

      expect(set.each { |_row| break :stopped }).to eq(:stopped)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(0)

      ctx.bump
      stale = []
      set.each { |row| stale << row }
      expect(stale).to eq(rows)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(1)

      plain = Embedded808::NodeSet.new(rows, ctx)
      Embedded808::NodeSet.ruby_each_calls = 0
      expect(plain.each.to_a).to eq(rows)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(1)
    end
  end

  describe "serialize epoch" do
    before do
      skip "binding lacks the serialize epoch" unless
        Leptris::XML::Native.respond_to?(:bump_serialize_epoch)
    end

    it "increments and returns the new epoch" do
      epoch = Leptris::XML::Native.serialize_epoch
      expect(Leptris::XML::Native.bump_serialize_epoch).to eq(epoch + 1)
      expect(Leptris::XML::Native.serialize_epoch).to eq(epoch + 1)
    end
  end
end
