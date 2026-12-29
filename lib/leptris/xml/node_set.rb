# frozen_string_literal: true

require "ffi"

class Leptris::XML::NodeSet
  include Enumerable
  include Leptris::XML::Searchable

  attr_reader :document

  # One shared releaser for every lazy NodeSet: AutoPointer only needs a
  # callable, and minting the Method per result cost a measured ~120 ns
  # plus one object on every xpath call (leptris/leptris#2497). A Method
  # object is not Ractor-shareable — a worker Ractor reading the
  # constant raised Ractor::IsolationError (leptris-ruby#809) — while a
  # module whose singleton #call frees the result is shareable and is
  # still one process-wide object with no per-result mint.
  module ResultReleaser
    def self.call(ptr)
      Leptris::XML::FFI.leptris_xpath_result_free(ptr)
    end
  end
  private_constant :ResultReleaser

  RESULT_RELEASER = ResultReleaser

  # Two construction modes:
  # - eager: pass an Array of Nodes (e.g. Element#children builds one)
  # - lazy:  pass an FFI::Pointer to a LeptrisXPathResult that this NodeSet
  #          will keep alive and free on GC. Each [i] / each call goes
  #          through leptris_xpath_result_get instead of pre-materializing.
  def initialize(document, source = nil)
    @document = document
    case source
    when ::FFI::Pointer
      if source.null?
        @result_ptr = nil
        @array = []
      elsif defined?(Leptris::XML::NATIVE_FAST)
        # Native ownership (leptris/leptris#2497): one TypedData handle
        # owns the result and frees it in C's dfree. The raw pointer
        # stays @result_ptr for the FFI reads. Replaces the AutoPointer,
        # whose per-result mint (pointer + Releaser + finalizer
        # bookkeeping, 5 objects, ~690 ns) was the largest single share
        # of the small-document per-query fixed cost.
        @result_handle = Leptris::XML::Native.result_handle_wrap(source.address)
        @result_ptr = source
        @array = nil
      else
        # Wrap in AutoPointer for automatic GC-time cleanup. NodeSet has no
        # explicit #free method (Nokogiri doesn't either), so the AutoPointer
        # double-free risk that Document#free hit doesn't apply here.
        @result_ptr = ::FFI::AutoPointer.new(source, RESULT_RELEASER)
        @array = nil
      end
    when nil
      @result_ptr = nil
      @array = []
    else
      @result_ptr = nil
      @array = source.to_a
    end
  end

  def self.from_result(document, result_ptr)
    new(document, result_ptr)
  end

  def length
    return @array.length if @array
    @result_ptr ? Leptris::XML::FFI.leptris_xpath_result_count(@result_ptr) : 0
  end
  alias_method :size, :length

  def empty?
    length == 0
  end

  # The materialized array (after to_a) is authoritative: every
  # reader consults it first so a materialized set stops paying the
  # batch fetch on each iteration or index.
  def [](idx)
    return @array[idx] if @array
    # Negative indexes are Ruby-Array semantics (Nokogiri's NodeSet
    # is slice-like); materialize rather than answer nil
    # inconsistently with an eager set.
    return to_a[idx] if idx.negative?
    if @result_ptr
      ptr = Leptris::XML::FFI.leptris_xpath_result_get_node(@result_ptr, idx)
      return nil if ptr.null?
      Leptris::XML::Node.wrap(
        ptr, @document,
        result_value: text_item_value(
          Leptris::XML::FFI.leptris_xpath_result_node_kind(@result_ptr, idx), idx))
    end
  end

  # Sequence/map/array items ride synthetic text nodes whose value
  # only the live result handle can serve — capture it now.
  def native_fast?
    defined?(Leptris::XML::NATIVE_FAST)
  end
  private :native_fast?

  def text_item_value(kind, index)
    case kind
    when Leptris::XML::FFI::XPATH_NODE_TEXT
      Leptris::XML::FFI.leptris_xpath_result_node_value(@result_ptr, index)
    when Leptris::XML::FFI::XPATH_NODE_ATTRIBUTE
      # ruby#153: capture both faces — only the live result handle
      # can serve an attribute node's name and value. moxml#679: the
      # owner element rides along so prefix resolution has an anchor.
      {
        name: Leptris::XML::FFI.leptris_xpath_result_node_name(@result_ptr, index),
        value: Leptris::XML::FFI.leptris_xpath_result_node_value(@result_ptr, index),
        owner: Leptris::XML::FFI.leptris_xpath_result_node_owner(@result_ptr, index)
      }
    end
  end
  private :text_item_value

  # Per-index materialization for native results the C bulk face
  # defers (synthetic sequence/attribute kinds, compacted NULL
  # slots). Reads every entry from the live result handle; the
  # value capture for synthetic kinds happens while it is alive.
  def materialize_per_index(n)
    nodes = []
    (0...n).each do |i|
      ptr = Leptris::XML::FFI.leptris_xpath_result_get_node(@result_ptr, i)
      next if ptr.null?
      nodes << Leptris::XML::Node.wrap(
        ptr, @document,
        result_value: text_item_value(
          Leptris::XML::FFI.leptris_xpath_result_node_kind(@result_ptr, i), i))
    end
    nodes
  end
  private :materialize_per_index

  # Iteration materializes: the first pass batch-fetches into @array
  # (yielding as it wraps), and every subsequent reader — each, [],
  # length — serves from the array. Repeated iteration without an
  # explicit to_a pays the batch exactly once.
  def each
    return enum_for(:each) unless block_given?
    unless @array
      return self unless @result_ptr
      n = length
      if n > 0 && native_fast?
        # TODO.perf/03: one C pass materializes the whole result —
        # class dispatch, synthetic text/attr value capture, and
        # element identity-cache check/store in the ext. Deferred
        # synthetic kinds and compacted NULL slots answer nil from
        # the C face (#808) and take the per-index path below.
        # leptris-ruby#808: the all-materialized common case adopts
        # the C-built array directly — the per-row Ruby rebuild loop
        # (equal? sentinel probe + push per row, a second array) is
        # gone.
        fast = Leptris::XML::Native.bulk_xpath(
          @document, @result_ptr.to_i)
        @array = if fast
                   fast
                 else
                   materialize_per_index(n)
                 end
      elsif n > 0
        # Batch-fetch all node pointers through the FFI seam
        # (leptris_xpath_result_get_nodes_ex copies every node kind,
        # not just elements); the batch accessor under-copies
        # mixed-kind results (upstream leptris#477), so per-index
        # fetch covers the remainder.
        pointers, kinds, raw = Leptris::XML::FFI.fetch_result_nodes(@result_ptr, n)
        nodes = []
        pointers.each_with_index do |ptr, i|
          next if ptr.null?
          nodes << Leptris::XML::Node.wrap(
            ptr, @document, node_type: kinds[i],
            result_value: text_item_value(raw[i], i))
        end
        (pointers.length...n).each do |i|
          ptr = Leptris::XML::FFI.leptris_xpath_result_get_node(@result_ptr, i)
          next if ptr.null?
          nodes << Leptris::XML::Node.wrap(
            ptr, @document,
            result_value: text_item_value(
              Leptris::XML::FFI.leptris_xpath_result_node_kind(@result_ptr, i), i))
        end
        @array = nodes
      else
        @array = []
      end
    end
    @array.each { |n| yield n }
    self
  end

  def to_a
    return @array if @array
    return [] if @result_ptr.nil?
    each { |n| }  # materializes @array as a side effect
    @array
  end
  alias_method :to_ary, :to_a

  def first(n = nil)
    return self[0] if n.nil?
    n.times.map { |i| self[i] }.take_while { |x| !x.nil? }
  end

  def last
    if @result_ptr
      self[length - 1]
    else
      @array.last
    end
  end

  def inner_text
    map(&:content).join
  end
  alias_method :text, :inner_text

  # Nokogiri parity (leptris-ruby#455): unlink every member from its
  # tree. Members are materialized first — unlinking mutates the
  # sibling chain the lazy result would otherwise be walked against.
  def remove
    to_a.each(&:unlink)
    self
  end
  alias_method :unlink, :remove

  # Nokogiri parity (leptris-ruby#456): serialize every member in
  # order and concatenate. Elements and attributes ride #to_xml;
  # text/comment/PI answer #to_s with the same bytes.
  def to_xml
    map do |node|
      if node.is_a?(Leptris::XML::Element) || node.is_a?(Leptris::XML::Attr)
        node.to_xml
      else
        node.to_s
      end
    end.join
  end

  # Union semantics: ONE engine call evaluates the expression
  # against every element member and merges the results into a
  # de-duplicated, document-ordered nodeset (libleptris 1.9.7,
  # upstream #589 — the per-member Ruby loop this replaces could
  # neither dedup nor order).
  def xpath(*paths)
    handler, _ns, _vars = parse_search_args(paths)
    raise ArgumentError, "custom XPath handlers not supported" if handler
    expr = paths.join(" | ")
    contexts = to_a.select { |node| node.is_a?(Leptris::XML::Element) }
    return Leptris::XML::NodeSet.new(@document, []) if contexts.empty?
    buffer = Leptris::XML::FFI.scratch_pointers(contexts.size)
    buffer.write_array_of_pointer(contexts.map(&:c_ptr))
    result_ptr = Leptris::XML::FFI.leptris_xpath_eval_nodeset(
      @document.c_ptr, buffer, contexts.size, expr)
    return Leptris::XML::NodeSet.new(@document, []) if result_ptr.null?
    Leptris::XML::NodeSet.from_result(@document, result_ptr)
  end

  def inspect
    to_a.inspect
  end
end
