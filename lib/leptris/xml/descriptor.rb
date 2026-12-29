# frozen_string_literal: true

require "ffi"

# Tree-shaped schema-descriptor materialization (libleptris 1.9.162,
# upstream #1039): compile a plan tree once, then materialize a whole
# subtree against it in ONE native pass — no per-element Ruby calls
# (#185's class of cost). Children the plan does not describe are
# skipped; matches within a row keep document order.
#
#     descriptor = Leptris::XML::Descriptor.build(
#       name: "catalog",
#       attributes: [{ name: "version", kind: :scalar }],
#       children: [
#         { name: "item", kind: :nested, plan: {
#             name: "item",
#             attributes: [{ name: "id", kind: :scalar }],
#             children: [
#               { name: "name", kind: :scalar },
#               { name: "price", kind: :scalar },
#             ] } },
#       ])
#     descriptor.walk(doc.root).to_ruby
#
# Plan rows: :scalar, :collection (repeated matches), :nested (recurse
# via +plan:+), :raw (serialized subtree), :content (mixed-content
# text runs), :callback (raw value + byte position + type_tag echo).
# Namespace binding per plan: +ns:+ is :none (default), :any, or
# { exact: "urn:..." }; +flags: [:mixed_content, :ordered, :cdata,
# :ns_lenient].
#
# == Typed scalars (#230's fused-consumer contract, mirroring the
# yeptris schema ABI)
#
# Attribute and child rows accept +type: :string (default),
# :integer, :float, or :boolean+. The tag travels through the plan
# ABI (host-defined, echoed verbatim) and PlanValue#to_ruby returns
# the cast value — Integer / Float / true / false — so per-value
# cast probes disappear from the consumer. Unparseable values fall
# back to the raw String (lenient, first-wins house style);
# #string_value always returns the raw String regardless of tag.
#
#     descriptor = Leptris::XML::Descriptor.build(
#       name: "catalog",
#       children: [
#         { name: "price", kind: :scalar, type: :float },
#         { name: "in_stock", kind: :scalar, type: :boolean },
#       ])
#     descriptor.materialize(xml_source).to_ruby  # typed, one call
class Leptris::XML::Descriptor
  TYPE_TAGS = {
    string: 0,
    integer: 1,
    float: 2,
    boolean: 3,
  }.freeze
  private_constant :TYPE_TAGS
  class Handle < ::FFI::AutoPointer
    def self.release(ptr)
      Leptris::XML::FFI.leptris_plan_free(ptr)
    end
  end

  class ResultHandle < ::FFI::AutoPointer
    def self.release(ptr)
      Leptris::XML::FFI.leptris_plan_result_free(ptr)
    end
  end

  KINDS = {
    scalar: Leptris::XML::FFI::PLAN_KIND_SCALAR,
    collection: Leptris::XML::FFI::PLAN_KIND_COLLECTION,
    nested: Leptris::XML::FFI::PLAN_KIND_NESTED,
    raw: Leptris::XML::FFI::PLAN_KIND_RAW,
    content: Leptris::XML::FFI::PLAN_KIND_CONTENT,
    callback: Leptris::XML::FFI::PLAN_KIND_CALLBACK,
    # libleptris 1.9.312 (#1552): the remainder bucket — binds
    # every element child no named sibling row bound. Emits one
    # COLLECTION (even when empty); named rows win regardless of
    # row order. child_plan_index >= 0 walks members through that
    # plan; -1 (the default) emits RAW serialized subtrees.
    wildcard: Leptris::XML::FFI::PLAN_KIND_WILDCARD,
  }.freeze
  private_constant :KINDS

  FLAGS = {
    mixed_content: Leptris::XML::FFI::PLAN_FLAG_MIXED_CONTENT,
    ordered: Leptris::XML::FFI::PLAN_FLAG_ORDERED,
    cdata: Leptris::XML::FFI::PLAN_FLAG_CDATA,
    ns_lenient: Leptris::XML::FFI::PLAN_FLAG_NS_LENIENT,
    # #1273: also emit unmatched sibling text runs / comments / PIs
    # as SCALAR values (position + node_kind populated) so ordered
    # hosts rebuild element_order without re-parsing the source.
    order_spine: Leptris::XML::FFI::PLAN_FLAG_EMIT_ORDER_SPINE,
  }.freeze
  private_constant :FLAGS

  attr_reader :root

  # +tree+ is the root plan (the hash shape documented on the
  # class). Returns the compiled, engine-owned descriptor; the
  # Ruby-side spec memory is transient (the engine deep-copies).
  def self.build(tree)
    abi = Leptris::XML::FFI.leptris_plan_abi_version
    # Row-layout skew gate (1.9.291, engine #1490 follow-up): the
    # engine reports its compiled row sizes; a mismatch means the
    # binding's FFI structs and the vendored engine disagree —
    # fail loudly instead of misparsing rows.
    {
      Leptris::XML::FFI.leptris_plan_spec_struct_size => Leptris::XML::FFI::PlanSpec,
      Leptris::XML::FFI.leptris_plan_element_row_size => Leptris::XML::FFI::ElementPlan,
      Leptris::XML::FFI.leptris_plan_child_row_size => Leptris::XML::FFI::ChildPlan,
      Leptris::XML::FFI.leptris_plan_attr_row_size => Leptris::XML::FFI::AttrPlan,
      Leptris::XML::FFI.leptris_plan_predicate_row_size =>
        Leptris::XML::FFI::AttrPredicate
    }.each do |engine_size, struct|
      next if engine_size == struct.size

      raise Leptris::XML::Error,
        "descriptor row-layout skew: engine #{engine_size}B vs " \
        "binding #{struct.size}B for #{struct.name} — the vendored " \
        "engine and the binding structs disagree"
    end
    if abi != Leptris::XML::FFI::PLAN_ABI_VERSION
      raise Leptris::XML::Error,
        "descriptor ABI v#{abi} != binding v#{Leptris::XML::FFI::PLAN_ABI_VERSION}"
    end
    plans = []
    root_index = flatten_plan(tree, plans, {})
    spec, plans_pointer, anchors = pack_plans(plans)
    spec[:abi_version] = abi
    spec[:plan_count] = plans.size
    spec[:plans] = plans_pointer
    status = ::FFI::MemoryPointer.new(:int)
    raw = Leptris::XML::FFI.leptris_plan_build(spec.pointer, status)
    if raw.null?
      raise Leptris::XML::Error,
        "plan build failed (status=#{status.read_int})"
    end
    new(Handle.new(raw), plans, root_index)
  end

  # Flattens the nested hash tree into the engine's flat plans
  # array (child rows reference plans by index). Returns the root
  # plan's index — always 0 for a single root.
  #
  # Identity-memoized (leptris#1743): lutaml-model's PlanCompiler
  # (0.8.107+) feeds recursive content models as a DAG — the SAME
  # plan Hash reachable from many parents. Without the memo each
  # shared subtree re-flattened once per path (2^depth visits: the
  # STS runaway — 28+ CPU-min, 14 GB RSS) and the duplicated index
  # graph even mis-walked. Memoize on the ARGUMENT's identity
  # (object_id, read before the dup) so each unique plan object is
  # flattened once and shared rows reference one index.
  def self.flatten_plan(tree, plans, memo = {})
    key = tree.object_id
    hit = memo[key]
    return hit if hit

    raise Leptris::XML::Error,
          "plan tree contains a cycle at #{tree[:name].inspect} — "           "the plan graph must be a DAG" if hit == false

    memo[key] = false # in-progress; a finished entry is an Integer index
    duped = tree.dup
    plans << duped
    tree_index = plans.size - 1
    memo[key] = tree_index
    duped[:children] = (duped[:children] || []).map do |row|
      # leptris#1966: :ordered_deferred rows carry child :plan trees
      # exactly like :nested rows (lutaml's emission_rows_for
      # materializes the deferred subtree) — skipping them here
      # left deferred subtrees WITHOUT descriptor slots, so the
      # slot numbering diverged from the emission graph at the
      # first deferred row and the ops' plan_index pointed at the
      # wrong plan (engine status=-5 on the theme/styles shapes).
      if row[:kind] == :nested || row[:kind] == :ordered_deferred
        row.merge(child_plan_index: flatten_plan(row.fetch(:plan), plans,
                                                 memo))
      else
        row
      end
    end
    tree_index
  end
  private_class_method :flatten_plan

  # Packs the flattened plans into FFI memory: one ElementPlan per
  # plan plus one AttrPlan/ChildPlan row per attribute/child. Every
  # C string and row array is anchored in Ruby until the build call
  # returns (the engine deep-copies).
  def self.pack_plans(plans)
    anchors = [nil]
    plan_memory = ::FFI::MemoryPointer.new(
      Leptris::XML::FFI::ElementPlan, plans.size)
    anchors[0] = plan_memory
    plans.each_with_index do |plan, i|
      ep = Leptris::XML::FFI::ElementPlan.new(plan_memory[i])
      ep[:element_name] = anchor_string(anchors, plan.fetch(:name))
      ns = plan[:ns]
      ns_form, ns_uri =
        case ns
        when nil, :none then [Leptris::XML::FFI::PLAN_NS_NONE, nil]
        when :any then [Leptris::XML::FFI::PLAN_NS_ANY, nil]
        when :unqualified
          # libleptris 1.9.317 (#1560): the UNWRITTEN spelling.
          [Leptris::XML::FFI::PLAN_NS_UNQUALIFIED, nil]
        when Hash
          [Leptris::XML::FFI::PLAN_NS_EXACT,
           anchor_string(anchors, ns.fetch(:exact))]
        else
          raise ArgumentError,
            "ns must be :none, :any, :unqualified, or {exact: uri}"
        end
      ep[:ns_form] = ns_form
      ep[:ns_uri] = ns_uri
      # libleptris 1.9.312 (#1551): the root plan's serialization
      # prefix (ns_form EXACT rows emit "prefix:local" and the
      # xmlns declaration lands once on the output root).
      # leptris#1941: the compiler's tree ns Hash carries the wire
      # prefix ({exact:, prefix:}) — the emission prefix rides the
      # same slot as an explicit plan[:ns_prefix].
      prefix_src = plan[:ns_prefix] ||
                   (plan[:ns].is_a?(Hash) ? plan[:ns][:prefix] : nil)
      ep[:ns_prefix] = anchor_string(anchors, prefix_src) if prefix_src
      attrs = plan[:attributes] || []
      attr_memory = attrs.empty? ? nil :
        ::FFI::MemoryPointer.new(Leptris::XML::FFI::AttrPlan, attrs.size)
      anchors << attr_memory
      attrs.each_with_index do |row, j|
        ap = Leptris::XML::FFI::AttrPlan.new(attr_memory[j])
        ap[:wire_name] = anchor_string(anchors, row.fetch(:name))
        ap[:kind] = kind_code(row[:kind] || :scalar)
        ap[:type_tag] = type_tag_code(row)
        # Attribute-level namespace form (libleptris 1.9.289, #1486):
        # ns rows match by (URI, local) — the wire prefix is irrelevant.
        # Mirrors the child-row packing.
        ap[:ns_form] =
          case row[:ns]
          when :any then Leptris::XML::FFI::PLAN_NS_ANY
          when Hash  then Leptris::XML::FFI::PLAN_NS_EXACT
          else         Leptris::XML::FFI::PLAN_NS_NONE
          end
        ap[:ns_uri] =
          row[:ns].is_a?(Hash) ?
            anchor_string(anchors, row[:ns].fetch(:exact)) : nil
        # libleptris 1.9.312 (#1551): serialization prefix — with
        # ns_form EXACT the attribute emits as "prefix:local".
        aprefix = row[:ns_prefix] ||
                  (row[:ns].is_a?(Hash) ? row[:ns][:prefix] : nil)
        ap[:ns_prefix] = anchor_string(anchors, aprefix) if aprefix
        pack_predicates(ap, row, anchors)
      end
      ep[:attribute_count] = attrs.size
      ep[:attribute_plans] = attr_memory
      children = plan[:children] || []
      child_memory = children.empty? ? nil :
        ::FFI::MemoryPointer.new(Leptris::XML::FFI::ChildPlan, children.size)
      anchors << child_memory
      children.each_with_index do |row, j|
        cp = Leptris::XML::FFI::ChildPlan.new(child_memory[j])
        cp[:wire_name] = anchor_string(anchors, row.fetch(:name))
        cp[:kind] = kind_code(row[:kind] || :scalar)
        cp[:type_tag] = type_tag_code(row)
        cp[:child_plan_index] = row[:child_plan_index] || -1
        # Rule-level ns form (libleptris 1.9.178, #1115): siblings
        # under one parent can require different URIs when set;
        # defaults to NONE for backward compatibility. WILDCARD
        # rows (#1552) read an explicit :ns through pad0 (an
        # explicit :none filters no-namespace remainder alone;
        # unset stays the catch-all ANY default). :unqualified
        # (libleptris 1.9.317, #1560) matches the unwritten
        # spelling on element rows — element-row only (attributes
        # have no unprefixed namespace by XML rules).
        cp[:ns_form] =
          case row[:ns]
          when :any then Leptris::XML::FFI::PLAN_NS_ANY
          when :unqualified then Leptris::XML::FFI::PLAN_NS_UNQUALIFIED
          when Hash  then Leptris::XML::FFI::PLAN_NS_EXACT
          else         Leptris::XML::FFI::PLAN_NS_NONE
          end
        cp[:pad0] = 1 if row[:kind] == :wildcard && row.key?(:ns)
        cp[:ns_uri] =
          row[:ns].is_a?(Hash) ?
            anchor_string(anchors, row[:ns].fetch(:exact)) : nil
        # libleptris 1.9.312 (#1551): serialization prefix — with
        # ns_form EXACT the element emits as "prefix:local" and
        # its declaration lands once on the output root.
        cprefix = row[:ns_prefix] ||
                  (row[:ns].is_a?(Hash) ? row[:ns][:prefix] : nil)
        cp[:ns_prefix] = anchor_string(anchors, cprefix) if cprefix
        pack_predicates(cp, row, anchors)
      end
      ep[:child_count] = children.size
      ep[:child_plans] = child_memory
      ep[:flags] = (plan[:flags] || []).map { |f| FLAGS.fetch(f) }.sum
    end
    [Leptris::XML::FFI::PlanSpec.new, plan_memory, anchors]
  end
  private_class_method :pack_plans

  # Anchors the NUL-terminated copy in +anchors+ — the engine
  # deep-copies at build, but the source bytes must live until the
  # leptris_plan_build call returns.
  def self.anchor_string(anchors, ruby_string)
    ptr = ::FFI::MemoryPointer.from_string(ruby_string.to_s)
    anchors << ptr
    ptr
  end
  private_class_method :anchor_string

  def self.kind_code(kind)
    KINDS.fetch(kind) do
      raise ArgumentError,
        "kind must be one of #{KINDS.keys.inspect}, got #{kind.inspect}"
    end
  end
  private_class_method :kind_code

  # +type: :string/:integer/:float/:boolean+ (or a raw numeric
  # type_tag passthrough for hosts with their own vocabulary).
  # Public: PlanValue's attribute casts share the vocabulary.
  def self.type_tag_code(row)
    if row.key?(:type)
      TYPE_TAGS.fetch(row[:type]) do
        raise ArgumentError,
          "type must be one of #{TYPE_TAGS.keys.inspect}, got #{row[:type].inspect}"
      end
    else
      row[:type_tag] || 0
    end
  end

  # #1272 attribute-predicate rows: +when:+ accepts
  # {attr => value} (AND across pairs) or [[attr, value], ...].
  # Same-wire-name rows with different predicates partition the
  # match space exclusively (first matching row wins per
  # occurrence). Nil expected values are rejected — the engine's
  # predicate is string-equal only.
  def self.pack_predicates(plan_struct, row, anchors)
    preds = row[:when] or return
    pairs = case preds
            when Hash then preds.to_a
            when Array then preds
            else raise ArgumentError,
              "when must be a Hash or an Array of [attr, value] pairs"
            end
    pairs.each do |(name, value)|
      raise ArgumentError, "when: expected values must be non-nil" if value.nil?
    end
    memory = ::FFI::MemoryPointer.new(
      Leptris::XML::FFI::AttrPredicate, pairs.size)
    anchors << memory
    pairs.each_with_index do |(name, value), k|
      pr = Leptris::XML::FFI::AttrPredicate.new(memory[k])
      pr[:wire_name] = anchor_string(anchors, name.to_s)
      pr[:expected_value] = anchor_string(anchors, value.to_s)
    end
    plan_struct[:predicate_count] = pairs.size
    plan_struct[:predicates] = pairs.empty? ? nil : memory
  end

  def initialize(handle, plans, root_index)
    @handle = handle
    @plans = plans
    @root_index = root_index
  end

  # Materializes the subtree rooted at +element_or_document+ (the
  # root plan applies to the context node itself) in one native
  # pass. Returns the lazy PlanValue tree — a standalone result
  # that outlives the document.
  def walk(element_or_document)
    context = Leptris::XML::EvaluationContext.of(element_or_document)
    status = ::FFI::MemoryPointer.new(:int)
    raw = Leptris::XML::FFI.leptris_plan_walk(
      context.document.c_ptr, context.context_node_ptr, @handle, status)
    if raw.null?
      raise Leptris::XML::Error,
        "plan walk failed (status=#{status.read_int})"
    end
    Leptris::XML::PlanValue.new(ResultHandle.new(raw),
                                owner: true, plans: @plans, plan: @plans[0])
  end

  # Serialize-side construction (leptris_plan_result_build): a
  # result tree from +ops+ — hashes of {kind: :element / :scalar /
  # :attr / :end, plan_index:, row_index:, name:, value:} — that
  # #serialize renders through this plan. Encoding: an :element op
  # opens a structural element (row_index UINT32_MAX = the root);
  # a :scalar op carries its PRODUCING row and nests inside that
  # row's element implicitly; :attr attaches by name; :end closes.
  # Returns a root-owned PlanValue.
  ROW_OP_KINDS = {
    scalar: Leptris::XML::FFI::PLAN_OP_SCALAR,
    element: Leptris::XML::FFI::PLAN_OP_ELEMENT,
    attr: Leptris::XML::FFI::PLAN_OP_ATTR,
    end: Leptris::XML::FFI::PLAN_OP_END,
    # leptris#1941: value carries a host-serialized fragment; the
    # engine stores it as a VALUE_RAW and emits it verbatim.
    raw: Leptris::XML::FFI::PLAN_OP_RAW,
  }.freeze
  private_constant :ROW_OP_KINDS

  def build_result(ops)
    # libleptris 1.9.387 (leptris#1854): the packed-blob lane crosses
    # once with no per-op host struct/pointer/string allocations. Keep
    # the struct lane as the fallback for older engines (soft attach)
    # and the rare shapes the blob cannot encode (an empty attr name).
    if Leptris::XML::FFI.respond_to?(:leptris_plan_result_build_packed)
      result = build_result_packed(ops)
      return result if result
    end
    build_result_struct(ops)
  end

  # Build the packed op blob (five native uint32 per op followed by
  # name+NUL and value bytes) into one MemoryPointer and cross once.
  # Returns nil when the op stream cannot be packed (empty attr name)
  # so build_result falls back to the struct lane.
  def build_result_packed(ops)
    kinds = Array.new(ops.size)
    total = 0
    ops.each_with_index do |op, i|
      kind = ROW_OP_KINDS.fetch(op.fetch(:kind)) do
        raise ArgumentError,
          "op kind must be one of #{ROW_OP_KINDS.keys.inspect}"
      end
      kinds[i] = kind
      total += 20
      name = op[:name]
      unless name.nil?
        name = name.to_s unless name.is_a?(::String)
        nl = name.bytesize
        return nil if nl.zero? || nl > 0xFFFF_FFFF

        total += nl + 1
      end
      value = op[:value]
      unless value.nil?
        value = value.to_s unless value.is_a?(::String)
        vl = value.bytesize
        return nil if vl > 0xFFFF_FFFF

        total += vl
      end
    end
    memory = ::FFI::MemoryPointer.new(:char, total)
    offset = 0
    ops.each_with_index do |op, i|
      name = op[:name]
      name = name.to_s unless name.nil? || name.is_a?(::String)
      value = op[:value]
      value = value.to_s unless value.nil? || value.is_a?(::String)
      nl = name ? name.bytesize : 0
      vl = value ? value.bytesize : 0
      memory.put_uint32(offset, kinds[i])
      memory.put_uint32(offset + 4, op.fetch(:plan_index, 0))
      memory.put_uint32(offset + 8, op.fetch(:row_index, 0xFFFF_FFFF))
      memory.put_uint32(offset + 12, nl)
      memory.put_uint32(offset + 16, vl)
      offset += 20
      if nl > 0
        memory.put_bytes(offset, name, 0, nl)
        offset += nl
        memory.put_uint8(offset, 0)
        offset += 1
      end
      if vl > 0
        memory.put_bytes(offset, value, 0, vl)
        offset += vl
      end
    end
    status = ::FFI::MemoryPointer.new(:int)
    raw = Leptris::XML::FFI.leptris_plan_result_build_packed(
      @handle, memory, total, status)
    if raw.null?
      code = status.read_int
      memory.free
      raise_build_result_error(ops, code)
    end
    memory.free
    Leptris::XML::PlanValue.new(ResultHandle.new(raw),
                                owner: true, plans: @plans, plan: @plans[0])
  end

  def build_result_struct(ops)
    memory = ::FFI::MemoryPointer.new(Leptris::XML::FFI::PlanRowOp, ops.size)
    anchors = [memory]
    ops.each_with_index do |op, i|
      row = Leptris::XML::FFI::PlanRowOp.new(memory[i])
      kind = ROW_OP_KINDS.fetch(op.fetch(:kind)) do
        raise ArgumentError,
          "op kind must be one of #{ROW_OP_KINDS.keys.inspect}"
      end
      value = op[:value]
      row[:kind] = kind
      row[:plan_index] = op.fetch(:plan_index, 0)
      row[:row_index] = op.fetch(:row_index, 0xFFFF_FFFF)
      row[:name] =
        if (n = op[:name])
          anchors << (ptr = ::FFI::MemoryPointer.from_string(n.to_s))
          ptr
        end
      if value.nil?
        row[:value] = nil
        row[:value_len] = 0
      else
        s = value.to_s
        anchors << (ptr = ::FFI::MemoryPointer.from_string(s))
        row[:value] = ptr
        row[:value_len] = s.bytesize
      end
    end
    status = ::FFI::MemoryPointer.new(:int)
    raw = Leptris::XML::FFI.leptris_plan_result_build(
      @handle, memory, ops.size, status)
    raise_build_result_error(ops, status.read_int) if raw.null?

    Leptris::XML::PlanValue.new(ResultHandle.new(raw),
                                owner: true, plans: @plans, plan: @plans[0])
  end

  # leptris#1966 ask 2: the bare "status=-5" sent three consumers
  # hunting an ABI bug that did not exist. Carry the op-stream shape —
  # op count, plan count, and the ops at the highest plan_index — so
  # an out-of-range reference is visible at a glance.
  def raise_build_result_error(ops, status)
    max_pi = ops.filter_map { |o| o[:plan_index] }.max
    at_max = ops.each_index
                .select { |i| ops[i][:plan_index] == max_pi }
                .first(3)
    raise Leptris::XML::Error,
      "plan result build failed (status=#{status}; " \
      "ops=#{ops.size} plans=#{@plans.size} " \
      "max_plan_index=#{max_pi.inspect} " \
      "ops_at_max=#{at_max.map { |i| [i, ops[i][:kind], ops[i][:row_index]] }.inspect})"
  end
  private :build_result_packed, :build_result_struct,
          :raise_build_result_error

  # libleptris 1.9.312 (#1551): serialize a walk result back to
  # XML guided by this plan — the plan supplies element wrappers
  # (row wire_name + ns_prefix), the result the content; children
  # emit in document order. Rows with ns_form EXACT + ns_prefix
  # emit prefixed names and every distinct (prefix, uri) pair is
  # declared exactly once, on the output root, first-encounter
  # order. Text and attribute values are escaped; RAW members are
  # verbatim.
  def serialize(plan_value, indent: 0, indent_unit: nil)
    result_ptr = plan_value.result_ptr
    status = ::FFI::MemoryPointer.new(:int)
    raw =
      if indent.to_i > 0
        # libleptris 1.9.341 (leptris-ruby#425): the ext face owns
        # the formatting; the optionless call keeps the compact
        # historical shape.
        opts = Leptris::XML::FFI::PlanSerializeOptions.new
        opts[:indent] = indent.to_i
        unit_anchor = nil
        if indent_unit
          unit_anchor = ::FFI::MemoryPointer.from_string(indent_unit.to_s)
          opts[:indent_unit] = unit_anchor
        end
        Leptris::XML::FFI.leptris_plan_serialize_ext(
          @handle, result_ptr, opts,
          Leptris::XML::FFI::PlanSerializeOptions.size, status)
      else
        Leptris::XML::FFI.leptris_plan_serialize(
          @handle, result_ptr, status)
      end
    if raw.null?
      raise Leptris::XML::Error,
        "plan serialize failed (status=#{status.read_int})"
    end
    Leptris::XML::FFI.read_owned_string(raw)
  end

  # libleptris 1.9.341 (leptris-ruby#426): install a built result
  # as a native document tree — build_result -> this -> the
  # document writer, with no string round trip. Attributes carry
  # verbatim (wire spellings); root namespace declarations ride as
  # xmlns attributes. Only an ELEMENT root is accepted. The
  # returned document owns its pool (GC/freed like any parsed
  # document).
  def to_document(plan_value)
    result_ptr = plan_value.result_ptr
    status = ::FFI::MemoryPointer.new(:int)
    raw = Leptris::XML::FFI.leptris_document_from_plan_result(
      @handle, result_ptr, status)
    if raw.null?
      raise Leptris::XML::Error,
        "document from plan result failed (status=#{status.read_int})"
    end
    Leptris::XML::Document.wrap(raw)
  end

  # The fused loop (#1269b): source bytes → typed rows in ONE C
  # call — leptris_plan_materialize runs parse, walk, and free
  # natively; the returned PlanValue tree is standalone and the
  # Document never exists. Byte-parity with #walk on the source's
  # root element.
  def materialize(source)
    s = source.to_s
    status = ::FFI::MemoryPointer.new(:int)
    raw = Leptris::XML::FFI.leptris_plan_materialize(
      s, s.bytesize, @handle, status)
    if raw.null?
      code = status.read_int
      klass = code == Leptris::XML::FFI::LEPTRIS_ERROR_PARSE ?
        Leptris::XML::ParseError : Leptris::XML::Error
      raise klass, "plan materialize failed (status=#{code})"
    end
    Leptris::XML::PlanValue.new(ResultHandle.new(raw),
                                owner: true, plans: @plans, plan: @plans[0])
  end
end
