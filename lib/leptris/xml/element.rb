# frozen_string_literal: true

class Leptris::XML::Element < Leptris::XML::Node
  # TODO.perf/01: with the native bundle loaded, hot reads go
  # through the ext (one C-API dispatch + rb_str_new_cstr — no FFI
  # marshaling; ~3x per read). defined? is near-free when absent.
  # Scope-owned (iterparse-yield) elements stay on the FFI path:
  # their pool addresses recycle across yields and their lifetime
  # rules ride the IterationScope seam — the ext fast path is for
  # document-owned trees.
  def native_fast?
    @native_fast
  end

  def name
    return @name if @name
    ensure_alive!
    local = if @addr_reads_fast
              Leptris::XML::Native.fast_name(@c_address)
            else
              Leptris::XML::FFI.leptris_element_name(c_ptr)
            end
    # ruby#474: an UNDECLARED prefix (the recover path — the element
    # is in no namespace but carries a lexical prefix) keeps the
    # lexical QName, matching nokogiri, so a fragment spliced into a
    # host document that declares the prefix lands in its namespace.
    # DECLARED prefixes keep the local-only spelling — the #161
    # split (qualified_name carries the lexical form).
    pfx = prefix
    @name = if pfx && !pfx.empty? && namespace.nil?
              "#{pfx}:#{local}"
            else
              local
            end
  end
  alias_method :node_name, :name

  def name=(new_name)
    if @native_fast
      Leptris::XML::Native.set_binding_name(
        @document, @c_address, new_name)
      return @name = new_name
    end
    ensure_writable!
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_set_name(c_ptr, new_name))
    @name = new_name
  end
  alias_method :node_name=, :name=

  def content
    return @content if memo_hit?(@content_version)
    ensure_alive!
    result = if @addr_reads_fast
               Leptris::XML::Native.fast_element_text(@c_address)
             else
               Leptris::XML::FFI.leptris_element_text(c_ptr)
             end
    if @document
      @content = result
      @content_version = @document.version
    end
    result
  end

  def content=(new_content)
    if @native_fast
      Leptris::XML::Native.set_binding_text(
        @document, @c_address, new_content.to_s)
      @content = new_content.to_s
      @content_version = @document.version if @document
      return new_content
    end
    ensure_writable!
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_set_text(c_ptr, new_content.to_s))
    @content = new_content.to_s
    @content_version = @document.version if @document
    new_content
  end

  def [](key)
    # BARE names serve from the versioned attributes hash (written
    # name == the only legal key for a no-namespace attribute);
    # materializes on demand, invalidates through the mutation gate
    # (ADR 0003's 1.9.14 extension); a hash read cannot
    # use-after-free. QUALIFIED names (with a colon) go to the
    # engine: they resolve through in-scope declarations, where the
    # written prefix never matters — the hash cannot answer them.
    #
    # Cold single-attribute reads (ruby#150): the previous path
    # materialised EVERY attribute into two hashes on the first
    # bare read (~17 allocs on a 2-attr element). Now a cold miss
    # pays ONE FFI call and fills only that name; subsequent
    # same-name reads hit the hash; a later attributes/keys call
    # rebuilds the full face. Full-memo (@attributes set) still
    # answers misses as nil without another FFI.
    name = key.to_s
    if @document && !name.include?(":")
      values = @attr_values
      if values && @attributes_version == @document.version
        v = values[name]
        # Present, or a FULL-memo miss (absent). A partial-memo nil
        # is ambiguous (un-queried vs absent) — one idempotent
        # engine call resolves it, then the name is cached.
        return v if !v.nil? || @attributes
        ensure_alive!
        v = if @addr_reads_fast
                 Leptris::XML::Native.fast_attribute(@c_address, name)
               else
                 Leptris::XML::FFI.leptris_element_attribute(c_ptr, name)
               end
        values[name] = v
        return v
      end
      # Completely cold: one read, start a partial values hash.
      # Drop any full-face memos from a prior version — otherwise a
      # post-mutation cold [] would stamp the new version onto a
      # stale @attributes hash and attributes would serve it.
      # ruby#526: only @attributes shares @attributes_version with
      # @attr_values (both restamped below), so only it needs the
      # drop; @attribute_nodes/@keys/@values carry their OWN stamps.
      # Niling those WITHOUT restamping left a nil memo whose stamp
      # still matched the (unadvanced) document version — the next
      # attribute_nodes/keys/values call memo-hit the nil and served
      # it (consumers reading `attribute_nodes || []` saw []).
      # Dropping a face means dropping both halves.
      ensure_alive!
      v = if @addr_reads_fast
            Leptris::XML::Native.fast_attribute(@c_address, name)
          else
            Leptris::XML::FFI.leptris_element_attribute(c_ptr, name)
          end
      @attr_values = { name => v }
      @attributes = nil
      @attribute_nodes = nil
      @attribute_nodes_version = nil
      @keys = nil
      @keys_version = nil
      @values = nil
      @values_version = nil
      @attributes_version = @document.version
      return v
    end
    ensure_alive!
    v = Leptris::XML::FFI.leptris_element_attribute(c_ptr, name)
    # Namespace-aware misses (an undeclared prefix never resolves
    # through in-scope declarations) fall back to the WRITTEN name
    # — the same flat face #attributes exposes, so a value written
    # as el["n:x"] reads back through el["n:x"] (#161).
    return v unless v.nil?
    attributes[name]&.value
  end
  alias_method :attr, :[]
  alias_method :get_attribute, :[]

  def []=(key, value)
    # C-bound write (TODO.perf/11): gates + version bump + engine
    # set in one dispatch; the bump drops the version-stamped
    # attribute memos on both surfaces.
    if native_fast_children?
      Leptris::XML::Native.set_binding_attribute(
        @document, @c_address, key.to_s, value.to_s)
      seed_attribute_memo(key.to_s, value.to_s)
      return value
    end
    ensure_writable!
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_set_attribute(c_ptr, key.to_s, value.to_s))
    seed_attribute_memo(key.to_s, value.to_s)
    value
  end
  alias_method :set_attribute, :[]=

  # TODO.perf/26: the write knows the new value — seed the
  # version-stamped memo so a read-back skips re-derivation. A
  # valid-and-just-invalidated partial memo extends in place; a
  # full face (or anything older) restarts partial, mirroring the
  # cold-[] rules.
  def seed_attribute_memo(name, written)
    return unless @document
    values = @attr_values
    if values && !@attributes &&
       @attributes_version == @document.version - 1
      values[name] = written
    else
      @attr_values = { name => written }
      @attributes = nil
      @attribute_nodes = nil
      @keys = nil
      @values = nil
    end
    @attributes_version = @document.version
  end
  private :seed_attribute_memo

  def key?(name)
    ensure_alive!
    # Versioned attribute memo first (TODO.perf/21): a hit proves
    # presence without the engine round-trip; the memo cannot
    # prove absence for a partial fill, so misses fall through.
    # ruby#526 sibling: a PARTIAL fill's key proves only "queried"
    # — the cold [] caches queried-absent names as nil, so a nil
    # entry without the full face is ambiguous exactly as in #[]'
    # version-matched read and must fall through to the engine.
    n = name.to_s
    values = @attr_values
    if @document && values && @attributes_version == @document.version &&
       values.key?(n) && (!values[n].nil? || @attributes)
      return true
    end
    return true if Leptris::XML::FFI.leptris_element_has_attribute(
      c_ptr, n) != 0
    # Same written-name fallback as #[] — the engine lookup is
    # namespace-aware and misses undeclared prefixes (#161).
    attributes.key?(n)
  end
  alias_method :has_attribute?, :key?

  # Expanded-name attribute access (libleptris 1.8.0): URI + local
  # name with XML Namespaces 1.0 semantics — the written prefix
  # never matters, only what it resolves to through this element's
  # in-scope declarations. uri nil/"" matches no-namespace
  # attributes only; xmlns declarations are invisible.
  def attribute_ns(uri, local)
    ensure_alive!
    Leptris::XML::FFI.leptris_element_attribute_ns(
      c_ptr, uri&.to_s, local.to_s)
  end

  def has_attribute_ns?(uri, local)
    ensure_alive!
    Leptris::XML::FFI.leptris_element_has_attribute_ns(
      c_ptr, uri&.to_s, local.to_s) != 0
  end

  def remove_attribute(name)
    ensure_writable!
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_remove_attribute(c_ptr, name.to_s))
    self
  end
  alias_method :delete, :remove_attribute

  # Iterates the element's attributes via the v1.1.0 linked-list face
  # (one FFI call per attribute; the name_at/value_at indexing API
  # re-walks the list per index, making it O(n^2) per element).
  # The C attribute handle rides along so Attr can serve the
  # per-attribute namespace accessors (libleptris 1.8.0).
  def each_attribute
    return enum_for(:each_attribute) unless block_given?
    ensure_alive!
    attr = Leptris::XML::FFI.leptris_element_first_attribute(c_ptr)
    until attr.nil? || attr.null?
      name = Leptris::XML::FFI.leptris_attribute_get_name(attr)
      value = Leptris::XML::FFI.leptris_attribute_get_value(c_ptr, attr)
      yield Leptris::XML::Attr.new(name, value, self, c_handle: attr)
      attr = Leptris::XML::FFI.leptris_attribute_next(attr)
    end
    self
  end

  def keys
    return @keys if memo_hit?(@keys_version)
    result = each_attribute.to_a.map(&:name)
    if @document
      @keys = result
      @keys_version = @document.version
    end
    result
  end

  def values
    return @values if memo_hit?(@values_version)
    result = each_attribute.to_a.map(&:value)
    if @document
      @values = result
      @values_version = @document.version
    end
    result
  end

  def attributes
    # Require the full Attr-hash face — a cold [] may have set the
    # version with only a partial @attr_values (ruby#150).
    return @attributes if @attributes && memo_hit?(@attributes_version)
    # TODO.perf/28: the bulk faces touch no document state —
    # scope-eligible via @addr_reads_fast.
    if @addr_reads_fast
      # TODO.perf/10: both memo faces in one C walk.
      result, values = Leptris::XML::Native.bulk_attr_faces(
        @c_address, self)
      if @document
        @attributes = result
        @attr_values = values
        @attributes_version = @document.version
      end
      return result
    end
    result = {}
    values = {}
    each_attribute do |attr|
      result[attr.name] = attr
      values[attr.name] = attr.value
    end
    if @document
      @attributes = result
      @attr_values = values
      @attributes_version = @document.version
    end
    result
  end

  # ALL bound attributes as { name => value } in ONE FFI crossing
  # (libleptris 1.9.353, leptris#1689) — the element sibling of
  # PlanValue#attributes_snapshot: two-phase capacity/retry, names
  # + values lanes; the ns lanes stay NULL and prefixed attributes
  # ride the names lane spelled as the element spells them. UTF-8
  # encoded like the per-name reader.
  def attributes_snapshot
    ensure_alive!
    ptr = c_ptr
    n = Leptris::XML::FFI.leptris_element_attribute_count(ptr)
    return {}.freeze if n.zero?

    need = Leptris::XML::FFI.leptris_element_attributes_snapshot(
      ptr, nil, 0, nil, nil, 0, nil, nil, 0, nil, nil, 0, nil
    )
    return {}.freeze if need.zero?

    size_t = ::FFI::MemoryPointer.new(:size_t, 2).total / 2
    cap = need
    loop do
      names = ::FFI::MemoryPointer.new(:char, cap)
      values = ::FFI::MemoryPointer.new(:char, cap)
      name_offsets = ::FFI::MemoryPointer.new(:size_t, n + 1)
      value_offsets = ::FFI::MemoryPointer.new(:size_t, n + 1)
      rc = Leptris::XML::FFI.leptris_element_attributes_snapshot(
        ptr, names, cap, name_offsets, values, cap,
        value_offsets, nil, 0, nil, nil, 0, nil
      )
      break build_attributes_snapshot(
        names, name_offsets, values, value_offsets, n, size_t
      ) if rc.zero?

      # The sizing call reports the exact capacity, so (size_t)-1
      # here means the element mutated between calls — retry at the
      # doubled guess.
      raise "attributes snapshot failed" if rc != SIZE_MAX

      cap *= 2
    end
  end

  def build_attributes_snapshot(names, name_offsets, values,
                                value_offsets, n, size_t)
    result = {}
    n.times do |i|
      noff = name_offsets.get_uint64(i * size_t)
      voff = value_offsets.get_uint64(i * size_t)
      # Raw pointer reads come back ASCII-8BIT; match the per-name
      # reader's UTF8_STRING contract.
      result[names.get_string(noff).force_encoding(Encoding::UTF_8)] =
        values.get_string(voff).force_encoding(Encoding::UTF_8)
    end
    result
  end
  private :build_attributes_snapshot

  # Read-only attribute listing as [name, value] pairs — no Attr
  # objects. Names are interned frozen strings (shared across
  # documents; dup before mutating), values fresh UTF-8 strings.
  # Document order, duplicates included. One C crossing per element
  # on the native layer (leptris-ruby#278) — the walk-hot shape for
  # consumers that only read name/value. Mutation and per-attribute
  # namespace resolution stay on attribute_nodes.
  def attribute_pairs
    ensure_alive!
    return @attribute_pairs if memo_hit?(@attribute_pairs_version)
    result = if @c_address && @document &&
                defined?(::Leptris::XML::Native) &&
                ::Leptris::XML::Native.respond_to?(:attribute_pairs)
                ::Leptris::XML::Native.attribute_pairs(@document, @c_address)
                    .each_slice(2).to_a
              else
                each_attribute.to_a.map { |a| [a.name, a.value] }
              end
    if @document
      @attribute_pairs = result
      @attribute_pairs_version = @document.version
    end
    result
  end

  def attribute_nodes
    return @attribute_nodes if memo_hit?(@attribute_nodes_version)
    result = if NATIVE_ATTR_ROWS && @c_address && @document
               attribute_rows_native
             else
               each_attribute.to_a
             end
    if @document
      @attribute_nodes = result
      @attribute_nodes_version = @document.version
    end
    result
  end

  # One C crossing per element (leptris-ruby#278): the native face
  # walks the attribute chain and returns flat [name, value,
  # address] triples; the Attr value objects are minted from them
  # with zero further engine crossings — identical objects to
  # each_attribute. The win amplifies with attribute density
  # (40-attr elements list ~7x faster than the chain). The raw
  # Integer address rides along (ruby#586 ask 2) — the FFI::Pointer
  # is minted lazily on the first namespace read, so read-only
  # walkers stop paying one Pointer per attribute.
  def attribute_rows_native
    ::Leptris::XML::Native.attribute_rows(@document, @c_address)
      .each_slice(3)
      .map do |name, value, handle|
        ::Leptris::XML::Attr.new(name, value, self, c_handle: handle)
      end
  end

  NATIVE_ATTR_ROWS =
    defined?(::Leptris::XML::Native) &&
    ::Leptris::XML::Native.respond_to?(:attribute_rows)
  private_constant :NATIVE_ATTR_ROWS

  # The element's own namespace prefix (e.g. "foo" for <foo:child/>),
  # or nil when the element has none.
  def prefix
    ensure_alive!
    if native_fast?
      Leptris::XML::Native.fast_prefix(@c_address)
    else
      result = Leptris::XML::FFI.leptris_element_prefix(c_ptr)
      result if result && !result.empty?
    end
  end

  # The written qualified name — "foo:child" with a prefix, the
  # bare local name without. The explicit contract behind the
  # #name/#prefix split: #name answers the local part, the
  # serialized form uses this spelling (#161).
  def qualified_name
    p = prefix
    p ? "#{p}:#{name}" : name
  end

  # Cross-document and cross-scope adoption (#178 ask 1): the
  # engine's attach entries move a subtree but do not lift the
  # source's in-scope namespace declarations, so serialized output
  # can carry undeclared prefixes. Re-declares on +node+ everything
  # from its in-scope set that +target_scope+ (the attach target's
  # in-scope map) does not already resolve identically — the
  # declarations ride the moved element, staying local to the
  # adopted subtree. Call BEFORE attaching: the source scope is
  # read through the node's current ancestors. Identical scopes
  # (the common same-document move) add nothing.
  # TODO.perf/09: one dispatch answers whether ANY lift work can
  # apply (no resolved namespace, no own declarations = provable
  # no-op — the common programmatic-build shape). Checked at the
  # mutation sites so the target's in-scope namespaces are never
  # materialized when the answer is no.
  def self.skip_adoption_lift?(node)
    # Non-elements can never need a lift (lift's own first line
    # no-ops them) — skipping also avoids materializing the
    # target's namespaces for the text/comment children every
    # build appends.
    return true unless node.is_a?(Leptris::XML::Element)
    return false unless defined?(Leptris::XML::NATIVE_FAST)
    !Leptris::XML::Native.ns_lift_needed?(node.c_address)
  end

  # A node is foreign to +document+ when it belongs to another one
  # — or to NONE (#376): moxml's created nodes are live C nodes
  # wrapped without a document, and they splice by copy exactly
  # like attached-foreign ones. One definition of "foreign" for
  # the element splices and Document#root=.
  def self.foreign_to?(node, document)
    node.document.nil? || !node.document.equal?(document)
  end

  def self.lift_namespaces_for_adoption(node, target_scope)
    return unless node.is_a?(Leptris::XML::Element)
    # Declarations the node already carries (its own definitions —
    # preserved by the C copy and by moves) ride it as-is; lifting
    # must not duplicate them, only what came from ANCESTORS.
    own = node.namespace_definitions.each_with_object({}) do |ns, h|
      h[ns.prefix ? "xmlns:#{ns.prefix}" : "xmlns"] = ns.href
    end
    node.namespaces.each do |key, uri|
      next if target_scope[key] == uri || own[key] == uri
      prefix = key.start_with?("xmlns:") ? key.delete_prefix("xmlns:") : nil
      node.add_namespace_definition(prefix, uri)
    end
    # leptris#1866: the own-declaration PRUNE that used to live here
    # (libxml2 reparent parity, moxml #208 lineage) is REMOVED — it
    # is unsound on this engine. The engine's cross-document deep
    # copy resolves each copied element's namespace through the
    # SOURCE's in-scope declarations at copy time: pruning an own
    # declaration made every descendant copy lose its namespace URI
    # (adopted svgs fell out of the SVG namespace; classupdate's
    # namespaced queries then matched nothing and the attribute
    # write path corrupted a sibling attr name — <use =""> and the
    # standoc svg-cleanup segfaults). libxml2 gets away with the
    # prune because its nodes keep per-node URIs on reparent; the
    # redundant xmlns in the serialized copy is the correct output
    # here.
    nil
  end

  def prepend_child(node)
    # C-bound insert (TODO.perf/14): gates + predicate + version
    # bump + engine insert in one dispatch; Qnil = the child needs
    # the namespace lift — the full path below handles it.
    # Cross-document and docless nodes skip the fast path entirely
    # (1.9.304, #1528; #376): the engine deep-copies them at the
    # splice, so the full path's lift must run FIRST and the source
    # original is removed after (move semantics).
    if Leptris::XML::Element.foreign_to?(node, @document)
      return splice_foreign(node, namespaces) do
        Leptris::XML::FFI.check_status(
          Leptris::XML::FFI.leptris_element_prepend_child(c_ptr, node.c_ptr))
        Leptris::XML::FFI.leptris_node_first_child(c_ptr)
      end
    end
    if native_fast_children?
      unless Leptris::XML::Native.insert_binding_child(
        @document, @c_address, node.c_address, 1).nil?
        return node
      end
    end
    ensure_writable!
    unless Leptris::XML::Element.skip_adoption_lift?(node)
      Leptris::XML::Element.lift_namespaces_for_adoption(node, namespaces)
    end
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_prepend_child(c_ptr, node.c_ptr))
    node
  end

  def add_next_sibling(node)
    # C-bound insert (TODO.perf/14): gates + predicate + version
    # bump + engine insert in one dispatch; Qnil = the child needs
    # the namespace lift — the full path below handles it.
    # Cross-document and docless (#376): full path first (lift +
    # engine copy), then the source original is removed; returns
    # the installed copy (self's new next sibling).
    # #543: the raw-FFI lanes are wrapper-visible mutations too —
    # they must advance the document version like the C-bound face,
    # or every #530 walk-read memo warmed before the insert serves
    # stale children afterwards (bump before the splice: a failed
    # mutation merely discards memos).
    if Leptris::XML::Element.foreign_to?(node, @document)
      return splice_foreign(node, namespaces_for_sibling) do
        Leptris::XML::FFI.check_status(
          Leptris::XML::FFI.leptris_element_insert_after(c_ptr, node.c_ptr))
        Leptris::XML::FFI.leptris_node_next_sibling(c_ptr)
      end
    end
    if native_fast_children?
      unless Leptris::XML::Native.insert_binding_child(
        @document, @c_address, node.c_address, 2).nil?
        return node
      end
    end
    ensure_writable!
    unless Leptris::XML::Element.skip_adoption_lift?(node)
      Leptris::XML::Element.lift_namespaces_for_adoption(node, namespaces_for_sibling)
    end
    @document&.advance_version
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_insert_after(c_ptr, node.c_ptr))
    node
  end

  def add_previous_sibling(node)
    # C-bound insert (TODO.perf/14): gates + predicate + version
    # bump + engine insert in one dispatch; Qnil = the child needs
    # the namespace lift — the full path below handles it.
    # Cross-document and docless (#376): full path first (lift +
    # engine copy), then the source original is removed; returns
    # the installed copy (self's new previous sibling). #543: the
    # raw-FFI lanes advance the version like the C-bound face.
    if Leptris::XML::Element.foreign_to?(node, @document)
      return splice_foreign(node, namespaces_for_sibling) do
        Leptris::XML::FFI.check_status(
          Leptris::XML::FFI.leptris_element_insert_before(c_ptr, node.c_ptr))
        Leptris::XML::FFI.leptris_node_previous_sibling(c_ptr)
      end
    end
    if native_fast_children?
      unless Leptris::XML::Native.insert_binding_child(
        @document, @c_address, node.c_address, 3).nil?
        return node
      end
    end
    ensure_writable!
    unless Leptris::XML::Element.skip_adoption_lift?(node)
      Leptris::XML::Element.lift_namespaces_for_adoption(node, namespaces_for_sibling)
    end
    @document&.advance_version
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_insert_before(c_ptr, node.c_ptr))
    node
  end

  def remove_child(node)
    ensure_writable!
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_remove_child(c_ptr, node.c_ptr))
    node
  end

  def children=(node_or_nodes)
    ensure_writable!
    # Remove existing children, then attach the new ones in source order.
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_remove_children(c_ptr))
    append_children(Array(node_or_nodes))
  end

  # Batch append (leptris-ruby#366): one C crossing for N children.
  # The C loop runs the same gates and provable no-op lift
  # predicate as the per-child fast path with ONE version bump for
  # the batch; it stops at the first child needing the Ruby-side
  # namespace lift (source order preserved — the remainder goes
  # through the full per-child path). Strings and non-Nodes fall
  # back to add_child. The cross-document memo invalidation sweep
  # is pure Ruby and stays on this side.
  def append_children(nodes)
    ensure_writable!
    return if nodes.empty?
    unless nodes.all? { |n| n.is_a?(Leptris::XML::Node) }
      nodes.each { |n| add_child(n) }
      return
    end
    cross = nodes.any? { |n| Leptris::XML::Element.foreign_to?(n, @document) }
    # Foreign/docless batches take the per-child installed-address
    # path (#784): the batch native face copies by reference-report
    # only and cannot re-home the caller's wrappers. Same-document
    # batches keep the one-crossing fast path.
    if native_fast_children? && !cross
      addrs = nodes.map { |n| n.c_address }
      done = Leptris::XML::Native.append_binding_children(
        @document, @c_address, addrs)
      done = 0 unless done.is_a?(Integer)
      if done >= nodes.size
        nodes.each { |n| Leptris::XML::Node.invalidate_cross_document!(n, @document) }
        return nodes
      end
      nodes[0, done].each { |n| Leptris::XML::Node.invalidate_cross_document!(n, @document) }
      nodes = nodes[done..]
    end
    if cross
      nodes.each { |n| append_installed(n) }
      return nodes
    end
    nodes.each { |n| add_child(n) }
    nodes
  end

  # Replace this element with +new_node+ in the parent's child list.
  # +new_node+ is a node belonging to the same document, or markup
  # parsed in this document's context (leptris-ruby#457 — nokogiri
  # parity; multiple top-level nodes splice in order). Returns the
  # replacement node, or a NodeSet when the markup produced several.
  def replace(new_node)
    parent = self.parent
    raise Leptris::XML::Error, "cannot replace a node with no parent" unless parent
    if new_node.is_a?(Leptris::XML::DocumentFragment)
      # DOM Core insert semantics: the fragment itself never enters
      # the tree — its children splice in (the #document-fragment
      # pseudo-node would leak into serialization/XPath/C14N).
      nodes = new_node.children.to_a
      raise Leptris::XML::Error, "replacement fragment produced no nodes" if nodes.empty?
      installed = nodes.reverse_each.map { |n| add_next_sibling(n) }.reverse
      parent.remove_child(self)
      return installed.size == 1 ? installed.first : Leptris::XML::NodeSet.new(@document, installed)
    end
    if new_node.is_a?(String)
      nodes = @document.fragment(new_node).children.to_a
      raise Leptris::XML::Error, "replacement markup produced no nodes" if nodes.empty?
      installed = nodes.reverse_each.map { |n| add_next_sibling(n) }.reverse
      parent.remove_child(self)
      return installed.size == 1 ? installed.first : Leptris::XML::NodeSet.new(@document, installed)
    end
    add_next_sibling(new_node)
    parent.remove_child(self)
    new_node
  end

  # Like #replace but returns self for chaining.
  def swap(new_node)
    replace(new_node)
    self
  end

  # Wrap this element in a new element parsed from +markup+ or a dup of
  # +node+. The wrapper takes this element's place in the tree, and this
  # element becomes its only child. Returns self for chaining.
  def wrap(node_or_markup)
    wrapper =
      case node_or_markup
      when Leptris::XML::Element then node_or_markup.dup
      when String
        frag_doc = Leptris::XML::Document.parse(node_or_markup)
        frag_doc.root or raise Leptris::XML::Error, "wrap markup has no root element"
      else
        raise ArgumentError, "wrap expects a String or Element, got #{node_or_markup.class}"
      end

    parent = self.parent
    raise Leptris::XML::Error, "cannot wrap a node with no parent" unless parent

    # Insert wrapper at self's position, then move self into wrapper.
    # add_child moves self (unlinks from old parent first), so no explicit
    # remove_child needed — and trying to remove after the move corrupts
    # the C tree (libleptris silently handles non-child args badly).
    # The wrapper may be cross-document (parsed into a scratch doc,
    # 1.9.304 #1528) — add_next_sibling returns the INSTALLED copy;
    # move self into THAT.
    installed = add_next_sibling(wrapper)
    installed.add_child(self)
    installed
  end

  # Deep copy in a NEW document via Document.copy_of (the single
  # copy seam — every child kind and namespace survives,
  # #696/#721/#812). TODO.perf/30: one C dispatch when the ext
  # is loaded — the namespace-lift decision stays here.
  def dup
    ensure_alive!
    if @addr_reads_fast
      doc = Leptris::XML::Native.copy_binding_element(
        @document, @c_address)
      unless doc.nil?
        copied = doc.root
        unless Leptris::XML::Element.skip_adoption_lift?(copied)
          Leptris::XML::Element.lift_namespaces_for_adoption(copied, {})
        end
        return copied
      end
    end
    Leptris::XML::Document.copy_of(self)
  end
  alias_method :clone, :dup

  # Fused create+append (libleptris 1.9.153): builds a child
  # element of +name+ in this element's document and attaches it
  # in ONE C call — the builder-shape single call
  # (leptris_element_create_child). Tree semantics identical to
  # document.create_element(name) + add_child.
  def create_child(name)
    ensure_writable!
    ptr = Leptris::XML::FFI.leptris_element_create_child(c_ptr, name.to_s)
    raise Leptris::XML::Error,
      "leptris_element_create_child failed for #{name.inspect}" if ptr.null?
    Leptris::XML::Node.wrap_fresh(ptr, @document, Leptris::XML::FFI::NODE_ELEMENT)
  end

  # Markup-accumulating child construction (#374 lever 2): the
  # block accumulates well-formed child markup in Ruby; the flush
  # appends every fragment child in ONE native crossing
  # (append_markup). Returns the flush's value (the NodeSet of
  # added children).
  def build
    builder = Leptris::XML::Builder.new(self)
    yield builder
    builder.flush
  end

  def add_child(node_or_markup)
    case node_or_markup
    when Leptris::XML::Node
      # Foreign-child adoption (1.9.304, #1528): the engine
      # deep-copies foreign nodes at the splice — the returned
      # wrapper must be the INSTALLED copy, not the detached
      # source. Docless wrappers count as foreign (#376): moxml's
      # created nodes carry live C pointers with no owning
      # document, and their callers expect the in-tree handle.
      return append_installed(node_or_markup) if Leptris::XML::Element.foreign_to?(node_or_markup, @document)
      # C-bound append (TODO.perf/08-09): one dispatch runs the
      # readonly/liveness gates, the provable no-op lift
      # predicate, the version bump, and the engine append. Qnil
      # means the child needs the namespace lift — fall through
      # to the full path. Same-document children cannot reach
      # here from another document (foreign ones routed above),
      # so there is no cross-document sweep to run (#374): the
      # C-side version bump invalidates this document's memos.
      if native_fast_children?
        # The face raises on failure (TODO.perf/36); Qnil = the
        # child needs the lift — the full path handles it. The
        # return is the INSTALLED address (leptris#1636): the
        # engine adopts cross-pool children by copy, and the
        # wrapper must follow the installed node or it addresses
        # the foreign original, freed with its source document.
        installed = Leptris::XML::Native.append_binding_child(
          @document, @c_address, node_or_markup.c_address)
        unless installed.nil?
          Leptris::XML::Node.rebase_installed!(node_or_markup,
                                               installed, @document)
          return node_or_markup
        end
      end
      ensure_writable!
      unless Leptris::XML::Element.skip_adoption_lift?(node_or_markup)
        Leptris::XML::Element.lift_namespaces_for_adoption(node_or_markup, namespaces)
      end
      # Address-based attach (#408 + leptris#1636): the installed
      # twin returns the adopted address — rebase the wrapper when
      # the engine copied the child out of its pool.
      installed_out = ::FFI::MemoryPointer.new(:uint64)
      Leptris::XML::FFI.check_status(
        Leptris::XML::FFI.leptris_element_add_child_addr_installed(
          @c_address, node_or_markup.c_address, installed_out))
      Leptris::XML::Node.rebase_installed!(
        node_or_markup, installed_out.read_uint64, @document)
      node_or_markup
    when String
      # TODO.perf/34: one dispatch parses the markup and appends
      # every fragment child (single gate + bump). Negative
      # returns: -1 re-runs the FFI path for the exact parse
      # error; -1000-st routes through check_status.
      if native_fast_children?
        r = Leptris::XML::Native.append_markup(
          @document, @c_address, node_or_markup)
        if r != -1
          # Appends raise in C on status failures (TODO.perf/36);
          # -1 alone means the parse failed.
          return Leptris::XML::NodeSet.new(@document, []) if r.zero?
          return Leptris::XML::NodeSet.new(@document, last_added(r))
        end
        # parse failure: reproduce the exact error via the legacy
        # path (it re-fails fast)
        Leptris::XML::DocumentFragment.parse(node_or_markup, @document)
      end
      ensure_writable!
      frag = Leptris::XML::DocumentFragment.parse(node_or_markup, @document)
      added = []
      frag.children.each do |n|
        Leptris::XML::FFI.check_status(
          Leptris::XML::FFI.leptris_element_add_child_addr(
            @c_address, n.c_address))
        added << n
      end
      Leptris::XML::NodeSet.new(@document, added)
    else
      raise ArgumentError, "add_child expects a Node or String, got #{node_or_markup.class}"
    end
  end
  # Cross-document append (1.9.304, #1528): the engine deep-copies
  # the foreign node at the splice (or moves it by reference when
  # the source was absorbed, #1548) — the installed node is this
  # element's LAST child. The binding keeps its historical MOVE
  # semantics on top: namespaces are lifted BEFORE the copy
  # (declarations survive), the source original is removed after
  # (unless the engine moved by reference), and the caller's
  # wrapper is re-homed onto the INSTALLED node (#784): its
  # #document/#parent answer this tree and its address is the
  # installed node, so the source document is no longer referenced
  # and can be collected.
  def append_installed(node)
    ensure_writable!
    unless Leptris::XML::Element.skip_adoption_lift?(node)
      Leptris::XML::Element.lift_namespaces_for_adoption(node, namespaces)
    end
    installed_addr =
      if node.is_a?(Leptris::XML::Element)
        # #1636 installed-address face: reports the effective node
        # (the copy, or the argument itself for a same-doc/absorbed
        # move). Element-typed only — the engine's doc resolution
        # reads element-form fields.
        out = ::FFI::MemoryPointer.new(:uint64)
        Leptris::XML::FFI.check_status(
          Leptris::XML::FFI.leptris_element_add_child_addr_installed(
            @c_address, node.c_address, out))
        out.read_uint64
      else
        Leptris::XML::FFI.check_status(
          Leptris::XML::FFI.leptris_element_add_child_addr(
            @c_address, node.c_address))
        last_installed&.c_address
      end
    Leptris::XML::Node.invalidate_cross_document!(node, @document)
    remove_from_source_original(node)
    if installed_addr
      Leptris::XML::Node.rebase_installed!(node, installed_addr, @document)
    end
    node
  end
  private :append_installed

  # Cross-document splice through an engine face that does not report
  # the installed address (prepend_child / add_next_sibling /
  # add_previous_sibling). The block performs the FFI splice and
  # returns the installed node's raw pointer (the splice position;
  # nil when the splice chained a detached node with no parent).
  #
  # Engine facts (#1528/#1548): a foreign node is ADOPTED BY COPY —
  # the installed copy is carved in THIS pool and the source original
  # is removed (the binding's move semantics); an ABSORBED source
  # moves by reference — the node is already owned by this document,
  # there is nothing to remove from the source, and the target
  # retains the source handle (the borrow guarantee, #1866). A copy
  # donor owes NO retention: nothing in this tree borrows its pool.
  # The caller's wrapper is re-homed onto the installed node (#784):
  # #document/#parent answer this tree, the address is the installed
  # node — Nokogiri's moved-node contract.
  def splice_foreign(node, lift_scope)
    ensure_writable!
    source = node.document
    unless Leptris::XML::Element.skip_adoption_lift?(node)
      Leptris::XML::Element.lift_namespaces_for_adoption(node, lift_scope)
    end
    borrowed = !source.nil? && source.absorbed_into?(@document)
    installed_ptr = yield
    Leptris::XML::Node.invalidate_cross_document!(node, @document)
    remove_from_source_original(node) unless borrowed
    @document&.retain_source_document!(source) if borrowed
    if installed_ptr && !installed_ptr.null? &&
       !Leptris::XML::FFI.leptris_node_parent(installed_ptr).null?
      Leptris::XML::Node.rebase_installed!(
        node, installed_ptr.address, @document)
    end
    node
  end
  private :splice_foreign

  # 1.9.304 (#1528): a foreign child appended to this document was
  # adopted by COPY — remove the ORIGINAL from its source document
  # (the binding's move semantics). The wrapper's @parent may be
  # unset for lazily minted wrappers, so ask the ENGINE for the
  # source parent and remove through a wrapped handle.
  def remove_from_source_original(node)
    return unless node.document && !node.document.equal?(@document)
    # An ABSORBED source's splices move by reference (engine
    # #1548): the node is already owned by this document — there is
    # no source-side original to remove, and the engine parent is
    # this tree's own parent.
    return if node.document.absorbed_into?(@document)

    srcp = Leptris::XML::FFI.leptris_node_parent(node.c_ptr)
    return if srcp.nil? || srcp.null?

    Leptris::XML::Node.wrap(srcp, node.document).remove_child(node)
  end
  private :remove_from_source_original

  # The last child, wrapped fresh through the document's identity
  # cache (bypasses any stale self-side wrapper of the same node).
  def last_installed    kids = children.to_a
    kids.last
  end
  private :last_installed

  # The markup-append face appends in fragment order; the added
  # nodes are this element's last +count+ children.
  def last_added(count)
    kids = children.to_a
    kids.last(count)
  end
  private :last_added

  alias_method :<<, :add_child

  def namespace
    return @namespace if memo_hit?(@namespace_version)
    ensure_alive!
    uri = Leptris::XML::FFI.leptris_element_namespace(c_ptr)
    result =
      if uri.nil? || uri.empty?
        nil
      else
        # The resolved namespace is reached via this element's own
        # prefix, so carry it through: consumers that distinguish
        # {"p" => "urn:p"} from the default {"nil => "urn:p"} need it.
        prefix = Leptris::XML::FFI.leptris_element_prefix(c_ptr)
        prefix = nil if prefix.nil? || prefix.empty?
        Leptris::XML::Namespace.new(self, uri, prefix: prefix)
      end
    if @document
      @namespace = result
      @namespace_version = @document.version
    end
    result
  end

  # Nokogiri node.namespace= semantics (libleptris 1.9.76, #817):
  # nil (or "") detaches the namespace — the resolved link and the
  # name's prefix clear, and an xmlns="" undeclaration blocks
  # in-scope defaults from capturing the unqualified name. A URI
  # rebinds to an in-scope declaration carrying it (adopting its
  # prefix); a URI with no in-scope declaration raises — declare
  # it first with #add_namespace_definition.
  def namespace=(uri)
    ensure_writable!
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_set_namespace(c_ptr, uri&.to_s))
    uri
  end

  # The local name, prefix, and resolved namespace URI in ONE
  # call (libleptris 1.9.144) — the adapter fan-out read.
  # Equivalent to #name + #prefix + #namespace, single entry.
  def expanded_name
    ensure_alive!
    local = ::FFI::MemoryPointer.new(:pointer)
    prefix = ::FFI::MemoryPointer.new(:pointer)
    uri = ::FFI::MemoryPointer.new(:pointer)
    Leptris::XML::FFI.leptris_element_expanded_name(
      c_ptr, local, prefix, uri)
    local_ptr = local.read_pointer
    prefix_ptr = prefix.read_pointer
    uri_ptr = uri.read_pointer
    result = {
      local: local_ptr.read_string,
      prefix: prefix_ptr.null? ? nil : prefix_ptr.read_string,
      namespace_uri: uri_ptr.null? ? nil : uri_ptr.read_string,
    }
    local.free
    prefix.free
    uri.free
    result
  end

  def namespace_definitions
    return @namespace_definitions if memo_hit?(@namespace_definitions_version)
    ensure_alive!
    count = Leptris::XML::FFI.leptris_element_namespace_count(c_ptr)
    result = count.times.map do |i|
      prefix = Leptris::XML::FFI.leptris_element_namespace_decl_prefix(c_ptr, i)
      uri = Leptris::XML::FFI.leptris_element_namespace_decl_uri(c_ptr, i)
      Leptris::XML::Namespace.new(self, uri, prefix: prefix)
    end
    if @document
      @namespace_definitions = result
      @namespace_definitions_version = @document.version
    end
    result
  end

  # libleptris 1.9.388 (leptris#1874): the bulk in-scope namespace
  # declaration snapshot — every (element, declaration) row under
  # this element in document order, one engine call. Rows are
  # {path:, prefix:, href:} with path an ancestor-first name array
  # (empty for self) — the exact shape lutaml-model#1054's
  # plan-hydrator contract consumes. Defined only when the native
  # face attached (the soft attach above); consumers probe with
  # respond_to?.
  if Leptris::XML::FFI.respond_to?(
    :leptris_element_namespace_declarations_snapshot,
  )
    def namespace_declarations_snapshot
      ensure_alive!
      fn = Leptris::XML::FFI
      out_count = ::FFI::MemoryPointer.new(:size_t)
      out_blob = ::FFI::MemoryPointer.new(:size_t)
      rc = fn.leptris_element_namespace_declarations_snapshot(
        c_ptr, nil, 0, out_count, nil, 0, out_blob,
      )
      return [] unless rc.zero?

      rows_cap = out_count.read(:size_t)
      blob_cap = out_blob.read(:size_t)
      return [] if rows_cap.zero?

      stride = 7 * ::FFI.type_size(:uint32)
      rows = ::FFI::MemoryPointer.new(stride * rows_cap)
      blob = ::FFI::MemoryPointer.new(blob_cap)
      rc = fn.leptris_element_namespace_declarations_snapshot(
        c_ptr, rows, rows_cap, out_count, blob, blob_cap, out_blob,
      )
      return [] if rc != 0

      u32s = rows.read_array_of_uint32(7 * rows_cap)
      (0...rows_cap).map do |i|
        depth, _name_count, names_off, prefix_off, prefix_len,
          href_off, href_len = u32s.slice(i * 7, 7)
        path = depth.times.map do |k|
          name_ptr = blob + names_off
          s = name_ptr.get_string(0)
          names_off += s.bytesize + 1
          s
        end
        prefix = if prefix_off == 0xFFFF_FFFF
                   nil
                 else
                   (blob + prefix_off).get_string(0, prefix_len)
                 end
        href = (blob + href_off).get_string(0, href_len)
        { path: path, prefix: prefix, href: href }
      end
    end
  end

  def namespaces
    return @namespaces if memo_hit?(@namespaces_version)
    scopes = {}
    node = self
    while node.is_a?(Leptris::XML::Element)
      node.namespace_definitions.each do |ns|
        key = ns.prefix ? "xmlns:#{ns.prefix}" : "xmlns"
        scopes[key] ||= ns.href
      end
      # unstamped: this walk also runs inside the adoption lift,
      # between the version bump and the engine move (see
      # Node#unstamped_parent).
      node = node.unstamped_parent
    end
    if @document
      @namespaces = scopes
      @namespaces_version = @document.version
    end
    scopes
  end

  # The in-scope map at a SIBLING position: an element's own
  # declarations bind its descendants, never its siblings, so an
  # inserted sibling resolves through the ancestor chain only
  # (ruby#480 — pruning a replacement's own xmlns against self's
  # map left the replacement in no namespace once replace()
  # removed self).
  def namespaces_for_sibling
    scopes = {}
    node = unstamped_parent
    while node.is_a?(Leptris::XML::Element)
      node.namespace_definitions.each do |ns|
        key = ns.prefix ? "xmlns:#{ns.prefix}" : "xmlns"
        scopes[key] ||= ns.href
      end
      node = node.unstamped_parent
    end
    scopes
  end

  # The serialized children (Nokogiri parity): elements serialize
  # through the engine (correct escaping), text is XML-escaped,
  # comments/CDATA/PIs render their literal forms. The complement
  # of #inner_text, which returns the unescaped text content.
  def inner_html
    ensure_alive!
    # One C pass (TODO.perf/18): the child chain, per-kind
    # serialization, and the escape set all in one dispatch —
    # byte-identical to the Ruby loop below.
    return Leptris::XML::Native.fast_inner_xml(@c_address) if
      @native_fast
    children.map do |child|
      case child
      when Leptris::XML::Element
        Leptris::XML::Serialization.element_xml_default(child.c_ptr)
      when Leptris::XML::CDATA # before Text: CDATA subclasses it
        "<![CDATA[#{child.content}]]>"
      when Leptris::XML::Text
        Leptris::XML::Serialization.escape_text(child.content)
      when Leptris::XML::Comment then "<!--#{child.content}-->"
      when Leptris::XML::ProcessingInstruction
        data = child.content
        data.empty? ? "<?#{child.name}?>" : "<?#{child.name} #{data}?>"
      else
        Leptris::XML::Serialization.escape_text(child.content.to_s)
      end
    end.join
  end

  # indent_text: a STRING is the indent unit with Nokogiri's
  # semantics (leptris-ruby#109; via a C-side copy into a fresh
  # document — no element-level ext entry exists yet). true is NOT
  # supported here: the display form is document-level.
  def to_xml(indent: 0, no_decl: false, encoding: nil, indent_text: false,
              expand_empty: false)
    ensure_alive!
    if indent_text == true
      raise ArgumentError,
        "indent_text: true (display form) is document-level — " \
        "pass the unit string for elements"
    end
    return Leptris::XML::Serialization.to_xml_element_unit(
      self, indent_text, indent: indent) if indent_text.is_a?(String)
    return Leptris::XML::Serialization.element_xml_expand_empty(c_ptr) if expand_empty
    Leptris::XML::Serialization.to_xml(
      Leptris::XML::Serialization.element_serialize_into, c_ptr,
      indent: indent, no_decl: no_decl, encoding: encoding)
  end

  # Nokogiri parity (leptris#1595): to_s serializes the node —
  # the default Object#to_s object dump leaked into migrated
  # consumers (coradoc math stems). Serialization options ride
  # to_xml; to_s is the no-options convenience form.
  def to_s
    to_xml
  end

  # HTML5 serialization of this element subtree (#309 — see
  # Document#to_html for the semantics).
  def to_html
    ensure_alive!
    Leptris::XML::Serialization.element_html(c_ptr)
  end

  def canonicalize(version = Leptris::XML::FFI::C14N_1_0,
                   inclusive_namespaces = nil,
                   with_comments: false,
                   exclusive: false,
                   mode: nil)
    resolved_mode = mode || (exclusive ? Leptris::XML::FFI::C14N_MODE_EXCLUSIVE
                                       : Leptris::XML::FFI::C14N_MODE_CANONICAL)
    Leptris::XML::Serialization.canonicalize(
      Leptris::XML::FFI.method(:leptris_c14n_canonicalize_subtree_ex), c_ptr,
      version: version, mode: resolved_mode,
      inclusive_namespaces: inclusive_namespaces,
      with_comments: with_comments)
  end
  alias_method :c14n, :canonicalize

  def add_namespace_definition(prefix, href)
    ensure_writable!
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_add_namespace_definition(
        c_ptr, prefix.to_s, href.to_s))
    Leptris::XML::Namespace.new(self, href.to_s, prefix: prefix.nil? ? nil : prefix.to_s)
  end
  alias_method :add_namespace, :add_namespace_definition

  def default_namespace=(href)
    ensure_writable!
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_set_default_namespace(c_ptr, href.to_s))
    href
  end

  def remove_namespace_definition(prefix)
    ensure_writable!
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_element_remove_namespace_definition(c_ptr, prefix.to_s))
    self
  end
end
